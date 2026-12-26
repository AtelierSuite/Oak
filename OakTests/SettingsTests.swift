import Foundation
import Testing
@testable import Oak

@MainActor
@Suite(.serialized)
struct SettingsTests {
    @Test func valuesPersistAcrossLaunches() {
        let suite = "oak-settings-\(UUID().uuidString)"
        let keychain = KeychainStore(service: "oak-tests-\(UUID().uuidString)")
        let a = SettingsStore(defaults: UserDefaults(suiteName: suite)!, keychain: keychain)
        a.primaryModel = .claude
        a.claudeModel = "claude-sonnet-5-5"
        a.claudeEndpoint = "https://gateway.example.com"
        a.maxSteps = 25
        a.requireConfirmation = false
        a.setClaudeAPIKey("sk-ant-persist-1234")

        let b = SettingsStore(defaults: UserDefaults(suiteName: suite)!, keychain: keychain)
        #expect(b.primaryModel == .claude)
        #expect(b.claudeModel == "claude-sonnet-5-5")
        #expect(b.claudeConfig?.effort == "medium")
        #expect(b.claudeConfig?.maxTokens == 32_000)
        #expect(b.maxSteps == 25)
        #expect(!b.requireConfirmation)
        #expect(b.claudeAPIKey == "sk-ant-persist-1234")
        #expect(b.maskedAPIKey == "sk-…1234")
        #expect(b.claudeConfig?.endpoint.absoluteString == "https://gateway.example.com")
        b.setClaudeAPIKey(nil)
        #expect(b.claudeAPIKey == nil)
    }

    @Test func apiKeyIsNotInUserDefaultsOrPlists() throws {
        let key = "sk-ant-NEVER-IN-PLIST-\(UUID().uuidString.prefix(8))"
        let suite = "oak-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let s = SettingsStore(defaults: defaults, keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.setClaudeAPIKey(key)
        s.claudeModel = "claude-opus-5-5" // force a write
        defaults.synchronize()
        UserDefaults.standard.synchronize()

        for (_, value) in defaults.dictionaryRepresentation() {
            #expect(!"\(value)".contains(key))
        }
        for (_, value) in UserDefaults.standard.dictionaryRepresentation() {
            #expect(!"\(value)".contains(key))
        }
        // Every plist in the app container.
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let enumerator = FileManager.default.enumerator(at: library, includingPropertiesForKeys: nil)
        var checked = 0
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "plist", let data = try? Data(contentsOf: url) else { continue }
            checked += 1
            #expect(data.range(of: Data(key.utf8)) == nil, "key found in \(url.lastPathComponent)")
        }
        #expect(checked > 0)
        s.setClaudeAPIKey(nil)
    }

    @Test func testConnectionAgainstAMockServer() async throws {
        var config = ClaudeConfig()
        config.apiKey = "sk-ant-x"
        let ok = FixtureTransport([try FixtureTransport.fixture("text-only")])
        #expect(await ClaudeProvider(config: config, transport: ok).testConnection() == nil)
        let probe = try JSONValue.parse(try #require(ok.requests.first?.httpBody))
        #expect(probe["output_config"]?["effort"] == "low")
        #expect((probe["max_tokens"]?.intValue ?? 0) <= 64)

        let bad = FixtureTransport([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        let message = await ClaudeProvider(config: config, transport: bad).testConnection()
        #expect(message?.contains("invalid x-api-key") == true)
    }

    @Test func endpointValidation() {
        #expect(SettingsStore.validateEndpoint("https://api.anthropic.com") == nil)
        #expect(SettingsStore.validateEndpoint("http://localhost:8080") == nil)
        #expect(SettingsStore.validateEndpoint("http://example.com") != nil)
        #expect(SettingsStore.validateEndpoint("not a url") != nil)
    }

    @Test func aGatewayKeyNeverFallsBackToTheDefaultEndpoint() async {
        let s = SettingsStore(defaults: UserDefaults(suiteName: "oak-settings-\(UUID().uuidString)")!,
                              keychain: KeychainStore(service: "oak-tests-\(UUID().uuidString)"))
        s.primaryModel = .claude
        s.setClaudeAPIKey("fake-gateway-key")
        defer { s.setClaudeAPIKey(nil) }
        for padded in ["https://gw.example.com ", " https://gw.example.com", "https://gw.example.com\n"] {
            s.claudeEndpoint = padded
            #expect(s.claudeConfig?.endpoint.absoluteString == "https://gw.example.com")
        }
        for invalid in ["", "gw.example.com", "not a url", "http://gw.example.com"] {
            s.claudeEndpoint = invalid
            #expect(s.claudeConfig == nil)
            let selection = await ModelRouter(settings: s).provider()
            #expect(selection.provider == nil)
            #expect(selection.error == SettingsStore.validateEndpoint(invalid))
        }
    }
}
