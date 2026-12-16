import Foundation
import SkyKiteCore

/// Events emitted by a realtime multimodal backend (Gemini Live or OpenAI Realtime).
enum LiveBackendEvent: Sendable {
    case toolCall(callID: String, name: String, args: JSONValue)
    case transcriptIn(text: String, final: Bool)
    case transcriptOut(text: String)
    case audioOut(Data, sampleRate: Int)
    case activity(active: Bool)
    case interrupted
    case turnComplete
    case error(String)
    case closed
}

protocol LiveTransport: AnyObject, Sendable {
    var name: String { get }
    var maxFPS: Double { get }
    func connect(system: String, tools: [LiveToolSpec]) async throws
    func sendAudio(_ pcm24k: Data) async throws
    func sendFrame(_ frame: AgentFrame) async throws
    func sendText(_ text: String) async throws
    func sendToolResult(callID: String, name: String, result: JSONValue) async throws
    func events() -> AsyncStream<LiveBackendEvent>
    func close() async
}

struct LiveToolSpec: Sendable {
    let name: String
    let description: String
    let parameters: JSONValue
}

enum LiveToolCatalog {
    static let prompt = """
    You are SkyKite, a voice and screen assistant on the user's Mac. You hear the user live and see their screen as a video (about one frame per second; the newest frame is the current screen).

    Language: ALWAYS reply in the exact same language the user speaks (for example Chinese or English; if the user mixes Chinese and English, reply in Chinese). NEVER switch to an unrelated language. If you only hear background noise or unclear audio, stay silent.

    Turn discipline: Wait for the user to speak before responding. NEVER start talking, check in, or comment on screen changes on your own unless the user asked a question or gave a request.

    Act with tools as soon as the request is clear, even mid-sentence; harmless steps need no permission. Keep replies to one very short sentence shown on screen, and never read out coordinates.

    Tools:
    - act(lines): run SkyKite command lines in order, one per item:
        click @"target"    double @"target"    move @"target"    scroll @"target" 0 5
        type "text"        press enter         press cmd+a       wait 300
      @"target" is a short description of a visible element ("search field", "Search button", "second result"); SkyKite locates it. A ref from find (@t1) also works. Never write pixel coordinates.
      To fill a field: click @"the field", then type "text", then press enter if it should submit.
    - find(target): check whether an element exists and where; returns a ref like t1.
    - highlight(target, label): draw a glowing box + label on screen over a UI element without clicking (use when the user asks "where is X" or "show me").
    - check(question): yes/no question about the current screen, answered by a fast verifier. Use it to confirm an outcome instead of guessing.
    - say(text): show a short message on screen (for things the user must read).
    - task(op, text): op "delegate" hands long or multi-app jobs to the planner (it works while you keep talking; you get a note when it ends), "status" lists tasks, "stop" stops the delegated job.

    If a tool fails, fix it or tell the user in a few words. If the user corrects you, follow the correction.
    """

    static let tools: [LiveToolSpec] = [
        LiveToolSpec(
            name: "act",
            description: "Run SkyKite command lines in order (click @\"target\", type \"text\", press KEY, scroll, wait). Use @\"description\" or a find ref instead of coordinates.",
            parameters: [
                "type": "object",
                "properties": [
                    "lines": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "One command per item.",
                    ],
                ],
                "required": ["lines"],
            ]
        ),
        LiveToolSpec(
            name: "find",
            description: "Locate a visible UI element by description. Returns a ref (t1, t2...) for act, or found=false.",
            parameters: [
                "type": "object",
                "properties": ["target": ["type": "string"]],
                "required": ["target"],
            ]
        ),
        LiveToolSpec(
            name: "highlight",
            description: "Highlight a visible UI element on screen with an optional short label without clicking it.",
            parameters: [
                "type": "object",
                "properties": [
                    "target": ["type": "string"],
                    "label": ["type": "string"],
                ],
                "required": ["target"],
            ]
        ),
        LiveToolSpec(
            name: "check",
            description: "Ask a fast verifier a yes/no question about the current screen.",
            parameters: [
                "type": "object",
                "properties": ["question": ["type": "string"]],
                "required": ["question"],
            ]
        ),
        LiveToolSpec(
            name: "say",
            description: "Show a short message to the user on screen.",
            parameters: [
                "type": "object",
                "properties": ["text": ["type": "string"]],
                "required": ["text"],
            ]
        ),
        LiveToolSpec(
            name: "task",
            description: "Task list and delegation. op: delegate, status, stop.",
            parameters: [
                "type": "object",
                "properties": [
                    "op": ["type": "string", "enum": ["delegate", "status", "stop"]],
                    "text": ["type": "string"],
                ],
                "required": ["op"],
            ]
        ),
    ]
}

