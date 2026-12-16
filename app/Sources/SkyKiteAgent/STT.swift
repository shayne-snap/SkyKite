import Foundation

/// Speech-to-text supporting OpenAI (`/audio/transcriptions`), Gemini native
/// audio (`generateContent` with `inlineData`), and automatic provider matching.
public enum SpeechToText {
    /// Wrap raw mono 16-bit little-endian PCM bytes in a standard RIFF WAV header.
    public static func encodeWAV(pcm: Data, sampleRate: Int = 24_000, channels: UInt16 = 1) -> Data {
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let chunkSize = UInt32(36) &+ dataSize

        var out = Data(capacity: 44 + pcm.count)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        out.append(contentsOf: "WAVE".utf8)
        out.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(UInt32(sampleRate))
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        out.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        out.append(pcm)
        return out
    }

    /// Resolve `"auto"` STT to the best configured backend based on primary provider and saved keys.
    public static func resolveSpec(_ settings: AgentSettings) throws -> (vendor: String, model: String) {
        let trimmed = settings.stt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.lowercased() != "auto" {
            let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
            let v = (parts.first ?? "openai").lowercased()
            let m = parts.count == 2 ? parts[1] : (v == "gemini" ? "gemini-3.1-flash-lite" : "gpt-4o-mini-transcribe")
            return (v == "google" ? "gemini" : v, m)
        }

        let primary = Model(settings)
        let hasGemini = (try? settings.key("gemini")).map { !$0.isEmpty } ?? false
        let hasOpenAI = (try? settings.key("openai")).map { !$0.isEmpty } ?? false

        if primary.vendor == "gemini" && hasGemini {
            return ("gemini", primary.name.isEmpty ? "gemini-3.1-flash-lite" : primary.name)
        }
        if primary.vendor == "openai" && hasOpenAI {
            return ("openai", "gpt-4o-mini-transcribe")
        }
        if hasGemini {
            return ("gemini", "gemini-3.1-flash-lite")
        }
        if hasOpenAI {
            return ("openai", "gpt-4o-mini-transcribe")
        }
        throw AgentError("Voice input needs a Gemini or OpenAI key in Settings.")
    }

    /// Block-wise 20 ms speech energy check:
    /// rejects pure silence and single key-click pops, while reliably catching
    /// short spoken phrases even inside a longer push-to-talk hold.
    public static func hasSpeech(
        _ pcm: Data,
        sampleRate: Int = 24_000,
        threshold: Double = 0.006,
        minActiveBlocks: Int = 3
    ) -> Bool {
        speechBlockBounds(pcm, sampleRate: sampleRate, threshold: threshold, minActiveBlocks: minActiveBlocks) != nil
    }

    /// Trim excess leading/trailing silence around active speech, preserving
    /// ~280 ms padding on each side so word onsets and endings are never clipped.
    public static func trimSilence(
        _ pcm: Data,
        sampleRate: Int = 24_000,
        threshold: Double = 0.006,
        padBlocks: Int = 14
    ) -> Data {
        let blockSamples = max(1, sampleRate / 50)
        let blockBytes = blockSamples * 2
        guard let bounds = speechBlockBounds(pcm, sampleRate: sampleRate, threshold: threshold, minActiveBlocks: 1) else {
            return pcm
        }
        let totalBlocks = pcm.count / blockBytes
        guard totalBlocks > 0 else { return pcm }
        let startBlock = max(0, bounds.first - padBlocks)
        let endBlock = min(totalBlocks - 1, bounds.last + padBlocks)
        let startByte = startBlock * blockBytes
        let endByte = min(pcm.count, (endBlock + 1) * blockBytes)
        return pcm.subdata(in: startByte..<endByte)
    }

