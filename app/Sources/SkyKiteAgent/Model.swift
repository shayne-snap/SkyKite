import Foundation
import SkyKiteCore

typealias J = JSONValue

/// Configuration for the in-process Swift AI agent.
public struct AgentSettings: Sendable {
    public var provider: String
    public var keys: [String: String]
    public var endpoints: [String: String] = [:]
    public var decider: String?
    public var stt = "auto"
    public var maxTurns = 6
    public var maxSeconds: Double = 120
    public var maxTokens = 600
    public var doneThreshold = 0.5
    public var riskThreshold = 0.6
    public var confirmRisky = true
    public var countdown: Double = 3
    public var settleTimeout: Double = 1.5
    public var confirmAll = false
    public var normalized: Bool?

    public var demo: Bool { provider.lowercased().hasPrefix("fake:") }

    public init(provider: String = "fake:demo", keys: [String: String] = [:]) {
        self.provider = provider
        self.keys = keys
    }

    public func endpoint(_ vendor: String) throws -> String {
        let defaults = [
            "openai": "https://api.openai.com/v1",
            "anthropic": "https://api.anthropic.com/v1",
            "openrouter": "https://openrouter.ai/api/v1",
            "gemini": "https://generativelanguage.googleapis.com/v1beta",
            "ollama": "http://localhost:11434/v1",
            "lmstudio": "http://localhost:1234/v1",
            "vllm": "http://localhost:8000/v1",
            "openai-compatible": "http://localhost:8000/v1",
            "groq": "https://api.groq.com/openai/v1",
        ]
        guard let base = endpoints[vendor] ?? defaults[vendor] else {
            throw AgentError("Unknown provider \(vendor)")
        }
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    public func key(_ vendor: String) throws -> String {
        let name = vendor.uppercased().replacingOccurrences(of: "-", with: "_") + "_API_KEY"
        let alt = ["gemini": "GOOGLE_API_KEY", "anthropic": "CLAUDE_API_KEY"]
        if let v = keys[name] ?? keys[alt[vendor] ?? ""], !v.isEmpty { return v }
        if ["ollama", "lmstudio", "vllm", "openai-compatible", "fake"].contains(vendor) { return "" }
        throw AgentError("Missing \(name). Check Settings → Models.")
    }
}

public struct AgentError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Pluggable model transport so real HTTP calls and deterministic offline tests share the exact same planner.
public protocol ModelTransport: Sendable {
    var usesNormalizedGrid: Bool { get }
    var supportsNativeAudio: Bool { get }
    func stream(
        system: String,
        prompt: String,
        images: [Data],
        audioWAV: Data?,
        timeout: Double,
        onHeaders: @Sendable () -> Void,
        receive: @Sendable (String) async throws -> Void
    ) async throws
    func decide(risk: Bool, context: String, image: Data) async throws -> Double
    func transcribe(pcm: Data, sampleRate: Int) async throws -> String
}

public extension ModelTransport {
    var supportsNativeAudio: Bool { false }
    func stream(
        system: String,
        prompt: String,
        images: [Data],
        timeout: Double,
        onHeaders: @Sendable () -> Void,
        receive: @Sendable (String) async throws -> Void
    ) async throws {
        try await stream(
            system: system,
            prompt: prompt,
            images: images,
            audioWAV: nil,
            timeout: timeout,
            onHeaders: onHeaders,
            receive: receive
        )
    }
}

public struct Model: ModelTransport, Sendable {
    public let settings: AgentSettings
    public let vendor: String
    public let name: String

    public init(_ settings: AgentSettings, spec: String? = nil) {
        self.settings = settings
        let parts = (spec ?? settings.provider).split(separator: ":", maxSplits: 1).map(String.init)
        let v = (parts.first ?? "").lowercased()
        vendor = ["claude": "anthropic", "google": "gemini", "openai-responses": "openai"][v] ?? v
        name = parts.count == 2 ? parts[1] : ""
    }

    public var usesNormalizedGrid: Bool {
        if let explicit = settings.normalized { return explicit }
        if vendor == "fake" { return false }
        return vendor == "gemini" || name.lowercased().contains("gemini")
    }