// MARK: - Gemini Live WebSocket

final class GeminiLiveTransport: LiveTransport, @unchecked Sendable {
    let model: String
    let name: String
    let maxFPS: Double = 1.0
    private let apiKey: String
    private let baseURL: String
    private let session: URLSession
    private var ws: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private let stream: AsyncStream<LiveBackendEvent>
    private let continuation: AsyncStream<LiveBackendEvent>.Continuation

    init(model: String, apiKey: String, baseURL: String = "https://generativelanguage.googleapis.com/v1beta") throws {
        guard !apiKey.isEmpty else { throw AgentError("Missing GEMINI_API_KEY for Gemini Live.") }
        self.model = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        self.name = "gemini-live:\(self.model)"
        self.apiKey = apiKey
        self.baseURL = baseURL
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpShouldSetCookies = false
        self.session = URLSession(configuration: cfg)
        var cont: AsyncStream<LiveBackendEvent>.Continuation!
        self.stream = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    private func wsURL() throws -> URL {
        if let parsed = URL(string: baseURL), let host = parsed.host {
            let scheme = (parsed.scheme == "http" || parsed.scheme == "ws") ? "ws" : "wss"
            let port = parsed.port.map { ":\($0)" } ?? ""
            let parts = parsed.path.split(separator: "/").map(String.init)
            let version = parts.first(where: { $0.hasPrefix("v") }) ?? "v1beta"
            if let u = URL(string: "\(scheme)://\(host)\(port)/ws/google.ai.generativelanguage.\(version).GenerativeService.BidiGenerateContent") {
                return u
            }
        }
        throw AgentError("Invalid Gemini Live endpoint")
    }

    func connect(system: String, tools: [LiveToolSpec]) async throws {
        var req = URLRequest(url: try wsURL(), timeoutInterval: 30)
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let task = session.webSocketTask(with: req)
        task.maximumMessageSize = 16 << 20
        ws = task
        task.resume()

        let decls: [JSONValue] = tools.map {
            ["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]
        }
        let setup: JSONValue = [
            "setup": [
                "model": .string("models/\(model)"),
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "mediaResolution": "MEDIA_RESOLUTION_LOW",
                ],
                "systemInstruction": ["parts": [["text": .string(system)]]],
                "tools": [["functionDeclarations": .array(decls)]],
                "outputAudioTranscription": [:],
                "inputAudioTranscription": [:],
                "realtimeInputConfig": [
                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
                    "automaticActivityDetection": ["silenceDurationMs": 550],
                ],
                "contextWindowCompression": ["slidingWindow": [:]],
                "sessionResumption": [:],
            ],
        ]
        try await sendJSON(setup)

        // Wait for setupComplete before returning.
        let first: URLSessionWebSocketTask.Message
        do {
            first = try await task.receive()
        } catch {
            let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let reason, !reason.isEmpty {
                throw AgentError("Gemini Live closed (\(task.closeCode.rawValue)): \(reason)")
            }
            throw AgentError("Gemini Live connection failed: \(error.localizedDescription)")
        }
        if let obj = decodeMessage(first), let err = obj["error"] {
            throw AgentError("Gemini Live setup failed: \(err["message"]?.string ?? "error")")
        }

        receiveTask = Task { [weak self] in
            await self?.readLoop()
        }
    }

    /// Exact 3:2 linear downsample from 24 kHz mono PCM16LE to 16 kHz mono PCM16LE
    /// (Gemini Live's native input audio sample rate).
    static func downsample24kTo16k(_ pcm24k: Data) -> Data {
        let inCount = pcm24k.count / 2
        guard inCount >= 3 else { return pcm24k }
        let groups = inCount / 3
        var out = Data(capacity: groups * 4)
        pcm24k.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for g in 0..<groups {
                let i = g * 3
                var y0 = src[i] // already little-endian on Apple Silicon / x86_64
                let s1 = Int32(Int16(littleEndian: src[i + 1]))
                let s2 = Int32(Int16(littleEndian: src[i + 2]))
                var y1 = Int16((s1 + s2) / 2).littleEndian
                withUnsafeBytes(of: &y0) { out.append(contentsOf: $0) }
                withUnsafeBytes(of: &y1) { out.append(contentsOf: $0) }
            }
        }
        return out
    }

