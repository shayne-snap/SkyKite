import AppKit
import Foundation
import SkyKiteAgent
import SkyKiteCore

public struct SessionConfig: Sendable {
    public var mode: InputMode = .dryRun
    public var driveConsent = false
    public var targetApp: String?
    public var capture = CaptureOptions()
    public var captureEnabled = true
    public var demoFrame = false
    public var targetIdentity: ProcessIdentity?
    /// Without an overlay (skykite-client), confirmations are answered by this policy.
    public var autoConfirm: Bool? = nil
    public var staleMs: Double = 1500
    public var flyBeforeActing = true
    /// Stop a running command when the user touches the mouse or keyboard.
    /// nil = by mode: on for drive and dry-run, off for background (the user
    /// keeps working while SkyKite acts inside another app; Esc twice still
    /// stops everything).
    public var interruptOnUserInput: Bool? = nil
    public var interruptsOnInput: Bool { interruptOnUserInput ?? (mode != .background) }
    /// Live mode: play the agent's voice (PCM16 24 kHz).
    public var speakLive = false
    public init() {}
}

/// What the UI (or skykite-client) hears about. All callbacks run on the main queue.
public struct SessionEvents {
    public var log: (String) -> Void = { _ in }
    public var connected: (SessionReady) -> Void = { _ in }
    public var disconnected: (String) -> Void = { _ in }
    public var label: (LabelUpdated) -> Void = { _ in }
    public var task: (TaskUpdated) -> Void = { _ in }
    public var clock: (ClockReport) -> Void = { _ in }
    public var say: (String) -> Void = { _ in }
    public var error: (ErrorEvent) -> Void = { _ in }
    public var commandDone: (AgentCommand, ExecOutcome) -> Void = { _, _ in }
    public var safety: (SafetyEvent, Bool) -> Void = { _, _ in }  // (event, finished)
    public var confirmRequested: (ConfirmRequest) -> Void = { _ in }
    public var frame: (CapturedFrame) -> Void = { _ in }
    public var liveState: (LiveState) -> Void = { _ in }
    public var liveTranscript: (LiveTranscript) -> Void = { _ in }
    public var liveActivity: (LiveActivity) -> Void = { _ in }
    public var axQuery: (Int, Double) -> Void = { _, _ in }  // (elements, ms)
    public init() {}
}

/// Single-process SkyKite session: captures frames, feeds them straight into
/// the in-process `AgentRuntime`, runs actions through `Executor`, and enforces
/// user-priority input interruption and Esc-twice emergency stop.
public final class ClientSession: AgentHost, @unchecked Sendable {
    public let config: SessionConfig
    public let agentSettings: AgentSettings
    public var events = SessionEvents()
    public let clock = SessionClock()
    public let executor: Executor
    public let overlay: OverlayController?
    public let sessionID = "s_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()

    public private(set) var agent: AgentRuntime!
    public private(set) var isOpen = false
    public private(set) var busy = false
    private var busyWithInput = false
    public private(set) var stopped = false
    public private(set) var live: LiveState?
    public private(set) var framesSent = 0

    var capturer: ScreenCapturer?
    var tap: UserInputTap?
    var history: FrameHistory
    var frames: [UInt32: Mapping] = [:]
    var latest: Mapping?
    private let simulation = Executor(mode: .dryRun)
    private var generation = UUID()
    private var pendingCommandContinuation: CheckedContinuation<CommandResult, Never>?
    private var pendingConfirmations: [String: CheckedContinuation<Bool, Never>] = [:]
    var inFlight: AgentCommand?
    let work = DispatchQueue(label: "skykite.exec")
    let axWork = DispatchQueue(label: "skykite.ax")
    lazy var voice = VoicePlayer()
    var capturing = false
    var appObservers: [NSObjectProtocol] = []
    private let pttLock = NSLock()
    private var pttBuffer = Data()
    private let maxPTTBytes = 24_000 * 2 * 120

    public var mode: InputMode { config.mode }
    public var driveConsent: Bool { config.driveConsent }
    public var targetApp: String? { config.targetApp }

