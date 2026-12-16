import Foundation
import Testing
@testable import SkyKiteCore

@Suite struct ProviderCatalogTests {
    @Test func providerSpecUsesModelOrDefault() {
        #expect(ProviderCatalog.spec(provider: "OpenRouter", model: "google/gemini-3.1-flash-lite") == "openrouter:google/gemini-3.1-flash-lite")
        #expect(ProviderCatalog.spec(provider: "Anthropic", model: "  ") == "anthropic:claude-haiku-5-5")
        #expect(ProviderCatalog.spec(provider: "Local", model: "llava") == "ollama:llava")
        #expect(ProviderCatalog.spec(provider: "Demo", model: "") == "fake:demo")
        #expect(ProviderCatalog.spec(provider: "openai", model: "gpt-6-luna") == "openai:gpt-6-luna")
        #expect(ProviderCatalog.keyAccounts == ["GEMINI_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "OPENROUTER_API_KEY"])
        #expect(ProviderCatalog.provider(named: "Gemini").keyURL == "https://aistudio.google.com/apikey")
        #expect(ProviderCatalog.provider(named: "OpenAI").keyURL == "https://platform.openai.com/api-keys")
        #expect(ProviderCatalog.provider(named: "Demo").keyAccount == nil)
        #expect(ProviderCatalog.provider(named: "Demo").keyURL == nil)
    }

    @Test func demoModelAlwaysGetsADryRun() {
        for requested in InputMode.allCases {
            for consent in [false, true] {
                #expect(ProviderCatalog.effectiveMode(requested: requested, provider: "Demo", driveConsent: consent) == .dryRun)
            }
        }
        #expect(ProviderCatalog.provider(named: "Demo").scripted)
        #expect(ProviderCatalog.providers.filter(\.scripted).map(\.name) == ["Demo"])
        #expect(ProviderCatalog.effectiveMode(requested: .drive, provider: "OpenAI", driveConsent: true) == .drive)
        #expect(ProviderCatalog.effectiveMode(requested: .drive, provider: "OpenAI", driveConsent: false) == .background)
        #expect(ProviderCatalog.effectiveMode(requested: .background, provider: "Local", driveConsent: false) == .background)
        #expect(ProviderCatalog.effectiveMode(requested: .dryRun, provider: "Gemini", driveConsent: true) == .dryRun)
    }

    @Test func appNeverStartsUnsupportedLiveProviders() {
        #expect(LiveProviders.forApp("qwen:qwen3.8-omni-flash-realtime") == LiveProviders.appDefault)
        #expect(LiveProviders.forApp("dashscope:x") == LiveProviders.appDefault)
        #expect(LiveProviders.forApp("fake:fixture") == LiveProviders.appDefault)
        #expect(LiveProviders.forApp(nil) == LiveProviders.appDefault)
        #expect(LiveProviders.forApp("openai-realtime:gpt-realtime-2.1") == "openai-realtime:gpt-realtime-2.1")
        #expect(LiveProviders.forApp("gemini-live:gemini-4-live") == "gemini-live:gemini-4-live")
    }

    @Test func labelKnownValuesAndJSONValueIntegrity() throws {
        #expect(LabelUpdated(label: "Waiting for you").known == .waiting)
        #expect(LabelUpdated(label: "Something new").known == .working)
        let v: JSONValue = ["a": 3, "b": 1.5, "c": [true, nil, "x"]]
        let s = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
        #expect(s.contains("\"a\":3"))
        #expect(s.contains("1.5"))
        #expect(v["c"]?.array?.count == 3)
    }
}