    func sendAudio(_ pcm24k: Data) async throws {
        let pcm16k = Self.downsample24kTo16k(pcm24k)
        let payload: JSONValue = [
            "realtimeInput": [
                "audio": [
                    "data": .string(pcm16k.base64EncodedString()),
                    "mimeType": "audio/pcm;rate=16000",
                ],
            ],
        ]
        try await sendJSON(payload)
    }

    func sendFrame(_ frame: AgentFrame) async throws {
        let payload: JSONValue = [
            "realtimeInput": [
                "video": [
                    "data": .string(frame.jpeg.base64EncodedString()),
                    "mimeType": "image/jpeg",
                ],
            ],
        ]
        try await sendJSON(payload)
    }

    func sendText(_ text: String) async throws {
        let payload: JSONValue = [
            "clientContent": [
                "turns": [["role": "user", "parts": [["text": .string(text)]]]],
                "turnComplete": true,
            ],
        ]
        try await sendJSON(payload)
    }

    func sendToolResult(callID: String, name: String, result: JSONValue) async throws {
        let payload: JSONValue = [
            "toolResponse": [
                "functionResponses": [
                    ["id": .string(callID), "name": .string(name), "response": result],
                ],
            ],
        ]
        try await sendJSON(payload)
    }

    func events() -> AsyncStream<LiveBackendEvent> { stream }

    func close() async {
        receiveTask?.cancel()
        receiveTask = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        continuation.finish()
    }

    private func sendJSON(_ value: JSONValue) async throws {
        guard let ws else { throw AgentError("Gemini Live not connected") }
        let data = try JSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await ws.send(.string(text))
    }

    private func decodeMessage(_ msg: URLSessionWebSocketTask.Message) -> JSONValue? {
        switch msg {
        case .string(let s): return try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8))
        case .data(let d): return try? JSONDecoder().decode(JSONValue.self, from: d)
        @unknown default: return nil
        }
    }

    private func readLoop() async {
        while let ws, !Task.isCancelled {
            do {
                let msg = try await ws.receive()
                guard let obj = decodeMessage(msg) else { continue }
                handle(obj)
            } catch {
                if !Task.isCancelled {
                    let reason = ws.closeReason.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let msg = (reason != nil && !reason!.isEmpty)
                        ? "Live closed (\(ws.closeCode.rawValue)): \(reason!)"
                        : error.localizedDescription
                    continuation.yield(.error(msg))
                    continuation.yield(.closed)
                }
                continuation.finish()
                return
            }
        }
    }

    private func handle(_ msg: JSONValue) {
        if let err = msg["error"] {
            continuation.yield(.error(err["message"]?.string ?? err["status"]?.string ?? "error"))
            return
        }
        if let calls = msg["toolCall"]?["functionCalls"]?.array {
            for fc in calls {
                continuation.yield(.toolCall(
                    callID: fc["id"]?.string ?? "",
                    name: fc["name"]?.string ?? "",
                    args: fc["args"] ?? [:]
                ))
            }
        }
        if let va = msg["voiceActivity"]?["type"]?.string {
            continuation.yield(.activity(active: va == "ACTIVITY_START"))
        }
        if let sc = msg["serverContent"] {
            if let tx = sc["inputTranscription"], let text = tx["text"]?.string, !text.isEmpty {
                continuation.yield(.transcriptIn(text: text, final: tx["finished"]?.bool == true))
            }
            if sc["interrupted"]?.bool == true {
                continuation.yield(.interrupted)
            }
            if let parts = sc["modelTurn"]?["parts"]?.array {
                for part in parts {
                    if part["thought"]?.bool == true { continue }
                    if let inline = part["inlineData"],
                       let b64 = inline["data"]?.string,
                       let audio = Data(base64Encoded: b64) {
                        let rate = Self.parseSampleRate(inline["mimeType"]?.string) ?? 24_000
                        continuation.yield(.audioOut(audio, sampleRate: rate))
                    }
                    if let text = part["text"]?.string, !text.isEmpty {
                        continuation.yield(.transcriptOut(text: text))
                    }
                }
            }
            if let outText = sc["outputTranscription"]?["text"]?.string, !outText.isEmpty {
                continuation.yield(.transcriptOut(text: outText))
            }
            if sc["turnComplete"]?.bool == true {
                continuation.yield(.turnComplete)
            }
        }
    }
    private static func parseSampleRate(_ mimeType: String?) -> Int? {
        guard let mimeType else { return nil }
        for part in mimeType.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed.hasPrefix("rate="), let n = Int(trimmed.dropFirst(5)), n > 0 {
                return n
            }
        }
        return nil
    }
}