    private static func speechBlockBounds(
        _ pcm: Data,
        sampleRate: Int,
        threshold: Double,
        minActiveBlocks: Int
    ) -> (first: Int, last: Int)? {
        let totalSamples = pcm.count / 2
        let blockSamples = max(1, sampleRate / 50) // 20 ms
        let blockCount = totalSamples / blockSamples
        guard blockCount >= max(1, minActiveBlocks) else { return nil }
        let thresholdSq = threshold * threshold
        var firstActive: Int?
        var lastActive: Int?
        var activeCount = 0
        pcm.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: Int16.self)
            for b in 0..<blockCount {
                let base = b * blockSamples
                var sumSq = 0.0
                var sampled = 0
                var i = 0
                while i < blockSamples {
                    let v = Double(Int16(littleEndian: buf[base + i])) / 32768.0
                    sumSq += v * v
                    sampled += 1
                    i += 2
                }
                if sampled > 0 && (sumSq / Double(sampled)) >= thresholdSq {
                    if firstActive == nil { firstActive = b }
                    lastActive = b
                    activeCount += 1
                }
            }
        }
        guard activeCount >= minActiveBlocks, let first = firstActive, let last = lastActive else { return nil }
        return (first, last)
    }

    /// Filter out empty/timestamp-only hallucinations like "00:00:00" or "[silence]".
    public static func sanitizeTranscript(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let upper = s.uppercased()
        if upper == "NONE" || upper == "[SILENCE]" || upper == "(SILENCE)" || upper == "SILENCE" {
            return ""
        }
        // Strip leading/trailing timestamps like "00:00:00" or "[00:00]".
        s = s.replacingOccurrences(of: #"^\s*\[?\d{1,2}:\d{2}(?::\d{2})?\]?\s*"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Must contain at least one letter or CJK character (reject pure numbers/punctuation).
        guard s.range(of: #"\p{L}"#, options: .regularExpression) != nil else { return "" }
        return s
    }

    public static func transcribe(pcm: Data, sampleRate: Int = 24_000, settings: AgentSettings) async throws -> String {
        let (vendor, model) = try resolveSpec(settings)
        if vendor == "fake" {
            return model
        }
        guard hasSpeech(pcm, sampleRate: sampleRate) else { return "" }
        let trimmed = trimSilence(pcm, sampleRate: sampleRate)
        let wav = encodeWAV(pcm: trimmed, sampleRate: sampleRate)
        let raw: String
        if vendor == "gemini" {
            raw = try await transcribeGemini(wav: wav, model: model, settings: settings)
        } else {
            raw = try await transcribeOpenAI(wav: wav, vendor: vendor, model: model, settings: settings)
        }
        return sanitizeTranscript(raw)
    }

    private static func transcribeGemini(wav: Data, model: String, settings: AgentSettings) async throws -> String {
        let base = try settings.endpoint("gemini")
        let key = try settings.key("gemini")
        guard let url = URL(string: "\(base)/models/\(model):generateContent") else {
            throw AgentError("Invalid Gemini STT endpoint")
        }
        let body: J = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        [
                            "inlineData": [
                                "mimeType": "audio/wav",
                                "data": .string(wav.base64EncodedString()),
                            ],
                        ],
                        [
                            "text": "Transcribe the user's spoken words accurately in their original language (Chinese, English, etc.). Output ONLY the spoken words. Never output timestamps like 00:00:00, never describe sounds, and never guess. If there is no clear human speech, reply with exactly: NONE",
                        ],
                    ],
                ],
            ],
            "generationConfig": ["maxOutputTokens": 256, "temperature": 0],
        ]
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await Model.session.data(for: req)
        try Model.check(response)
        let json = try JSONDecoder().decode(J.self, from: data)
        let parts = json["candidates"]?.array?.first?["content"]?["parts"]?.array ?? []
        let text = parts.compactMap { $0["thought"]?.bool == true ? nil : $0["text"]?.string }.joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func transcribeOpenAI(wav: Data, vendor: String, model: String, settings: AgentSettings) async throws -> String {
        let base = try settings.endpoint(vendor)
        let key = try settings.key(vendor)
        guard let url = URL(string: base + "/audio/transcriptions") else {
            throw AgentError("Invalid STT endpoint")
        }

        let boundary = "SkyKite-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: "\(value)\r\n".utf8)
        }
        appendField("model", model)
        appendField("response_format", "json")
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wav)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = body

        let (data, response) = try await Model.session.data(for: req)
        try Model.check(response)
        let json = try JSONDecoder().decode(J.self, from: data)
        return (json["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
