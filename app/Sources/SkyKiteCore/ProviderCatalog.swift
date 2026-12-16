import Foundation

/// Catalog of model providers and mode rules for SkyKite's in-process agent.
public enum ProviderCatalog {
    /// A provider the app offers, with its vendor prefix and Keychain account name.
    public struct Provider: Equatable, Sendable {
        public let name: String  // shown in the UI and stored in UserDefaults
        public let vendor: String  // spec prefix (e.g. "openai", "anthropic", "ollama", "fake")
        public let keyAccount: String?  // Keychain account / env var name
        public let defaultModel: String
        public let keyHint: String  // where to get a key, plain words
        public let keyURL: String?  // direct console URL for "Get a key"
        /// Replays a fixed script without looking at the screen: dry run only.
        public var scripted: Bool { vendor == "fake" }

        public init(name: String, vendor: String, keyAccount: String?, defaultModel: String, keyHint: String, keyURL: String? = nil) {
            self.name = name
            self.vendor = vendor
            self.keyAccount = keyAccount
            self.defaultModel = defaultModel
            self.keyHint = keyHint
            self.keyURL = keyURL
        }
    }

    public static let providers: [Provider] = [
        Provider(name: "Gemini", vendor: "gemini", keyAccount: "GEMINI_API_KEY",
                 defaultModel: "gemini-3.1-flash-lite", keyHint: "aistudio.google.com/apikey",
                 keyURL: "https://aistudio.google.com/apikey"),
        Provider(name: "OpenAI", vendor: "openai", keyAccount: "OPENAI_API_KEY",
                 defaultModel: "gpt-6-luna", keyHint: "platform.openai.com/api-keys",
                 keyURL: "https://platform.openai.com/api-keys"),
        Provider(name: "Anthropic", vendor: "anthropic", keyAccount: "ANTHROPIC_API_KEY",
                 defaultModel: "claude-haiku-5-5", keyHint: "console.anthropic.com/settings/keys",
                 keyURL: "https://console.anthropic.com/settings/keys"),
        Provider(name: "OpenRouter", vendor: "openrouter", keyAccount: "OPENROUTER_API_KEY",
                 defaultModel: "google/gemini-3.1-flash-lite", keyHint: "One key for many models: openrouter.ai/settings/keys",
                 keyURL: "https://openrouter.ai/settings/keys"),
        Provider(name: "Local", vendor: "ollama", keyAccount: nil,
                 defaultModel: "qwen2.5vl:7b", keyHint: "Runs on this Mac with Ollama, no key needed",
                 keyURL: nil),
        Provider(name: "Demo", vendor: "fake", keyAccount: nil,
                 defaultModel: "demo", keyHint: "A scripted model for a first look: no key, no network",
                 keyURL: nil),
    ]

    /// Every Keychain account SkyKite may read.
    public static var keyAccounts: [String] { providers.compactMap(\.keyAccount) }

    public static func provider(named name: String) -> Provider {
        providers.first { $0.name.lowercased() == name.lowercased() } ?? providers[0]
    }

    /// "OpenRouter" + "google/gemini-3.1-flash-lite" -> "openrouter:google/gemini-3.1-flash-lite".
    public static func spec(provider name: String, model: String) -> String {
        let p = provider(named: name)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(p.vendor):\(m.isEmpty ? p.defaultModel : m)"
    }

    /// The mode a session really gets. The Demo model is always a dry run (its
    /// script would click and type blindly), and Drive needs explicit consent.
    public static func effectiveMode(requested: InputMode, provider name: String, driveConsent: Bool) -> InputMode {
        if provider(named: name).scripted { return .dryRun }
        if requested == .drive && !driveConsent { return .background }
        return requested
    }
}

/// Live voice-and-screen backends the app may start.
public enum LiveProviders {
    public static let appDefault = "gemini-live:gemini-4-live"
    public static let appVendors: Set<String> = ["gemini-live", "gemini", "openai-realtime", "realtime", "openai"]
    public static let appPresets: [(label: String, spec: String, keyAccount: String)] = [
        ("Gemini Live", "gemini-live:gemini-4-live", "GEMINI_API_KEY"),
        ("OpenAI Realtime", "openai-realtime:gpt-realtime-2.1", "OPENAI_API_KEY"),
    ]

    /// `spec` when the app may use it, else the default.
    public static func forApp(_ spec: String?) -> String {
        guard let s = spec, let vendor = s.split(separator: ":").first.map(String.init),
              appVendors.contains(vendor.lowercased()) else { return appDefault }
        return s
    }
}