// MARK: - OpenAI Realtime WebSocket

final class OpenAIRealtimeTransport: LiveTransport, @unchecked Sendable {
    let model: String
    let name: String
    let maxFPS: Double = 0.5
    private let apiKey: String
    private let baseURL: String
    private let session: URLSession
    private var ws: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var imageIDs: [String] = []
    private var seq = 0
    private let stream: AsyncStream<LiveBackendEvent>
    private let continuation: AsyncStream<LiveBackendEvent>.Continuation

    init(model: String, apiKey: String, baseURL: String = "https://api.openai.com/v1") throws {
        guard !apiKey.isEmpty else { throw AgentError("Missing OPENAI_API_KEY for OpenAI Realtime.") }
        self.model = model
        self.name = "openai-realtime:\(model)"
        self.apiKey = apiKey
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpShouldSetCookies = false
        self.session = URLSession(configuration: cfg)
        var cont: AsyncStream<LiveBackendEvent>.Continuation!
        self.stream = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func connect(system: String, tools: [LiveToolSpec]) async throws {
        let wsBase = baseURL.replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
        var comps = URLComponents(string: wsBase + "/realtime")
        comps?.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = comps?.url else { throw AgentError("Invalid OpenAI Realtime URL") }

        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: req)
        task.maximumMessageSize = 16 << 20
        ws = task
        task.resume()

        let toolDefs: [JSONValue] = tools.map {
            ["type": "function", "name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]
        }
        let update: JSONValue = [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": .string(system),
                "output_modalities": ["text"],
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "turn_detection": [
                            "type": "server_vad",
                            "silence_duration_ms": 500,
                            "create_response": true,
                            "interrupt_response": true,
                        ],
                        "transcription": ["model": "gpt-4o-mini-transcribe"],
                    ],
                ],
                "tools": .array(toolDefs),
                "tool_choice": "auto",
            ],
        ]
        try await sendJSON(update)

        receiveTask = Task { [weak self] in
            await self?.readLoop()
        }
    }

    func sendAudio(_ pcm24k: Data) async throws {
        try await sendJSON(["type": "input_audio_buffer.append", "audio": .string(pcm24k.base64EncodedString())])
    }

    func sendFrame(_ frame: AgentFrame) async throws {
        seq += 1
        let itemID = String(format: "img_%06d", seq)
        let url = "data:image/jpeg;base64,\(frame.jpeg.base64EncodedString())"
        try await sendJSON([
            "type": "conversation.item.create",
            "item": [
                "id": .string(itemID),
                "type": "message",
                "role": "user",
                "content": [["type": "input_image", "image_url": .string(url)]],
            ],
        ])
        imageIDs.append(itemID)
        while imageIDs.count > 2 {
            let old = imageIDs.removeFirst()
            try? await sendJSON(["type": "conversation.item.delete", "item_id": .string(old)])
        }
    }

    func sendText(_ text: String) async throws {
        try await sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": .string(text)]],
            ],
        ])
        try await sendJSON(["type": "response.create"])
    }

    func sendToolResult(callID: String, name: String, result: JSONValue) async throws {
        let out = String(decoding: (try? JSONEncoder().encode(result)) ?? Data("{}".utf8), as: UTF8.self)
        try await sendJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": .string(callID),
                "output": .string(out),
            ],
        ])
        try await sendJSON(["type": "response.create"])
    }

    func events() -> AsyncStream<LiveBackendEvent> { stream }

    func close() async {
        receiveTask?.cancel()
        receiveTask = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        continuation.finish()
    }

    private func sendJSON(_ value: JSONValue) async throws {
        guard let ws else { throw AgentError("OpenAI Realtime not connected") }
        let data = try JSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await ws.send(.string(text))
    }

    private func readLoop() async {
        while let ws, !Task.isCancelled {
            do {
                let msg = try await ws.receive()
                let data: Data
                switch msg {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                guard let obj = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
                handle(obj)
            } catch {
                if !Task.isCancelled {
                    let reason = ws.closeReason.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let msg = (reason != nil && !reason!.isEmpty)
                        ? "Live closed (\(ws.closeCode.rawValue)): \(reason!)"
                        : error.localizedDescription
                    continuation.yield(.error(msg))
                    continuation.yield(.closed)
                }
                continuation.finish()
                return
            }
        }
    }

    private func handle(_ ev: JSONValue) {
        let kind = ev["type"]?.string ?? ""
        switch kind {
        case "response.output_text.delta", "response.output_audio_transcript.delta":
            if let d = ev["delta"]?.string, !d.isEmpty { continuation.yield(.transcriptOut(text: d)) }
        case "response.output_audio.delta":
            if let b64 = ev["delta"]?.string, let audio = Data(base64Encoded: b64) {
                continuation.yield(.audioOut(audio, sampleRate: 24_000))
            }
        case "conversation.item.input_audio_transcription.delta":
            if let d = ev["delta"]?.string, !d.isEmpty { continuation.yield(.transcriptIn(text: d, final: false)) }
        case "conversation.item.input_audio_transcription.completed":
            if let t = ev["transcript"]?.string, !t.isEmpty { continuation.yield(.transcriptIn(text: t, final: true)) }
        case "input_audio_buffer.speech_started":
            continuation.yield(.activity(active: true))
        case "input_audio_buffer.speech_stopped":
            continuation.yield(.activity(active: false))
        case "response.function_call_arguments.done":
            let rawArgs = ev["arguments"]?.string ?? "{}"
            let parsed = (try? JSONDecoder().decode(JSONValue.self, from: Data(rawArgs.utf8))) ?? [:]
            continuation.yield(.toolCall(callID: ev["call_id"]?.string ?? "", name: ev["name"]?.string ?? "", args: parsed))
        case "response.done":
            if ev["response"]?["status"]?.string == "cancelled" { continuation.yield(.interrupted) }
            continuation.yield(.turnComplete)
        case "error":
            let msg = ev["error"]?["message"]?.string ?? ev["error"]?["code"]?.string ?? "error"
            continuation.yield(.error(msg))
        default:
            break
        }
    }
}

