import Foundation
import SkyKiteCore

/// In-process bridge between `AgentRuntime` (AI brain) and `ClientSession` (macOS system layer).
public protocol AgentHost: AnyObject, Sendable {
    var mode: InputMode { get }
    var driveConsent: Bool { get }
    var targetApp: String? { get }

    func currentHeldInputs() async -> [String]
    func executeCommand(_ command: AgentCommand) async -> CommandResult
    func requestConfirmation(_ request: ConfirmRequest) async -> Bool
    func queryAXElements() async -> [AXElementInfo]

    func onLabel(_ label: LabelUpdated)
    func onTask(_ task: TaskUpdated)
    func onSay(_ text: String)
    func onInk(_ ink: InkDraw)
    func onSafety(_ event: SafetyEvent, finished: Bool)
    func onClock(_ report: ClockReport)
    func onError(_ error: ErrorEvent)
    func onLiveState(_ state: LiveState)
    func onLiveTranscript(_ transcript: LiveTranscript)
    func onLiveActivity(_ activity: LiveActivity)
    func onVoiceAudio(_ pcm: Data, sampleRate: Int)
    func onLog(_ message: String)
}

/// Complete single-process AI brain: planner loop, safety gate, visual verification,
/// push-to-talk STT, and always-on Live mode.
public actor AgentRuntime {
    struct TaskRecordInternal {
        let id: String
        var title: String
        var state: String
        var notes: [String]
    }

    struct ActionClock {
        let cmdID: String
        let frameT: Double
        let requestT: Double
        let headersT: Double
        let lineStartT: Double
        let lineDoneT: Double
        var dispatchedT: Double?
        var appResponseT: Double?
        var appFrameSeq: UInt32?
        var feedbackT: Double?

        func report() -> ClockReport {
            ClockReport(
                cmdID: cmdID,
                obs: max(0, (requestT - frameT) * 1000),
                net: max(0, (headersT - requestT) * 1000),
                inf: max(0, (lineStartT - headersT) * 1000),
                line: max(0, (lineDoneT - lineStartT) * 1000),
                disp: dispatchedT.map { max(0, ($0 - lineDoneT) * 1000) },
                app: (appResponseT != nil && dispatchedT != nil) ? max(0, (appResponseT! - dispatchedT!) * 1000) : nil,
                fb: (feedbackT != nil && appResponseT != nil) ? max(0, (feedbackT! - appResponseT!) * 1000) : nil
            )
        }
    }

    public let settings: AgentSettings
    public let frames: FrameStore
    public let clock: SessionClock
    private let transport: ModelTransport
    private weak var host: AgentHost?

    private var tasks: [TaskRecordInternal] = []
    private var activeTaskID: String?
    private var plannerJob: Task<Void, Never>?
    private var sttJob: Task<Void, Never>?
    private var liveController: LiveController?
    private let liveAudioBox = LockedBox<AsyncStream<Data>.Continuation?>(nil)
    private var audioBuffer = Data()
    private var cmdSerial: UInt64 = 0
    private var freshAfter: Double?
    private var currentLabel: AgentLabel = .idle
    private var closed = false
    private let maxAudioBytes = 24_000 * 2 * 120

    public init(
        settings: AgentSettings,
        host: AgentHost,
        clock: SessionClock = SessionClock(),
        transport: ModelTransport? = nil,
        frameCapacity: Int = 16
    ) {
        self.settings = settings
        self.host = host
        self.clock = clock
        self.transport = transport ?? Model(settings)
        self.frames = FrameStore(capacity: frameCapacity)
    }

    // MARK: - Media & Input

    public func pushFrame(_ frame: AgentFrame) async {
        guard !closed else { return }
        await frames.push(frame)
    }

    /// Synchronous, thread-safe FIFO audio handoff for Live mode.
    /// Returns true if a Live session consumed the chunk, false for push-to-talk buffering.
    @discardableResult
    public nonisolated func enqueueLiveAudio(_ pcm24k: Data) -> Bool {
        liveAudioBox.withLock { cont in
            guard let cont else { return false }
            cont.yield(pcm24k)
            return true
        }
    }

    public func appendAudio(_ pcm24k: Data) async {
        guard !closed else { return }
        if enqueueLiveAudio(pcm24k) {
            return
        }
        guard pcm24k.count % 2 == 0, audioBuffer.count + pcm24k.count <= maxAudioBytes else {
            audioBuffer.removeAll()
            return
        }
        audioBuffer.append(pcm24k)
    }

    public func endAudio() {
        guard !closed, !audioBuffer.isEmpty else { return }
        let pcm = audioBuffer
        audioBuffer.removeAll()
        transcribeAndRun(pcm)
    }

    private static let voicePlaceholderTitle = "Voice request"

    public func transcribeAndRun(_ pcm: Data) {
        guard !closed, !pcm.isEmpty else { return }
        if transport.supportsNativeAudio {
            submitAudio(pcm)
            return
        }
        if let sttJob, !sttJob.isCancelled { return }
        sttJob = Task { [weak self] in
            await self?.runSTT(pcm)
        }
    }

    /// Direct multimodal voice path (Gemini / OpenRouter Gemini): skip separate STT
    /// and attach the trimmed WAV directly alongside the screenshot on Turn 1.
    public func submitAudio(_ pcm: Data) {
        guard !closed, let host else { return }
        if plannerJob != nil {
            host.onError(ErrorEvent(code: "busy", message: "Stop the current task before starting another."))
            setLabel(.idle, force: true)
            return
        }
        if Policy.isScripted(settings.provider) && host.mode != .dryRun {
            host.onError(ErrorEvent(
                code: "dry_run_only",
                message: "The Demo model is scripted and runs in dry-run only."
            ))
            setLabel(.idle, force: true)
            return
        }
        if host.mode == .drive && !host.driveConsent {
            host.onError(ErrorEvent(code: "permission", message: "Drive mode requires explicit consent."))
            setLabel(.idle, force: true)
            return
        }
        guard SpeechToText.hasSpeech(pcm) else {
            host.onError(ErrorEvent(code: "audio", message: "No clear speech heard. Hold the talk key, speak, then release."))
            setLabel(.idle, force: true)
            return
        }

        let trimmed = SpeechToText.trimSilence(pcm)
        let wav = SpeechToText.encodeWAV(pcm: trimmed, sampleRate: 24_000)
        let taskID = "t_" + UUID().uuidString.prefix(12).lowercased()
        let entry = TaskRecordInternal(id: taskID, title: Self.voicePlaceholderTitle, state: "active", notes: [])
        tasks.append(entry)
        activeTaskID = taskID
        emitTask(entry)
        plannerJob = Task { [weak self] in
            await self?.runPlanner(taskID: taskID, title: Self.voicePlaceholderTitle, initialAudioWAV: wav)
        }
    }

    private func runSTT(_ pcm: Data) async {
        defer { sttJob = nil }
        setLabel(.thinking)
        do {
            let text = SpeechToText.sanitizeTranscript(try await transport.transcribe(pcm: pcm, sampleRate: 24_000))
            guard !text.isEmpty, !Task.isCancelled else {
                host?.onError(ErrorEvent(code: "audio", message: "No clear speech heard. Hold the talk key, speak, then release."))
                setLabel(.idle, force: true)
                return
            }
            submitText(text)
        } catch {
            host?.onLog("STT failed: \(error.localizedDescription)")
            host?.onError(ErrorEvent(code: "audio", message: error.localizedDescription))
            setLabel(.idle, force: true)
        }
    }

    private static func parseHeardNote(_ text: String) -> (heard: String, isSilence: Bool)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let rest: Substring
        if lower.hasPrefix("heard:") {
            rest = trimmed.dropFirst("heard:".count)
        } else if lower.hasPrefix("heard：") {
            rest = trimmed.dropFirst("heard：".count)
        } else {
            return nil
        }
        let cleaned = SpeechToText.sanitizeTranscript(String(rest))
        return (cleaned, cleaned.isEmpty)
    }

    private static func isGreetingOnly(_ text: String) -> Bool {
        let cleaned = text.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let greetings: Set<String> = [
            "hi", "hello", "hey", "hi there", "hello there", "hello hi", "hi hello", "hey skykite", "hi skykite", "hello skykite",
            "你好", "您好", "哈喽", "嗨", "喂", "在吗", "测试", "test", "testing",
        ]
        return greetings.contains(cleaned)
    }

    public func submitText(_ text: String) {
        guard !closed, let host else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if plannerJob != nil {
            host.onError(ErrorEvent(code: "busy", message: "Stop the current task before starting another."))
            return
        }
        if Policy.isScripted(settings.provider) && host.mode != .dryRun {
            host.onError(ErrorEvent(
                code: "dry_run_only",
                message: "The Demo model is scripted and runs in dry-run only."
            ))
            return
        }
        if host.mode == .drive && !host.driveConsent {
            host.onError(ErrorEvent(code: "permission", message: "Drive mode requires explicit consent."))
            return
        }

        let taskID = "t_" + UUID().uuidString.prefix(12).lowercased()
        if Self.isGreetingOnly(trimmed) {
            let reply = "Hi! Tell me what you'd like me to do on your Mac."
            let entry = TaskRecordInternal(id: taskID, title: trimmed, state: "done", notes: [reply])
            tasks.append(entry)
            host.onSay(reply)
            emitTask(entry)
            setLabel(.idle)
            return
        }
        let entry = TaskRecordInternal(id: taskID, title: trimmed, state: "active", notes: [])
        tasks.append(entry)
        activeTaskID = taskID
        emitTask(entry)
        plannerJob = Task { [weak self] in
            await self?.runPlanner(taskID: taskID, title: trimmed)
        }
    }

    // MARK: - Stop / NACK / Lifecycle

    public func handleNack(scope: NackScope) async {
        freshAfter = clock.now()
        audioBuffer.removeAll()
        sttJob?.cancel()
        sttJob = nil
        if let live = liveController {
            await live.cancelTools()
            if scope == .escape {
                await stopLive()
            }
        }
        await stopActiveTask(notify: true)
    }

    public func stopActiveTask(notify: Bool) async {
        if let job = plannerJob {
            job.cancel()
            _ = await job.result
            plannerJob = nil
        }
        if let tid = activeTaskID, let idx = tasks.firstIndex(where: { $0.id == tid }) {
            if tasks[idx].state == "active" {
                tasks[idx].state = "stopped"
                emitTask(tasks[idx])
            }
            activeTaskID = nil
        }
        if notify {
            setLabel(.paused)
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        audioBuffer.removeAll()
        sttJob?.cancel()
        sttJob = nil
        await stopActiveTask(notify: false)
        await stopLive()
        await frames.clear()
    }

    // MARK: - Live Mode

    public func startLive(provider spec: String? = nil) async {
        guard !closed, liveController == nil else { return }
        let chosen = spec ?? LiveProviders.appDefault
        let parts = chosen.split(separator: ":", maxSplits: 1).map(String.init)
        let vendor = (parts.first ?? "gemini-live").lowercased()
        let model = parts.count == 2 ? parts[1] : ""

        do {
            let transport: LiveTransport
            switch vendor {
            case "gemini-live", "gemini":
                let key = try settings.key("gemini")
                let base = (try? settings.endpoint("gemini")) ?? "https://generativelanguage.googleapis.com/v1beta"
                transport = try GeminiLiveTransport(model: model.isEmpty ? "gemini-4-live" : model, apiKey: key, baseURL: base)
            case "openai-realtime", "realtime", "openai":
                let key = try settings.key("openai")
                let base = (try? settings.endpoint("openai")) ?? "https://api.openai.com/v1"
                transport = try OpenAIRealtimeTransport(model: model.isEmpty ? "gpt-realtime-2.1" : model, apiKey: key, baseURL: base)
            default:
                throw AgentError("Unsupported live provider: \(chosen)")
            }
            let (audioStream, audioCont) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(50))
            let ctrl = LiveController(transport: transport, frames: frames, clock: clock, audioStream: audioStream, runtime: self)
            try await ctrl.start()
            liveController = ctrl
            liveAudioBox.withLock { $0 = audioCont }
            audioBuffer.removeAll()
            host?.onLog("live connected: \(transport.name)")
            host?.onLiveState(LiveState(on: true, provider: transport.name, fps: transport.maxFPS))
            setLabel(.listening)
        } catch {
            host?.onLiveState(LiveState(on: false, provider: chosen, error: error.localizedDescription))
            host?.onError(ErrorEvent(code: "live", message: error.localizedDescription))
        }
    }

    public func stopLive() async {
        let cont = liveAudioBox.withLock { c -> AsyncStream<Data>.Continuation? in
            let old = c; c = nil; return old
        }
        cont?.finish()
        guard let ctrl = liveController else { return }
        liveController = nil
        let name = await ctrl.providerName
        await ctrl.close()
        host?.onLiveState(LiveState(on: false, provider: name))
        setLabel(.idle, force: true)
    }

    // MARK: - Live callbacks & tools

    func forwardLiveTranscript(_ t: LiveTranscript) { host?.onLiveTranscript(t) }
    func forwardLiveActivity(_ a: LiveActivity) { host?.onLiveActivity(a) }
    func forwardVoiceAudio(_ pcm: Data, sampleRate: Int = 24_000) { host?.onVoiceAudio(pcm, sampleRate: sampleRate) }
    func forwardSay(_ text: String) { host?.onSay(text) }
    func forwardInk(_ ink: InkDraw) { host?.onInk(ink) }
    func forwardLiveError(_ msg: String) { host?.onLog("Live error: \(msg)") }
    func forwardLiveLog(_ msg: String) { host?.onLog(msg) }

    func liveClosed(provider: String, error: String) async {
        let cont = liveAudioBox.withLock { c -> AsyncStream<Data>.Continuation? in
            let old = c; c = nil; return old
        }
        cont?.finish()
        guard liveController != nil else { return }
        liveController = nil
        host?.onLiveState(LiveState(on: false, provider: provider, error: error))
        setLabel(.idle, force: true)
    }

    func queryAXElements() async -> [AXElementInfo] {
        await host?.queryAXElements() ?? []
    }

    func locateWithVision(target: String, frame: AgentFrame) async -> (x: Int, y: Int)? {
        if let m = transport as? Model {
            return await m.locate(target: target, frame: frame)
        }
        return nil
    }

    func verifyQuestion(_ question: String, frame: AgentFrame) async throws -> Double {
        try await transport.decide(risk: false, context: question, image: frame.jpeg)
    }

    func delegateTask(_ text: String) -> JSONValue {
        if plannerJob != nil {
            return ["ok": false, "error": "a task is already running"]
        }
        submitText(text)
        if let tid = activeTaskID {
            return ["ok": true, "task_id": .string(tid), "state": "active"]
        }
        return ["ok": false, "error": "could not start task"]
    }

    func taskListSummary() -> JSONValue {
        let items: [JSONValue] = tasks.suffix(8).map {
            ["task_id": .string($0.id), "state": .string($0.state), "title": .string($0.title)]
        }
        return ["ok": true, "tasks": .array(items)]
    }

    func executeDirectLine(_ rawLine: String) async -> String {
        guard host != nil else { return "error: closed" }
        if plannerJob != nil { return "busy: a task is running" }
        guard let frame = await frames.newest() else { return "error: no frame" }
        guard let parsed = CommandParser.parse(rawLine, width: frame.width, height: frame.height),
              let cmd = parsed.command else {
            return "error: invalid command"
        }
        let now = clock.now()
        let outcome = await dispatchOne(
            cmd: cmd,
            rawLine: parsed.raw,
            frame: frame,
            taskTitle: "Live command",
            confirmed: [],
            clockEntry: ActionClock(
                cmdID: nextCmdID(),
                frameT: frame.ts,
                requestT: now,
                headersT: now,
                lineStartT: now,
                lineDoneT: now
            )
        )
        setLabel(.listening)
        if outcome.denied { return "denied: \(outcome.error ?? "blocked")" }
        if let err = outcome.error { return "error: \(err)" }
        return "\(parsed.raw) (ok)"
    }

    // MARK: - Planner Loop

    private struct DispatchOutcome {
        var denied = false
        var error: String?
        var mutated = false
        var stopReason: String?
        var inspectImage: Data?
        var sayText: String?
        var doneSummary: String?
        var noteText: String?
        var clock: ActionClock
    }

    private func runPlanner(taskID: String, title: String, initialAudioWAV: Data? = nil) async {
        defer {
            plannerJob = nil
            activeTaskID = nil
            setLabel(liveController != nil ? .listening : .idle, force: true)
        }
        guard let host else { return }

        setLabel(.thinking)
        let startedAt = clock.now()
        let dryRun = host.mode == .dryRun

        // Wait for fresh frame if a previous stop/NACK invalidated old frames.
        if let after = freshAfter {
            guard await frames.waitForFrame(after: after, timeout: 5.0) != nil else {
                finishTask(taskID, state: "stopped", note: "Timed out waiting for a fresh screen frame.", errorCode: "frame")
                return
            }
            freshAfter = nil
        }
        guard await frames.waitForFirst(timeout: 5.0) != nil else {
            finishTask(taskID, state: "stopped", note: "No screen frames captured. Check Screen Recording permission.", errorCode: "capture")
            return
        }

        var currentTitle = title
        var pendingAudioWAV = initialAudioWAV
        var blockedAudioReason: String?
        var saidInTask = false
        var confirmed: [String] = []
        var feedback: [String] = []
        var notes: [String] = []
        var extraImages: [Data] = []
        var timings: [ActionClock] = []
        var lastMutatingDispatchT: Double?
        let normalized = transport.usesNormalizedGrid

        var turn = 0
        while turn < settings.maxTurns {
            if Task.isCancelled || closed {
                finishTask(taskID, state: "stopped", note: "Stopped.", errorCode: nil)
                return
            }
            if clock.now() - startedAt > settings.maxSeconds {
                finishTask(taskID, state: "stopped", note: "Task timed out.", errorCode: "timeout")
                return
            }
            turn += 1
            guard let frame = await frames.newest() else {
                finishTask(taskID, state: "stopped", note: "Lost screen capture.", errorCode: "capture")
                return
            }

            let requestT = clock.now()
            // Update feedback clocks for previous turns whose app response frame is now included.
            for i in timings.indices {
                if timings[i].appResponseT != nil && timings[i].feedbackT == nil,
                   let seq = timings[i].appFrameSeq, seq <= frame.seq {
                    timings[i].feedbackT = requestT
                    host.onClock(timings[i].report())
                }
            }

            let turnAudio = pendingAudioWAV
            let held = await host.currentHeldInputs()
            let context = PromptBuilder.buildContext(
                task: currentTitle,
                frame: frame,
                turn: turn,
                maxTurns: settings.maxTurns,
                held: held,
                confirmed: confirmed,
                feedback: feedback,
                notes: notes,
                dryRun: dryRun,
                normalized: normalized,
                attachedAudio: turnAudio != nil
            )
            feedback.removeAll()
            let turnImages = [frame.jpeg] + extraImages
            extraImages.removeAll()
            let system = PromptBuilder.systemPrompt(normalized: normalized)

            setLabel(.thinking)

            // Stream lines from the model and dispatch each complete line immediately.
            let parseWidth = normalized ? 1001 : frame.width
            let parseHeight = normalized ? 1001 : frame.height

            struct QueuedLine: Sendable {
                let parsed: ParsedLine
                let lineStartT: Double
                let lineDoneT: Double
                let headersT: Double
            }

            let (lineStream, lineCont) = AsyncStream<QueuedLine>.makeStream()
            let streamErrBox = LockedBox<Error?>(nil)
            let headersBox = LockedBox<Double?>(nil)
            let feedbackBox = LockedBox<[String]>([])
            let countBox = LockedBox<Int>(0)

            let producer = Task { [transport, clock] in
                struct ParseState {
                    var parser: LineParser
                    var lineStart: Double?
                }
                let stateBox = LockedBox(ParseState(parser: LineParser(width: parseWidth, height: parseHeight), lineStart: nil))
                do {
                    try await transport.stream(
                        system: system,
                        prompt: context,
                        images: turnImages,
                        audioWAV: turnAudio,
                        timeout: 60,
                        onHeaders: {
                            headersBox.withLock { if $0 == nil { $0 = clock.now() } }
                        },
                        receive: { chunk in
                            let now = clock.now()
                            let hT = headersBox.withLock {
                                if $0 == nil { $0 = now }
                                return $0!
                            }
                            let (parsedList, startT): ([ParsedLine], Double) = stateBox.withLock { s in
                                if s.lineStart == nil && !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    s.lineStart = now
                                }
                                let start = s.lineStart ?? now
                                let list = s.parser.feed(chunk)
                                if chunk.contains("\n") {
                                    s.lineStart = s.parser.buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : now
                                }
                                return (list, start)
                            }
                            for item in parsedList {
                                let resolved: ParsedLine? = normalized
                                    ? Policy.pixels(item, width: frame.width, height: frame.height)
                                    : item
                                guard let p = resolved else { continue }
                                if case .rejected(let reason) = p.result {
                                    feedbackBox.withLock { $0.append("rejected '\(p.raw)': \(reason)") }
                                    continue
                                }
                                countBox.withLock { $0 += 1 }
                                lineCont.yield(QueuedLine(
                                    parsed: p,
                                    lineStartT: startT,
                                    lineDoneT: now,
                                    headersT: hT
                                ))
                            }
                        }
                    )
                    let now = clock.now()
                    let hT = headersBox.withLock { $0 ?? now }
                    let (flushed, startT): ([ParsedLine], Double) = stateBox.withLock { s in
                        (s.parser.flush(), s.lineStart ?? now)
                    }
                    for item in flushed {
                        let resolved: ParsedLine? = normalized
                            ? Policy.pixels(item, width: frame.width, height: frame.height)
                            : item
                        guard let p = resolved else { continue }
                        if case .rejected(let reason) = p.result {
                            feedbackBox.withLock { $0.append("rejected '\(p.raw)': \(reason)") }
                            continue
                        }
                        countBox.withLock { $0 += 1 }
                        lineCont.yield(QueuedLine(
                            parsed: p,
                            lineStartT: startT,
                            lineDoneT: now,
                            headersT: hT
                        ))
                    }
                } catch {
                    streamErrBox.withLock { $0 = error }
                }
                lineCont.finish()
            }

            var doneSummary: String?
            var turnAbortedReason: String?
            var turnHadStaleTarget = false
            var turnEndedForAppSwitch = false

            for await item in lineStream {
                if Task.isCancelled || closed {
                    producer.cancel()
                    finishTask(taskID, state: "stopped", note: "Stopped.", errorCode: nil)
                    return
                }
                guard let cmd = item.parsed.command else { continue }
                // Handle direct-audio `note "heard: ..."` metadata inside the runtime so it
                // updates the task title cleanly without emitting a noisy step or host round-trip.
                if case .note(let text) = cmd, let heard = Self.parseHeardNote(text) {
                    pendingAudioWAV = nil
                    if heard.isSilence {
                        blockedAudioReason = "No clear speech heard. Hold the talk key, speak, then release."
                    } else {
                        if currentTitle == Self.voicePlaceholderTitle {
                            currentTitle = heard.heard
                            updateTitle(taskID, currentTitle)
                        }
                        if Self.isGreetingOnly(heard.heard) {
                            blockedAudioReason = "Hi! Tell me what you'd like me to do on your Mac."
                        }
                    }
                    continue
                }
                if let reason = blockedAudioReason, cmd.isMutating || cmd.verb == "move" {
                    producer.cancel()
                    if !saidInTask { host.onSay(reason) }
                    finishTask(taskID, state: "done", note: reason, errorCode: nil)
                    return
                }
                let entry = ActionClock(
                    cmdID: nextCmdID(),
                    frameT: frame.ts,
                    requestT: requestT,
                    headersT: item.headersT,
                    lineStartT: item.lineStartT,
                    lineDoneT: item.lineDoneT
                )
                let outcome = await dispatchOne(
                    cmd: cmd,
                    rawLine: item.parsed.raw,
                    frame: frame,
                    taskTitle: currentTitle,
                    confirmed: confirmed,
                    clockEntry: entry
                )
                var finishedClock = outcome.clock
                timings.append(finishedClock)

                if outcome.sayText != nil {
                    saidInTask = true
                }
                if let note = outcome.noteText {
                    notes.append(note)
                    appendNote(taskID, note)
                }
                if let img = outcome.inspectImage {
                    extraImages.append(img)
                    feedback.append("inspect: zoomed image attached (second image)")
                }
                if outcome.mutated, let dt = finishedClock.dispatchedT {
                    lastMutatingDispatchT = dt
                }
                if let summary = outcome.doneSummary {
                    doneSummary = summary
                }

                if outcome.denied {
                    confirmed.append("\(item.parsed.raw) (denied: \(outcome.error ?? "blocked"))")
                    turnAbortedReason = outcome.error ?? "Command blocked for safety."
                    producer.cancel()
                    break
                } else if let err = outcome.error {
                    confirmed.append("\(item.parsed.raw) (error: \(err))")
                    feedback.append("\(item.parsed.raw) failed: \(err)")
                    if let stop = outcome.stopReason {
                        turnAbortedReason = stop
                        producer.cancel()
                        break
                    }
                    if err == "stale_target" {
                        turnHadStaleTarget = true
                        producer.cancel()
                        break
                    }
                    turnAbortedReason = err
                    producer.cancel()
                    break
                } else {
                    confirmed.append("\(item.parsed.raw) (\(dryRun ? "ok, simulated" : "ok"))")
                    // Opening an app changes focus and screen completely: stop consuming
                    // any remaining greedy commands from this turn and re-observe first.
                    if case .open = cmd, !dryRun {
                        turnEndedForAppSwitch = true
                        producer.cancel()
                        break
                    }
                    // Record app response time asynchronously for mutating commands.
                    if !dryRun && outcome.mutated, let dt = finishedClock.dispatchedT {
                        if let changed = await frames.waitForChange(after: dt, timeout: min(0.4, settings.settleTimeout)) {
                            finishedClock.appResponseT = changed.ts
                            finishedClock.appFrameSeq = changed.seq
                            timings[timings.count - 1] = finishedClock
                            host.onClock(finishedClock.report())
                        }
                    }
                }
            }

            _ = await producer.result
            feedback.append(contentsOf: feedbackBox.withLock { $0 })

            if Task.isCancelled || closed {
                finishTask(taskID, state: "stopped", note: "Stopped.", errorCode: nil)
                return
            }

            if let streamErr = streamErrBox.withLock({ $0 }), turnAbortedReason == nil && !turnHadStaleTarget && !turnEndedForAppSwitch {
                if !(streamErr is CancellationError) {
                    finishTask(taskID, state: "stopped", note: streamErr.localizedDescription, errorCode: "provider")
                    return
                }
            }

            if let abort = turnAbortedReason {
                finishTask(taskID, state: "stopped", note: abort, errorCode: "stopped")
                return
            }

            if turnEndedForAppSwitch {
                if let dt = lastMutatingDispatchT {
                    _ = await frames.waitForChange(after: dt, timeout: max(1.2, settings.settleTimeout))
                }
                continue
            }

            if turnHadStaleTarget {
                if await frames.waitForSeq(greaterThan: frame.seq, timeout: 5.0) == nil {
                    finishTask(taskID, state: "stopped", note: "No fresh frame after stale target.", errorCode: "stale")
                    return
                }
                continue
            }

            if countBox.withLock({ $0 }) == 0 {
                feedback.append("Your last reply had no valid command lines. Reply with commands only.")
                continue
            }

            if let summary = doneSummary {
                if !dryRun && lastMutatingDispatchT != nil {
                    // Settle to allow the target app to repaint after the last real action.
                    if let dt = lastMutatingDispatchT {
                        _ = await frames.waitForChange(after: dt, timeout: settings.settleTimeout)
                    }
                    let verifyTitle = currentTitle == Self.voicePlaceholderTitle ? summary : currentTitle
                    let verified = await verifyDone(title: verifyTitle, summary: summary, lastDispatchT: lastMutatingDispatchT!)
                    switch verified {
                    case .confirmed:
                        finishTask(taskID, state: "done", note: summary, errorCode: nil)
                        return
                    case .notYet(let p):
                        if turn < settings.maxTurns {
                            feedback.append(String(format: "Verifier thinks the task is not done yet (p=%.2f). Check the screen and continue.", p))
                            continue
                        }
                        finishTask(
                            taskID,
                            state: "stopped",
                            note: String(format: "Unverified. Model said done, but the latest screenshot scored %.2f. Check the target app.", p),
                            errorCode: "unverified"
                        )
                        return
                    case .unavailable(let reason):
                        finishTask(
                            taskID,
                            state: "stopped",
                            note: "Unverified. \(reason)",
                            errorCode: "unverified"
                        )
                        return
                    }
                } else {
                    finishTask(taskID, state: "done", note: summary, errorCode: nil)
                    return
                }
            }

            if let reason = blockedAudioReason {
                if !saidInTask { host.onSay(reason) }
                finishTask(taskID, state: "done", note: reason, errorCode: nil)
                return
            }

            // Wait for screen reaction before starting the next planner turn.
            if !dryRun, let dt = lastMutatingDispatchT {
                _ = await frames.waitForChange(after: dt, timeout: settings.settleTimeout)
            }
        }

        finishTask(taskID, state: "stopped", note: "Reached the \(settings.maxTurns)-turn limit.", errorCode: "max_turns")
    }

    private enum VerificationOutcome {
        case confirmed(Double)
        case notYet(Double)
        case unavailable(String)
    }

    private func verifyDone(title: String, summary: String, lastDispatchT: Double) async -> VerificationOutcome {
        setLabel(.thinking, detail: "Verifying…", force: true)
        guard let latest = await frames.newest(), latest.ts > lastDispatchT else {
            return .unavailable("No fresh screen frame arrived after the action. Check the target before repeating.")
        }
        do {
            let p = try await transport.decide(
                risk: false,
                context: "Task: \(title)\nExpected effect: \(summary)",
                image: latest.jpeg
            )
            if p >= settings.doneThreshold {
                return .confirmed(p)
            }
            return .notYet(p)
        } catch {
            host?.onLog("Visual verification failed: \(error.localizedDescription)")
            return .unavailable("Visual verifier could not confirm (\(error.localizedDescription)). Check the target before repeating.")
        }
    }

    // MARK: - Single Command Dispatch & Safety Gate

    private func dispatchOne(
        cmd: Command,
        rawLine: String,
        frame: AgentFrame,
        taskTitle: String,
        confirmed: [String],
        clockEntry: ActionClock
    ) async -> DispatchOutcome {
        guard let host else {
            return DispatchOutcome(error: "closed", clock: clockEntry)
        }
        var entry = clockEntry
        var outcome = DispatchOutcome(clock: entry)
        let cmdID = entry.cmdID

        host.onSafety(SafetyEvent(cmdID: cmdID), finished: false)

        // Side-effect-free commands handled inside the agent.
        switch cmd {
        case .say(let text):
            host.onSay(text)
            outcome.sayText = text
        case .note(let text):
            outcome.noteText = text
        case .done(let text):
            outcome.doneSummary = text.isEmpty ? "Done" : text
        case .inspect(let x, let y, let w, let h):
            host.onInk(InkDraw(shape: "rect", x: Double(x), y: Double(y), w: Double(w), h: Double(h), ttlMs: 1200))
            if let crop = FrameImaging.cropInspect(jpeg: frame.jpeg, x: x, y: y, w: w, h: h) {
                outcome.inspectImage = crop
            }
        case .highlight(let x, let y, let w, let h, let label):
            host.onInk(InkDraw(shape: "highlight", x: Double(x), y: Double(y), w: Double(w), h: Double(h), text: label, ttlMs: 4500))
        default:
            break
        }

        // Safety gate.
        let held = Set(await host.currentHeldInputs())
        let decision = Policy.check(cmd, held: held)
        let liveInput = host.mode != .dryRun

        switch decision {
        case .block:
            host.onSafety(SafetyEvent(cmdID: cmdID, risk: 1.0, outcome: "block", reason: "Blocked destructive command"), finished: true)
            entry.dispatchedT = clock.now()
            host.onClock(entry.report())
            outcome.denied = true
            outcome.error = "Blocked for safety"
            outcome.clock = entry
            return outcome

        case .confirm:
            host.onSafety(SafetyEvent(cmdID: cmdID, outcome: "confirm", reason: "Requires confirmation"), finished: true)
            if liveInput {
                let approved = await askConfirmation(cmdID: cmdID, summary: confirmSummary(rawLine, held: held))
                if !approved {
                    entry.dispatchedT = clock.now()
                    host.onClock(entry.report())
                    outcome.denied = true
                    outcome.error = "Cancelled by user"
                    outcome.clock = entry
                    return outcome
                }
            }

        case .assess:
            var risk: Double?
            var needsConfirm = false
            var reason: String?
            if liveInput && settings.confirmRisky {
                let sensitiveHit = Policy.sensitive(rawLine) || Policy.sensitive(taskTitle)
                if settings.confirmAll {
                    needsConfirm = true
                    reason = "Confirm all enabled"
                } else if sensitiveHit || settings.decider != nil {
                    let ctx = "Task: \(taskTitle)\nRecent: \(confirmed.suffix(4).joined(separator: "; "))\nNext command: \(rawLine)"
                    if let p = try? await transport.decide(risk: true, context: ctx, image: frame.jpeg) {
                        risk = p
                        if p >= settings.riskThreshold {
                            needsConfirm = true
                            reason = String(format: "Risk %.0f%%", p * 100)
                        }
                    } else if sensitiveHit {
                        needsConfirm = true
                        reason = "Sensitive action"
                    }
                }
            }
            host.onSafety(SafetyEvent(cmdID: cmdID, risk: risk, outcome: needsConfirm ? "confirm" : "allow", reason: reason), finished: true)
            if needsConfirm {
                let approved = await askConfirmation(cmdID: cmdID, summary: confirmSummary(rawLine, held: held))
                if !approved {
                    entry.dispatchedT = clock.now()
                    host.onClock(entry.report())
                    outcome.denied = true
                    outcome.error = "Cancelled by user"
                    outcome.clock = entry
                    return outcome
                }
            }

        case .allow:
            host.onSafety(SafetyEvent(cmdID: cmdID, outcome: "allow"), finished: true)
        }

        // Execute on the client backend.
        setLabel(.working, detail: Self.progressLabel(for: cmd), force: true)
        let actionStartedT = clock.now()
        let wireCmd = AgentCommand(id: cmdID, line: rawLine, frameSeq: frame.seq, mode: host.mode)
        let result = await host.executeCommand(wireCmd)
        entry.dispatchedT = result.ok ? actionStartedT : clock.now()
        host.onClock(entry.report())
        outcome.clock = entry

        if !result.ok {
            outcome.error = result.error ?? "Execution failed"
            if result.error == "text_write_uncertain" || result.error == "secure_text_field" {
                outcome.stopReason = "Check the target field before continuing. Text entry stopped."
            }
            return outcome
        }

        outcome.mutated = cmd.isMutating
        return outcome
    }

    private func confirmSummary(_ line: String, held: Set<String>) -> String {
        held.isEmpty ? line : "\(line) (held: \(held.sorted().joined(separator: ", ")))"
    }

    private func askConfirmation(cmdID: String, summary: String) async -> Bool {
        guard let host else { return false }
        let req = ConfirmRequest(
            confirmID: "cfm_" + UUID().uuidString.prefix(12).lowercased(),
            cmdID: cmdID,
            summary: summary,
            countdown: max(1, min(10, settings.countdown))
        )
        setLabel(.waiting)
        let approved = await host.requestConfirmation(req)
        setLabel(.working)
        return approved
    }

    // MARK: - Helpers

    private func nextCmdID() -> String {
        cmdSerial += 1
        return String(format: "c_%012llu", cmdSerial)
    }

    private static func progressLabel(for cmd: Command) -> String {
        switch cmd {
        case .open(let app): return "Opening \(app)"
        case .click: return "Clicking"
        case .double: return "Double-clicking"
        case .drag: return "Dragging"
        case .scroll: return "Scrolling"
        case .type: return "Typing"
        case .press(let keys): return "Pressing \(keys.joined(separator: "+"))"
        case .move: return "Moving pointer"
        case .wait: return "Waiting"
        case .inspect: return "Looking closer"
        case .highlight(_, _, _, _, let label):
            return label.map { "Pointing at \($0)" } ?? "Highlighting"
        case .say: return "Replying"
        case .done: return "Finishing"
        default: return "Working"
        }
    }

    private func setLabel(_ label: AgentLabel, detail: String? = nil, force: Bool = false) {
        guard force || detail != nil || label != currentLabel else { return }
        currentLabel = label
        host?.onLabel(LabelUpdated(label, detail: detail))
    }

    private func emitTask(_ t: TaskRecordInternal) {
        host?.onTask(TaskUpdated(taskID: t.id, state: t.state, title: t.title, notes: t.notes))
    }

    private func updateTitle(_ taskID: String, _ newTitle: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[idx].title = newTitle
        emitTask(tasks[idx])
    }

    private func appendNote(_ taskID: String, _ note: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[idx].notes.append(note)
        emitTask(tasks[idx])
    }

    private func finishTask(_ taskID: String, state: String, note: String?, errorCode: String?) {
        if let idx = tasks.firstIndex(where: { $0.id == taskID }) {
            tasks[idx].state = state
            if let note, !note.isEmpty {
                tasks[idx].notes.append(note)
            }
            emitTask(tasks[idx])
        }
        if let code = errorCode {
            let msg = code == "unverified" ? "Task ended without verification" : (note ?? "Task failed")
            host?.onError(ErrorEvent(code: code, message: msg))
        }
    }
}

/// Tiny lock wrapper for Sendable closures in streaming callbacks.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