    public init(
        config: SessionConfig,
        agentSettings: AgentSettings = AgentSettings(),
        overlay: OverlayController? = nil,
        transport: ModelTransport? = nil
    ) {
        self.config = config
        self.agentSettings = agentSettings
        self.overlay = overlay
        self.executor = Executor(mode: config.mode, targetApp: config.targetApp, clock: clock)
        self.history = FrameHistory(staleMs: config.staleMs)
        self.agent = AgentRuntime(settings: agentSettings, host: self, clock: clock, transport: transport)
    }

    func backend(for command: AgentCommand) -> Executor? {
        guard !stopped else { return nil }
        if command.mode == .dryRun { return simulation }
        guard command.mode == config.mode,
              config.mode != .drive || config.driveConsent else { return nil }
        return executor
    }

    // MARK: - Lifecycle

    public func start() {
        stopped = false
        if config.demoFrame && config.mode == .dryRun {
            isOpen = true
            overlay?.model.onStop = { [weak self] in self?.userStop() }
            if let display = Displays.all().first, let frame = Self.sampleFrame(display: display, ts: clock.now()) {
                sendFrame(frame)
            }
            let ready = SessionReady(sessionID: sessionID, provider: agentSettings.provider)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOpen else { return }
                self.events.log("in-process session ready, mode \(self.config.mode.rawValue)")
                self.events.connected(ready)
            }
            return
        }

        // Start only after the takeover tap is installed in drive mode.
        let t = UserInputTap(clock: clock, moveThreshold: 8)
        let interrupts = config.interruptsOnInput
        t.agentBusy = { [weak self] in
            guard let self, interrupts else { return false }
            return self.busyWithInput || !self.executor.held.isEmpty
        }
        t.onDecision = { [weak self] d, input in
            DispatchQueue.main.async { self?.userInput(d, input: input) }
        }
        if !t.start() {
            if config.mode == .drive {
                events.disconnected("All Screen mode requires Accessibility permission")
                return
            }
            events.log("input tap unavailable; user takeover detection is off")
        }
        tap = t
        isOpen = true
        overlay?.model.onStop = { [weak self] in self?.userStop() }
        overlay?.model.onConfirm = { [weak self] id, ok in
            self?.resolveConfirmation(id: id, approved: ok)
        }
        installCrashRelease()

