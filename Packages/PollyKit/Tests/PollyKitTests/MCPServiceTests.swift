#if canImport(Network)
import Foundation
import Testing
@testable import PollyKit

@Suite(.serialized)
@MainActor
struct MCPServiceTests {
    private func monitor(port: Int) throws -> MonitorModel {
        let settings = try SettingsFile.parse("mcpPort: \(port)\nsources: []")
        return MonitorModel(store: try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore(), initial: settings))
    }

    private func settle(_ service: MCPService) async throws {
        for _ in 0..<200 where !service.state.isFinal { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func ping(_ port: Int, token: String) async throws -> Int? {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        return (try await URLSession(configuration: .ephemeral).data(for: request).1 as? HTTPURLResponse)?.statusCode
    }

    @Test func offUntilEnabledThenListensWithTheToken() async throws {
        let port = Int.random(in: 40000...49000)
        let monitor = try monitor(port: port)
        let service = MCPService(monitor: monitor, version: "1")
        service.apply()
        #expect(service.state == .stopped)
        #expect(service.token == nil)
        try service.setEnabled(true)
        try await settle(service)
        #expect(service.state == .listening(port: port))
        let token = try #require(service.token)
        #expect(try await ping(port, token: token) == 200)

        let old = token
        try service.newToken()
        #expect(service.token != old)
        #expect(try await ping(port, token: old) == 401)
        #expect(try await ping(port, token: service.token!) == 200)

        try service.setEnabled(false)
        #expect(service.state == .stopped)
        #expect(!monitor.mcpEnabled)
    }

    @Test func enabledInTheFileWithoutATokenGetsOne() async throws {
        let port = Int.random(in: 40000...49000)
        let settings = try SettingsFile.parse("mcpEnabled: true\nmcpPort: \(port)\nsources: []")
        let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore(), initial: settings)
        let service = MCPService(monitor: MonitorModel(store: store), version: "1")
        service.apply()
        defer { service.listener?.stop() }
        let token = try #require(service.token)
        #expect(try store.mcpToken() == token)
        try await settle(service)
        #expect(try await ping(port, token: token) == 200)
    }

    @Test func statusTexts() {
        #expect(MCPService.statusText(.stopped, enabled: false) == "Off. Assistants can't reach Polly.")
        #expect(MCPService.statusText(.listening(port: 7659), enabled: true) == "Listening on http://127.0.0.1:7659/mcp")
        #expect(MCPService.statusText(.failed("Port 1 is busy."), enabled: true) == "Not running: Port 1 is busy.")
        #expect(MCPService.statusText(.starting, enabled: true) == "Starting…")
    }
}
#endif