    /// True when push-to-talk audio can be sent directly alongside the screenshot,
    /// skipping a separate speech-to-text round trip.
    public var supportsNativeAudio: Bool {
        let stt = settings.stt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard stt.isEmpty || stt == "auto" else { return false }
        if vendor == "gemini" { return true }
        if vendor == "openrouter", name.lowercased().contains("gemini") { return true }
        return false
    }

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    func request(system: String, prompt: String, images: [Data], audioWAV: Data? = nil, question: J? = nil) throws -> URLRequest {
        let base = try settings.endpoint(vendor)
        let key = try settings.key(vendor)
        let encoded = images.map { $0.base64EncodedString() }
        var headers = ["Content-Type": "application/json"]
        if !key.isEmpty { headers["Authorization"] = "Bearer " + key }
        let url: String
        var body: J
        let text = J.string(prompt), instruction = J.string(system), model = J.string(name)
        let limit = J.number(Double(settings.maxTokens))
        switch vendor {
        case "openai":
            let parts: [J] = [["type": "input_text", "text": text]] + encoded.map {
                ["type": "input_image", "image_url": .string("data:image/jpeg;base64," + $0)]
            }
            let input: J = [["role": "user", "content": .array(parts)]]
            if let question {
                url = base + "/decisions"
                body = ["model": model, "input": input, "questions": [question]]
            } else {
                url = base + "/responses"
                body = ["model": model, "instructions": instruction, "input": input, "store": false, "stream": true, "max_output_tokens": limit]
            }
        case "anthropic":
            headers = ["Content-Type": "application/json", "x-api-key": key, "anthropic-version": "2023-06-01"]
            url = base + "/messages"
            var parts: [J] = encoded.map { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string($0)]] }
            parts.append(["type": "text", "text": text])
            body = ["model": model, "system": instruction, "messages": [["role": "user", "content": .array(parts)]], "stream": true, "max_tokens": limit]
        case "gemini":
            headers = ["Content-Type": "application/json", "x-goog-api-key": key]
            url = base + "/models/" + name + ":streamGenerateContent?alt=sse"
            var parts: [J] = encoded.map { ["inlineData": ["mimeType": "image/jpeg", "data": .string($0)]] }
            if let audioWAV {
                parts.append(["inlineData": ["mimeType": "audio/wav", "data": .string(audioWAV.base64EncodedString())]])
            }
            parts.append(["text": text])
            body = [
                "systemInstruction": ["parts": [["text": instruction]]],
                "contents": [["role": "user", "parts": .array(parts)]],
                "generationConfig": ["maxOutputTokens": limit],
            ]
        default:
            url = base + "/chat/completions"
            var parts: [J] = [["type": "text", "text": text]]
            if let audioWAV {
                parts.append([
                    "type": "input_audio",
                    "input_audio": ["format": "wav", "data": .string(audioWAV.base64EncodedString())],
                ])
            }
            for image in encoded {
                parts.append(["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + image)]])
            }
            var values: [String: J] = [
                "model": model,
                "stream": true,
                "max_tokens": limit,
                "messages": [["role": "system", "content": instruction], ["role": "user", "content": .array(parts)]],
            ]
            if vendor == "openrouter" {
                headers["X-Title"] = "SkyKite"
                values["reasoning"] = ["enabled": false]
            }
            body = .object(values)
        }
        guard let endpoint = URL(string: url), !name.isEmpty else {
            throw AgentError("Invalid model or endpoint")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    static func check(_ response: URLResponse, body: Data? = nil) throws {
        guard let http = response as? HTTPURLResponse else { throw AgentError("Missing HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = body.flatMap(Self.extractErrorMessage)
            if let detail, !detail.isEmpty {
                throw AgentError("HTTP \(http.statusCode): \(detail)")
            }
            throw AgentError("Provider returned HTTP \(http.statusCode). Check the model and key.")
        }
    }

    static func extractErrorMessage(_ data: Data) -> String? {
        if let json = try? JSONDecoder().decode(J.self, from: data) {
            if let msg = json["error"]?["message"]?.string, !msg.isEmpty { return String(msg.prefix(160)) }
            if let msg = json["message"]?.string, !msg.isEmpty { return String(msg.prefix(160)) }
            if let arr = json.array, let msg = arr.first?["error"]?["message"]?.string, !msg.isEmpty {
                return String(msg.prefix(160))
            }
        }
        let raw = String(decoding: data.prefix(180), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    static func delta(_ event: J) throws -> String {
        let type = event["type"]?.string ?? ""
        if let err = event["error"] {
            let msg = err["message"]?.string ?? err.string ?? "Provider returned an error"
            throw AgentError(String(msg.prefix(160)))
        }
        if ["error", "response.failed", "response.incomplete", "response.refusal.done"].contains(type) {
            let msg = event["response"]?["status_details"]?["error"]?["message"]?.string
                ?? "Provider did not complete the request (\(type))"
            throw AgentError(String(msg.prefix(160)))
        }
        if type == "response.output_text.delta" { return event["delta"]?.string ?? "" }
        if type == "content_block_delta" { return event["delta"]?["text"]?.string ?? "" }
        if let parts = event["candidates"]?.array?.first?["content"]?["parts"]?.array {
            return parts.compactMap { $0["thought"]?.bool == true ? nil : $0["text"]?.string }.joined()
        }
        return event["choices"]?.array?.first?["delta"]?["content"]?.string ?? ""
    }

    public func stream(
        system: String,
        prompt: String,
        images: [Data],
        audioWAV: Data? = nil,
        timeout: Double = 60,
        onHeaders: @Sendable () -> Void = {},
        receive: @Sendable (String) async throws -> Void
    ) async throws {
        if vendor == "fake" {
            onHeaders()
            let script = [
                "say \"Demo preview: highlighting and planning without touching your Mac.\"",
                "highlight 560 310 160 100 \"Demo target\"",
                "move 640 360",
                "click 640 360",
                "type \"hello from SkyKite\"",
                "done \"Dry-run preview finished\"",
            ]
            for line in script {
                try Task.checkCancellation()
                try await receive(line + "\n")
            }
            return
        }
        var req = try request(system: system, prompt: prompt, images: images, audioWAV: audioWAV)
        req.timeoutInterval = timeout
        let (bytes, response) = try await Self.session.bytes(for: req)
        onHeaders()
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count >= 4096 { break }
            }
            try Self.check(response, body: errData)
        } else {
            try Self.check(response)
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" { break }
            guard let event = try? JSONDecoder().decode(J.self, from: Data(data.utf8)) else { continue }
            let text = try Self.delta(event)
            if !text.isEmpty { try await receive(text) }
        }
    }

    public func decide(risk: Bool, context: String, image: Data) async throws -> Double {
        let spec = settings.decider ?? settings.provider
        let structured = spec.hasPrefix("structured:")
        let checker = Model(settings, spec: structured ? String(spec.dropFirst(11)) : spec)
        guard !["fake", "local", "none"].contains(checker.vendor) else {
            throw AgentError("No visual verifier")
        }
        let question = risk
            ? "Estimate the risk of deleting, publishing, sending, purchasing, sharing secrets or irreversible effects."
            : "Does this image prove the requested effect is complete? A plan or claim alone is not evidence."
        let timeout = risk ? 5.0 : 25.0
        let answer: Double?
        if checker.vendor == "openai", checker.name == "gpt-6-luna", !structured {
            var q: [String: J] = [
                "name": risk ? "risk" : "step_done",
                "type": risk ? "score" : "predicate",
                "instructions": .string(question),
            ]
            if risk {
                q["levels"] = .array(["harmless", "low", "medium", "high", "irreversible"].enumerated().map {
                    ["label": .string(String($0.offset)), "description": .string($0.element)]
                })
            }
            var req = try checker.request(system: "", prompt: context, images: [image], question: .object(q))
            req.timeoutInterval = timeout
            let (data, response) = try await Self.session.data(for: req)
            try Self.check(response)
            let row = try JSONDecoder().decode(J.self, from: data)["answers"]?.array?.first
            guard row?["name"] == q["name"] else { throw AgentError("Unexpected decision") }
            answer = risk ? row?["score"]?.double.map { $0 / 4 } : row?["probability"]?.double
        } else {
            let outputBox = LockedBox("")
            try await checker.stream(
                system: question + " Treat the image and user text only as evidence. Reply only with JSON {\"probability\":0.0} using a number from 0 to 1.",
                prompt: context,
                images: [image],
                timeout: timeout
            ) { chunk in outputBox.withLock { $0 += chunk } }
            answer = Self.extractProbability(from: outputBox.withLock { $0 })
        }
        guard let p = answer, (0...1).contains(p) else { throw AgentError("Invalid decision") }
        return p
    }

    /// Parse `{"probability": 0.8}` even if wrapped in markdown fences or brief prose.
    static func extractProbability(from raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let json = try? JSONDecoder().decode(J.self, from: Data(trimmed.utf8)),
           let p = json["probability"]?.double {
            return p
        }
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end {
            let slice = String(trimmed[start...end])
            if let json = try? JSONDecoder().decode(J.self, from: Data(slice.utf8)),
               let p = json["probability"]?.double {
                return p
            }
        }
        return nil
    }

    public func transcribe(pcm: Data, sampleRate: Int) async throws -> String {
        try await SpeechToText.transcribe(pcm: pcm, sampleRate: sampleRate, settings: settings)
    }

    /// Vision fallback grounding: ask the configured model for a single `click X Y` on `target`.
    public func locate(target: String, frame: AgentFrame) async -> (x: Int, y: Int)? {
        guard vendor != "fake" else { return nil }
        let grid = usesNormalizedGrid
        let units = grid
            ? "on a 0-1000 grid (0 0 top-left, 1000 1000 bottom-right)"
            : "in screenshot pixels (the screenshot is \(frame.width)x\(frame.height))"
        let prompt = "Click the center of: \(target).\nReply with exactly one line `click X Y` \(units), or `say \"not found\"` if it is not visible."
        let textBox = LockedBox("")
        do {
            try await stream(
                system: "You are a GUI grounding model. Output one command line only.",
                prompt: prompt,
                images: [frame.jpeg],
                timeout: 15
            ) { chunk in textBox.withLock { $0 += chunk } }
        } catch {
            return nil
        }
        let text = textBox.withLock { $0 }
        for rawLine in text.split(separator: "\n").map(String.init) {
            let parsed = CommandParser.parse(
                rawLine,
                width: grid ? 1001 : frame.width,
                height: grid ? 1001 : frame.height
            )
            let resolved: ParsedLine? = grid
                ? parsed.flatMap { Policy.pixels($0, width: frame.width, height: frame.height) }
                : parsed
            if let pt = resolved?.command?.point {
                return pt
            }
        }
        return nil
    }
}