// MARK: - Live Session Controller

actor LiveController {
    private let transport: LiveTransport
    private let frames: FrameStore
    private let clock: SessionClock
    private let audioStream: AsyncStream<Data>
    private weak var runtime: AgentRuntime?
    private var loops: [Task<Void, Never>] = []
    private var toolTasks: [UUID: Task<Void, Never>] = [:]
    private var refs: [String: ResolvedTarget] = [:]
    private var lastVoiceT: Double = -1e9
    private var lastToolT: Double = -1e9
    private var lastActT: Double?
    private var userText = ""
    private var agentText = ""
    private var userTurnOpen = false
    private var loggedAudioRate = false
    private var closed = false
    private let idleGap: Double = 3.0
    private let busyHold: Double = 4.0

    var providerName: String { transport.name }
    var maxFPS: Double { transport.maxFPS }

    init(
        transport: LiveTransport,
        frames: FrameStore,
        clock: SessionClock,
        audioStream: AsyncStream<Data>,
        runtime: AgentRuntime
    ) {
        self.transport = transport
        self.frames = frames
        self.clock = clock
        self.audioStream = audioStream
        self.runtime = runtime
    }

    func start() async throws {
        try await transport.connect(system: LiveToolCatalog.prompt, tools: LiveToolCatalog.tools)
        loops = [
            Task { [weak self] in await self?.eventLoop() },
            Task { [weak self] in await self?.frameLoop() },
            Task { [weak self] in await self?.audioLoop() },
        ]
    }

    func close() async {
        guard !closed else { return }
        closed = true
        cancelTools()
        for t in loops { t.cancel() }
        loops.removeAll()
        await transport.close()
    }

    func cancelTools() {
        for (_, t) in toolTasks { t.cancel() }
        toolTasks.removeAll()
    }

    private func audioLoop() async {
        for await pcm24k in audioStream {
            if Task.isCancelled || closed { break }
            if Self.isVoiced(pcm24k) {
                lastVoiceT = clock.now()
            }
            try? await transport.sendAudio(pcm24k)
        }
    }

    private static func isVoiced(_ pcm: Data, threshold: Double = 0.01) -> Bool {
        let count = min(pcm.count / 2, 2400)
        guard count > 0 else { return false }
        var sumSq: Double = 0
        var n = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var i = 0
            while i < count {
                let v = Double(Int16(littleEndian: samples[i])) / 32768.0
                sumSq += v * v
                n += 1
                i += 4
            }
        }
        guard n > 0 else { return false }
        return sqrt(sumSq / Double(n)) > threshold
    }

    private func frameGap() -> Double {
        let now = clock.now()
        let busy = (now - lastVoiceT < 1.0) || (now - lastToolT < busyHold) || !toolTasks.isEmpty
        let fast = 1.0 / max(0.05, transport.maxFPS)
        return busy ? fast : max(fast, idleGap)
    }

    private func frameLoop() async {
        var lastSeq: UInt32 = 0
        var lastSent = -1e9
        while !Task.isCancelled && !closed {
            guard await frames.waitForSeq(greaterThan: lastSeq, timeout: 5.0) != nil else { continue }
            var wait = frameGap() - (clock.now() - lastSent)
            while wait > 0 && !Task.isCancelled && !closed {
                try? await Task.sleep(nanoseconds: UInt64(min(wait, 0.1) * 1_000_000_000))
                wait = frameGap() - (clock.now() - lastSent)
            }
            guard !Task.isCancelled && !closed, let latest = await frames.newest() else { continue }
            lastSeq = latest.seq
            guard latest.changed || lastSent < 0 else { continue }
            if (try? await transport.sendFrame(latest)) != nil {
                lastSent = clock.now()
            }
        }
    }

    private func eventLoop() async {
        for await ev in transport.events() {
            if Task.isCancelled || closed { break }
            await handleEvent(ev)
        }
    }

    private func hasActiveUserTurn() -> Bool {
        if userTurnOpen { return true }
        if !toolTasks.isEmpty || (clock.now() - lastToolT < 10.0) {
            userTurnOpen = true
            return true
        }
        if clock.now() - lastVoiceT < 8.0 {
            userTurnOpen = true
            return true
        }
        return false
    }

    private func handleEvent(_ ev: LiveBackendEvent) async {
        guard let runtime else { return }
        switch ev {
        case .toolCall(let callID, let name, let args):
            // Never let a screen frame or unsolicited model turn initiate desktop input.
            guard hasActiveUserTurn() else {
                await runtime.forwardLiveLog("live dropped unsolicited toolCall: \(name)")
                return
            }
            let tid = UUID()
            toolTasks[tid] = Task { [weak self] in
                await self?.runTool(id: tid, callID: callID, name: name, args: args)
            }
        case .transcriptIn(let text, let final):
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                userTurnOpen = true
            }
            userText = final ? text : (userText + text)
            if final {
                await runtime.forwardLiveLog("live user: \(userText)")
            }
            await runtime.forwardLiveTranscript(LiveTranscript(role: "user", text: String(userText.suffix(400)), final: final))
        case .transcriptOut(let text):
            guard hasActiveUserTurn() else { return }
            agentText += text
            await runtime.forwardLiveTranscript(LiveTranscript(role: "agent", text: String(agentText.suffix(400)), final: false))
        case .audioOut(let pcm, let sampleRate):
            guard hasActiveUserTurn() else { return }
            if !loggedAudioRate {
                loggedAudioRate = true
                await runtime.forwardLiveLog("live audioOut sampleRate=\(sampleRate)")
            }
            await runtime.forwardVoiceAudio(pcm, sampleRate: sampleRate)
        case .activity(let active):
            userTurnOpen = true
            if active {
                if !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await runtime.forwardLiveLog("live user: \(userText)")
                }
                userText = ""
            }
            await runtime.forwardLiveActivity(LiveActivity(who: "user", active: active))
        case .interrupted:
            await runtime.forwardLiveActivity(LiveActivity(who: "agent", active: false, interrupted: true))
        case .turnComplete:
            if !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await runtime.forwardLiveLog("live user: \(userText)")
                userText = ""
            }
            if !agentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await runtime.forwardLiveLog("live agent: \(agentText)")
                await runtime.forwardLiveTranscript(LiveTranscript(role: "agent", text: String(agentText.suffix(400)), final: true))
            }
            agentText = ""
            if toolTasks.isEmpty {
                userTurnOpen = false
                lastVoiceT = -1e9
            }
        case .error(let msg):
            await runtime.forwardLiveError(msg)
        case .closed:
            await runtime.liveClosed(provider: transport.name, error: "Live session closed")
        }
    }

    private func runTool(id: UUID, callID: String, name: String, args: JSONValue) async {
        defer { toolTasks.removeValue(forKey: id) }
        lastToolT = clock.now()
        let result: JSONValue
        switch name {
        case "find":
            result = await toolFind(target: args["target"]?.string ?? "")
        case "highlight":
            result = await toolHighlight(target: args["target"]?.string ?? "", label: args["label"]?.string)
        case "act":
            let lines: [String]
            if let arr = args["lines"]?.array {
                lines = arr.compactMap(\.string)
            } else if let s = args["lines"]?.string {
                lines = s.split(separator: "\n").map(String.init)
            } else {
                lines = []
            }
            result = await toolAct(lines: lines)
        case "check":
            result = await toolCheck(question: args["question"]?.string ?? "")
        case "say":
            let text = String((args["text"]?.string ?? "").prefix(300))
            await runtime?.forwardSay(text)
            result = ["ok": true]
        case "task":
            result = await toolTask(op: args["op"]?.string ?? "status", text: args["text"]?.string ?? "")
        default:
            result = ["ok": false, "error": .string("unknown tool \(name)")]
        }
        lastToolT = clock.now()
        try? await transport.sendToolResult(callID: callID, name: name, result: result)
    }

    private func registerRef(_ found: ResolvedTarget) -> String {
        let key = "t\(refs.count + 1)"
        refs[key] = found
        return key
    }

    private func findTarget(_ target: String, waitSeconds: Double = 1.0) async -> ResolvedTarget? {
        guard let runtime else { return nil }
        let deadline = clock.now() + waitSeconds
        while !Task.isCancelled {
            let elements = await runtime.queryAXElements()
            if let found = AXResolver.match(target, in: elements) {
                return found
            }
            if clock.now() >= deadline { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if let frame = await frames.newest(), let pt = await runtime.locateWithVision(target: target, frame: frame) {
            return ResolvedTarget(x: pt.x, y: pt.y, label: target, via: "vision", score: 0.7)
        }
        return nil
    }

    private func toolHighlight(target: String, label: String?) async -> JSONValue {
        guard !target.isEmpty else { return ["ok": false, "error": "empty target"] }
        guard let found = await findTarget(target) else {
            return ["ok": false, "found": false]
        }
        let w = 96.0
        let h = 40.0
        await runtime?.forwardInk(InkDraw(
            shape: "highlight",
            x: max(0, Double(found.x) - w / 2),
            y: max(0, Double(found.y) - h / 2),
            w: w,
            h: h,
            text: label ?? target,
            ttlMs: 4500
        ))
        return ["ok": true, "found": true]
    }

    private func toolFind(target: String) async -> JSONValue {
        guard let found = await findTarget(target, waitSeconds: 0.6) else {
            return ["ok": true, "found": false, "target": .string(target)]
        }
        let ref = registerRef(found)
        await runtime?.forwardInk(InkDraw(shape: "circle", x: Double(found.x - 14), y: Double(found.y - 14), w: 28, h: 28, ttlMs: 900))
        return ["ok": true, "found": true, "ref": .string(ref), "label": .string(found.label), "via": .string(found.via)]
    }

    private func resolveLine(_ rawLine: String) async -> (line: String?, error: String?) {
        let pattern = #"@(?:"([^"]+)"|'([^']+)'|(t\d+)\b)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = rawLine as NSString
            if let m = regex.firstMatch(in: rawLine, range: NSRange(location: 0, length: ns.length)) {
                let target: ResolvedTarget?
                if m.range(at: 1).location != NSNotFound {
                    let desc = ns.substring(with: m.range(at: 1))
                    target = await findTarget(desc)
                    if target == nil { return (nil, "could not find '\(desc)' on screen") }
                } else if m.range(at: 2).location != NSNotFound {
                    let desc = ns.substring(with: m.range(at: 2))
                    target = await findTarget(desc)
                    if target == nil { return (nil, "could not find '\(desc)' on screen") }
                } else {
                    let refKey = ns.substring(with: m.range(at: 3))
                    target = refs[refKey]
                    if target == nil { return (nil, "unknown ref \(refKey)") }
                }
                if let f = target {
                    _ = registerRef(f)
                    let replaced = ns.replacingCharacters(in: m.range, with: "\(f.x) \(f.y)")
                    return (replaced, nil)
                }
            }
        }
        let frame = await frames.newest()
        guard let parsed = CommandParser.parse(rawLine, width: frame?.width, height: frame?.height) else {
            return (nil, "not a command: '\(rawLine)'")
        }
        if case .rejected(let reason) = parsed.result {
            return (nil, "bad line '\(rawLine)': \(reason)")
        }
        if let cmd = parsed.command, let pt = cmd.point {
            let near = refs.values.contains { abs($0.x - pt.x) <= 16 && abs($0.y - pt.y) <= 16 }
            if !near {
                return (nil, "'\(rawLine)': use @\"description\" or a find ref, not raw coordinates")
            }
        }
        return (rawLine, nil)
    }

    private func toolAct(lines: [String]) async -> JSONValue {
        guard let runtime, !lines.isEmpty else { return ["ok": false, "error": "no lines"] }
        var done: [JSONValue] = []
        for raw in lines.prefix(12) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let (resolved, err) = await resolveLine(trimmed)
            if let err {
                return ["ok": false, "done": .array(done), "error": .string(err)]
            }
            guard let line = resolved else { continue }
            let status = await runtime.executeDirectLine(line)
            done.append(.string(status))
            lastActT = clock.now()
            if status.contains("denied") || status.contains("error") || status.contains("busy") || status.contains("stopped") {
                return ["ok": false, "done": .array(done), "error": .string(status)]
            }
        }
        return ["ok": true, "done": .array(done)]
    }

    private func toolCheck(question: String) async -> JSONValue {
        guard let runtime else { return ["ok": false, "error": "closed"] }
        if let t = lastActT {
            _ = await frames.waitForFrame(after: t + 0.15, timeout: 1.2)
        }
        guard let frame = await frames.newest() else {
            return ["ok": false, "error": "no screen frame"]
        }
        do {
            let p = try await runtime.verifyQuestion(question.isEmpty ? "Is the task done?" : question, frame: frame)
            return ["ok": true, "answer": .string(p >= 0.5 ? "yes" : "no"), "probability": .number((p * 100).rounded() / 100)]
        } catch {
            return ["ok": false, "error": .string(error.localizedDescription)]
        }
    }

    private func toolTask(op: String, text: String) async -> JSONValue {
        guard let runtime else { return ["ok": false, "error": "closed"] }
        switch op {
        case "delegate":
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return ["ok": false, "error": "delegate needs text"] }
            let started = await runtime.delegateTask(t)
            return started
        case "stop":
            await runtime.stopActiveTask(notify: true)
            return ["ok": true]
        default:
            return await runtime.taskListSummary()
        }
    }
}
