#if canImport(Network)
import Foundation
import Testing
@testable import PollyKit

/// The listener over real loopback TCP.
@Suite(.serialized)
@MainActor
struct MCPListenerTests {
    struct NoTools: MCPToolProvider {
        var tools: [MCPTool] { [] }
        func call(_ name: String, arguments: [String: JSONValue]) async -> MCPToolResult { .failure("none") }
    }

    private func started(port: Int = 0) async throws -> MCPListener {
        let listener = MCPListener(port: port, server: MCPServer(token: { "t0ken-value" }, tools: NoTools(), serverVersion: "1"))
        listener.start()
        for _ in 0..<200 where !listener.state.isFinal { try await Task.sleep(for: .milliseconds(10)) }
        return listener
    }

    @Test func answersAnMCPRequestOnLoopback() async throws {
        let listener = try await started()
        defer { listener.stop() }
        guard case .listening(let port) = listener.state else { Issue.record("\(listener.state)"); return }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.setValue("Bearer t0ken-value", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data)["id"] == 7)

        request.setValue("Bearer wrong", forHTTPHeaderField: "Authorization")
        let (_, refused) = try await URLSession(configuration: .ephemeral).data(for: request)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
    }

    @Test func aTakenPortIsReported() async throws {
        let first = try await started()
        defer { first.stop() }
        guard case .listening(let port) = first.state else { Issue.record("\(first.state)"); return }
        let second = try await started(port: port)
        defer { second.stop() }
        guard case .failed(let message) = second.state else { Issue.record("\(second.state)"); return }
        #expect(message.contains("\(port)"))
        #expect(message.contains("in use"))
    }

    @Test func stopsListening() async throws {
        let listener = try await started()
        guard case .listening(let port) = listener.state else { Issue.record("\(listener.state)"); return }
        listener.stop()
        #expect(listener.state == .stopped)
        try await Task.sleep(for: .milliseconds(50))
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!, timeoutInterval: 2)
        request.httpMethod = "POST"
        await #expect(throws: (any Error).self) { try await URLSession(configuration: .ephemeral).data(for: request) }
    }
}
#endif