        if config.captureEnabled { startCapture() }
        let ready = SessionReady(sessionID: sessionID, provider: agentSettings.provider)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            self.events.log("in-process session ready, mode \(self.config.mode.rawValue)")
            self.events.connected(ready)
        }
    }

    public func close() {
        isOpen = false
        stopped = true
        halt(nack: nil)
        appObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appObservers.removeAll()
        capturing = true  // no more retries
        capturer?.stop()
        tap?.stop()
        voice.stop()
        let runtime = agent
        Task { await runtime?.close() }
    }

    static func sampleFrame(display: DisplayGeometry, ts: Double) -> CapturedFrame? {
        let width = 1280, height = 720
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let bytes = bitmap.bitmapData else { return nil }
        memset(bytes, 245, bitmap.bytesPerRow * height)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [:]) else { return nil }
        return CapturedFrame(
            jpeg: jpeg, seq: 1, ts: ts, width: width, height: height,
            display: display, changedRect: nil, windows: nil
        )
    }

    func startCapture() {
        let c = ScreenCapturer(options: configCapture(), clock: clock) { [weak self] f in
            DispatchQueue.main.async { self?.sendFrame(f) }
        }
        c.onLog = { [weak self] m in DispatchQueue.main.async { self?.events.log(m) } }
        c.onError = { [weak self] e in
            DispatchQueue.main.async {
                self?.events.log(e)
                if e.contains("target app exited") { self?.capturing = false }
            }
        }
        capturer = c
        capturing = true
        Task {
            do { try await c.start() } catch {
                await MainActor.run {
                    self.capturing = false
                    self.events.log("capture failed: \(error.localizedDescription)")
                }
            }
        }
        watchTargetApp()
    }

    func watchTargetApp() {
        guard config.targetApp != nil, appObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let retry: (Notification) -> Void = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self, self.isOpen, !self.capturing else { return }
                self.capturer?.stop()
                self.events.log("capture: retrying target app")
                self.startCapture()
            }
        }
        appObservers = [
            ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: retry),
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: retry),
        ]
    }

    func configCapture() -> CaptureOptions {
        var o = config.capture
        if o.targetApp == nil { o.targetApp = config.targetApp }
        return o
    }

    // MARK: - User Input API

    public func resumeInput() {
        stopped = false
        tap?.resetKillSwitch()
    }

    public func sendText(_ text: String) {
        resumeInput()
        let runtime = agent
        Task { await runtime?.submitText(text) }
    }

    public func sendAudio(_ chunk: Data, seq _: UInt32 = 0) {
        // While speaker playback is active in Live mode, send zeroed silence so
        // MacBook speakers never loop back into the mic and self-interrupt Gemini.
        let liveChunk = voice.isSpeaking ? Data(count: chunk.count) : chunk
        if agent?.enqueueLiveAudio(liveChunk) == true {
            return
        }
        pttLock.lock()
        if pttBuffer.count + chunk.count <= maxPTTBytes {
            pttBuffer.append(chunk)
        }
        pttLock.unlock()
    }

    public func endAudio() {
        pttLock.lock()
        let pcm = pttBuffer
        pttBuffer.removeAll()
        pttLock.unlock()
        guard !pcm.isEmpty else { return }
        let runtime = agent
        Task { await runtime?.transcribeAndRun(pcm) }
    }

    public func startLive(provider: String? = nil) {
        resumeInput()
        let runtime = agent
        Task { await runtime?.startLive(provider: provider) }
    }

    public func stopLive() {
        voice.flush()
        let runtime = agent
        Task { await runtime?.stopLive() }
    }

    func sendFrame(_ f: CapturedFrame) {
        guard isOpen else { return }
        framesSent += 1
        history.record(seq: f.seq, ts: f.ts, changedRect: f.changedRect)
        frames[f.seq] = f.mapping
        if frames.count > 64, let oldest = frames.keys.min() { frames[oldest] = nil }
        latest = f.mapping
        events.frame(f)
        let agentFrame = AgentFrame(
            jpeg: f.jpeg,
            width: f.width,
            height: f.height,
            seq: f.seq,
            ts: f.ts,
            displayID: f.display.id,
            widthPt: f.display.widthPt,
            heightPt: f.display.heightPt,
            changed: f.changedRect != [],
            changedRect: f.changedRect,
            windows: f.windows
        )
        let runtime = agent
        Task { await runtime?.pushFrame(agentFrame) }
    }

    /// Exposed for tests verifying privacy of frontmost app reporting.
    static func reportedFrontmost(name: String?, pid: pid_t?, hasTarget: Bool, targetPID: pid_t?) -> String? {
        guard hasTarget else { return name }
        guard let pid, let targetPID, pid == targetPID else { return nil }
        return name
    }

    // MARK: - AgentHost

    public func currentHeldInputs() async -> [String] {
        await withCheckedContinuation { cont in
            work.async {
                cont.resume(returning: self.executor.held.names)
            }
        }
    }

    public func executeCommand(_ cmd: AgentCommand) async -> CommandResult {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    cont.resume(returning: CommandResult(cmdID: cmd.id, ok: false, at: 0, error: "closed"))
                    return
                }
                self.runCommand(cmd, continuation: cont)
            }
        }
    }

    private func runCommand(_ cmd: AgentCommand, continuation: CheckedContinuation<CommandResult, Never>) {
        inFlight = cmd
        pendingCommandContinuation = continuation
        busy = true

        guard let backend = backend(for: cmd) else {
            finish(cmd, ExecOutcome(ok: false, error: "mode_unavailable", via: "none"))
            return
        }
        let ticket = generation
        let mapping = cmd.frameSeq.flatMap { frames[$0] } ?? latest
        let parsed = CommandParser.parse(cmd.line, width: mapping?.shotW, height: mapping?.shotH)
        guard let p = parsed, let command = p.command else {
            var reason = "unparsed"
            if case .rejected(let r)? = parsed?.result { reason = r }
            finish(cmd, ExecOutcome(ok: false, error: "bad_command: \(reason)", via: "none"))
            return
        }
        if let pt = command.point, history.isStale(seq: cmd.frameSeq, now: clock.now(), point: pt) {
            finish(cmd, ExecOutcome(ok: false, error: "stale_target", via: "none"))
            return
        }
        let isRawInput: Bool = {
            switch command {
            case .open, .wait, .say, .done, .note, .inspect, .highlight, .taskAdd, .taskActivate, .taskDone:
                return false
            default:
                return true
            }
        }()
        busyWithInput = isRawInput
        // Never block the serial input queue (and therefore Stop) on a wait.
        if case .wait(let ms) = command {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.finish(cmd, ExecOutcome(ok: true, via: "noop", postedAt: self.clock.now()))
            }
            return
        }
        var target: CGPoint?
        if let pt = command.point, let m = mapping {
            let g = m.toGlobal(Double(pt.x), Double(pt.y))
            target = CGPoint(x: g.x, y: g.y)
        }
        let run = { [weak self] in
            guard let self, self.generation == ticket else { return }
            if let identity = self.config.targetIdentity,
               self.capturer?.bound != identity || !ProcessIdentity.stillBound(identity, current: ProcessIdentity.of(identity.pid)) {
                self.finish(cmd, ExecOutcome(ok: false, error: "target_changed", via: "none"))
                return
            }
            self.work.async {
                let out = backend.execute(command, mapping: mapping)
                DispatchQueue.main.async {
                    if self.generation == ticket { self.finish(cmd, out) }
                }
            }
        }
        if let o = overlay, let t = target, config.flyBeforeActing {
            o.model.fly(to: t) { run() }
        } else {
            run()
        }
    }

    /// What the agent gets for one command: `error` and `observed` only, never `localNote`.
    func commandResult(_ cmd: AgentCommand, _ out: ExecOutcome) -> CommandResult {
        CommandResult(cmdID: cmd.id, ok: out.ok, at: out.postedAt ?? clock.now(), error: out.error, observed: out.observed)
    }

    func finish(_ cmd: AgentCommand, _ out: ExecOutcome) {
        guard inFlight?.id == cmd.id else { return }
        inFlight = nil
        busy = false
        busyWithInput = false
        let cont = pendingCommandContinuation
        pendingCommandContinuation = nil
        // The local note may name another app: log and show it, never pass it to the model.
        if let note = out.localNote {
            events.log("cmd \(cmd.id): \(note)")
            if let o = overlay { o.model.showError(o.visibleToCapture ? "Blocked by another app" : note) }
        }
        events.commandDone(cmd, out)
        cont?.resume(returning: commandResult(cmd, out))
    }

    public func requestConfirmation(_ req: ConfirmRequest) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else {
                    cont.resume(returning: false)
                    return
                }
                self.events.confirmRequested(req)
                if let o = self.overlay {
                    self.pendingConfirmations[req.confirmID] = cont
                    o.model.requestConfirm(id: req.confirmID, summary: req.summary, countdown: min(req.countdown, 10))
                } else {
                    let ok = self.config.autoConfirm ?? false
                    self.events.log("confirmation \(ok ? "approved" : "denied") by policy")
                    cont.resume(returning: ok)
                }
            }
        }
    }

    private func resolveConfirmation(id: String, approved: Bool) {
        if let cont = pendingConfirmations.removeValue(forKey: id) {
            cont.resume(returning: approved)
        }
    }

    public func queryAXElements() async -> [AXElementInfo] {
        guard !config.demoFrame else { return [] }
        return await withCheckedContinuation { cont in
            DispatchQueue.main.async { [weak self] in
                guard let self else { cont.resume(returning: []); return }
                let target = self.config.targetApp
                let bound = target != nil ? self.capturer?.bound : nil
                let mapping = self.latest
                let t0 = Date()
                self.axWork.async {
                    let app = AXSearch.app(target: target, bound: bound)
                    let (_, els) = AXSearch.elements(of: app, mapping: mapping)
                    DispatchQueue.main.async {
                        self.events.axQuery(els.count, Date().timeIntervalSince(t0) * 1000)
                        cont.resume(returning: els)
                    }
                }
            }
        }
    }

    public func onLabel(_ l: LabelUpdated) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if l.label == "Paused" || l.label == "Listening" {
                self.overlay?.model.setLabel(l.label, detail: l.detail)
            } else {
                self.overlay?.model.setLabel(l.label, detail: l.detail)
            }
            self.events.label(l)
        }
    }

    public func onTask(_ t: TaskUpdated) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if t.state == "done", self.overlay?.model.state != .error {
                self.overlay?.model.set(state: .done)
            }
            self.events.task(t)
        }
    }

    public func onSay(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.overlay?.model.say(text)
            self.events.say(text)
        }
    }

    public func onInk(_ i: InkDraw) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let o = self.overlay, let m = self.latest else { return }
            let a = m.toGlobal(i.x, i.y), b = m.toGlobal(i.x + i.w, i.y + i.h)
            o.model.draw(.init(
                shape: i.shape,
                rect: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y),
                color: Theme.Palette.canopy,
                until: BuddyModel.now + Double(i.ttlMs) / 1000,
                text: i.text
            ))
        }
    }

    public func onSafety(_ s: SafetyEvent, finished: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.events.safety(s, finished)
            if finished && s.outcome == "block" {
                self.overlay?.model.showError(s.reason.map { String($0.prefix(40)) } ?? "Blocked for safety")
            }
        }
    }

    public func onClock(_ c: ClockReport) {
        DispatchQueue.main.async { [weak self] in self?.events.clock(c) }
    }

    public func onError(_ e: ErrorEvent) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.overlay?.model.showError(e.message)
            if e.message.count > 36 {
                self.overlay?.model.say(e.message, animate: false)
            }
            self.events.error(e)
        }
    }

    public func onLiveState(_ l: LiveState) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.live = l.on ? l : nil
            if !l.on { self.voice.flush() }
            self.overlay?.model.set(state: l.on ? .listening : .idle)
            if let e = l.error { self.overlay?.model.showError(e) }
            self.events.liveState(l)
        }
    }

    public func onLiveTranscript(_ t: LiveTranscript) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if t.role == "user" {
                self.overlay?.model.transcript(t.text)
            } else if t.final {
                self.overlay?.model.say(t.text, animate: false)
            } else {
                self.overlay?.model.streamSay(t.text)
            }
            self.events.liveTranscript(t)
        }
    }

    public func onLiveActivity(_ a: LiveActivity) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if a.interrupted { self.voice.flush() }
            if a.who == "user", a.active, !self.busy { self.overlay?.model.set(state: .listening) }
            self.events.liveActivity(a)
        }
    }

    public func onVoiceAudio(_ pcm: Data, sampleRate: Int) {
        guard config.speakLive, !stopped else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.voice.play(pcm, sampleRate: sampleRate)
        }
    }

    public func onLog(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.events.log(message) }
    }

    // MARK: - Stop paths

    func userInput(_ d: InputArbiter.Decision, input: ObservedInput? = nil) {
        switch d {
        case .ignore: return
        case .interrupt:
            if let input { events.log("user takeover (\(input.kind.rawValue))") }
            halt(nack: .userInput)
            overlay?.model.set(state: .paused, text: "Paused · You took control")
            events.label(LabelUpdated(.paused, detail: "You took control"))
        case .killAll:
            halt(nack: .escape)
            stopped = true
            overlay?.model.set(state: .paused, text: "Stopped")
            events.label(LabelUpdated(.paused, detail: "Stopped"))
        }
    }

    public func userStop() {
        stopped = true
        halt(nack: .escape)
    }

    /// Cancel pending work, release held input, notify the in-process agent.
    func halt(nack scope: NackScope?) {
        let interruptedID = inFlight?.id
        inFlight = nil
        busy = false
        busyWithInput = false
        generation = UUID()
        if scope == .escape { voice.flush() }

        let cmdCont = pendingCommandContinuation
        pendingCommandContinuation = nil
        if let cmdCont, let id = interruptedID {
            cmdCont.resume(returning: CommandResult(cmdID: id, ok: false, at: clock.now(), error: "interrupted"))
        }

        let confirms = pendingConfirmations
        pendingConfirmations.removeAll()
        for (_, cont) in confirms { cont.resume(returning: false) }

        let released = work.sync {
            simulation.releaseAll()
            return executor.releaseAll()
        }
        guard let scope else { return }
        events.log("nack \(scope.rawValue) released=\(released)")
        let runtime = agent
        Task { await runtime?.handleNack(scope: scope) }
    }

    /// Release held keys and buttons if the process dies with them down.
    func installCrashRelease() {
        ClientSession.current = self
        atexit { ClientSession.current?.executor.releaseAll() }
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig) { s in
                ClientSession.current?.executor.releaseAll()
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }

    nonisolated(unsafe) static weak var current: ClientSession?
}
