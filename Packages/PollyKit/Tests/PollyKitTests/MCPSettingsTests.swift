import Foundation
import Testing
@testable import PollyKit

struct MCPSettingsTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "polly-test-\(UUID().uuidString).yaml")
    }

    @Test func offByDefaultOnPort7659() throws {
        let settings = try SettingsFile.parse("sources: []")
        #expect(!settings.mcpEnabled)
        #expect(settings.mcpPort == 7659)
        #expect(settings.mcpToken == nil)
    }

    @Test func readsAndWritesTheSettings() throws {
        let settings = try SettingsFile.parse("mcpEnabled: true\nmcpPort: 8123\npasswordStorage: file\nmcpToken: abc-DEF_123\n")
        #expect(settings.mcpEnabled)
        #expect(settings.mcpPort == 8123)
        #expect(settings.mcpToken == "abc-DEF_123")
        #expect(try SettingsFile.parse(SettingsFile.render(settings)) == settings)
        #expect(SettingsFile.render(PollySettings()).contains("mcpEnabled: false"))
        #expect(!SettingsFile.render(PollySettings()).contains("mcpToken"))
    }

    @Test func refusesAnInvalidPort() {
        #expect(throws: SettingsFileError.self) { try SettingsFile.parse("mcpPort: 0") }
        #expect(throws: SettingsFileError.self) { try SettingsFile.parse("mcpPort: 70000") }
    }

    @Test func enablingCreatesATokenInTheKeychain() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let keychain = InMemoryCredentialStore()
        let store = try ServerStore(fileURL: file, credentials: keychain)
        #expect(try store.mcpToken() == nil)
        try store.setMCPEnabled(true)
        let token = try #require(try store.mcpToken())
        #expect(token.count >= 40)
        #expect(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(try keychain.password(for: ServerStore.mcpTokenID) == token)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(token))
        // Turning it off and on keeps the token, so the assistants stay configured.
        try store.setMCPEnabled(false)
        try store.setMCPEnabled(true)
        #expect(try store.mcpToken() == token)
        let fresh = try ServerStore(fileURL: file, credentials: keychain)
        #expect(fresh.mcpEnabled)
        #expect(try fresh.mcpToken() == token)
    }

    @Test func newTokenReplacesTheOldOne() throws {
        let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore())
        try store.setMCPEnabled(true)
        let old = try store.mcpToken()
        let new = try store.newMCPToken()
        #expect(new != old)
        #expect(try store.mcpToken() == new)
    }

    @Test func tokenFollowsThePasswordStorage() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let keychain = InMemoryCredentialStore()
        let store = try ServerStore(fileURL: file, credentials: keychain)
        try store.setMCPEnabled(true)
        let token = try #require(try store.mcpToken())
        try store.setPasswordStorage(.file)
        #expect(try keychain.password(for: ServerStore.mcpTokenID) == nil)
        // Read back as YAML: a token that starts with a digit or "-" is written in quotes.
        #expect(try SettingsFile.parse(String(contentsOf: file, encoding: .utf8)).mcpToken == token)
        #expect(try store.mcpToken() == token)
        let renewed = try store.newMCPToken()
        #expect(try keychain.password(for: ServerStore.mcpTokenID) == nil)
        try store.setPasswordStorage(.keychain)
        #expect(try keychain.password(for: ServerStore.mcpTokenID) == renewed)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("mcpToken"))
    }

    @Test func claudeCommand() {
        #expect(MCPSetup.url(port: 7659) == "http://127.0.0.1:7659/mcp")
        #expect(MCPSetup.claudeCommand(port: 7659) ==
            #"claude mcp add --scope user --transport http Polly http://127.0.0.1:7659/mcp --header "Authorization: Bearer $TOKEN""#)
        #expect(MCPSetup.claudeCommand(port: 8000, token: "abc_1-2") ==
            #"claude mcp add --scope user --transport http Polly http://127.0.0.1:8000/mcp --header "Authorization: Bearer abc_1-2""#)
    }

    @Test func tokensAreRandomAndURLSafe() {
        let tokens = Set((0..<20).map { _ in MCPSetup.makeToken() })
        #expect(tokens.count == 20)
        #expect(tokens.allSatisfy { $0.count == 43 && !$0.contains("=") && !$0.contains("+") && !$0.contains("/") })
    }
}
