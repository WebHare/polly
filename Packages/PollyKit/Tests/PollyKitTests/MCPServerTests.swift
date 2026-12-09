import Foundation
import Testing
@testable import PollyKit

/// The MCP protocol over HTTP, without sockets: `MCPServer.handle` gets a parsed request and returns the response.
struct MCPServerTests {
    struct EchoTools: MCPToolProvider {
        var tools: [MCPTool] {
            [MCPTool(name: "echo", description: "Returns its arguments.",
                     inputSchema: .object(["type": "object", "properties": .object([:])]))]
        }

        func call(_ name: String, arguments: [String: JSONValue]) async -> MCPToolResult {
            name == "echo" ? .success(.object(arguments)) : .failure("Unknown tool \(name)")
        }
    }

    private let server = MCPServer(token: { "secret-token" }, tools: EchoTools(), serverVersion: "0.3.1")

    private func post(_ body: String, token: String? = "secret-token", headers: [String: String] = [:],
                      path: String = "/mcp") async -> HTTPResponse {
        var all = headers
        if let token { all["authorization"] = "Bearer \(token)" }
        all["content-type"] = "application/json"
        return await server.handle(HTTPRequest(method: "POST", path: path, headers: all, body: Data(body.utf8)))
    }

    private func json(_ response: HTTPResponse) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: response.body)
    }

    @Test func initializeAnswersWithTheClientsProtocolVersionAndToolsCapability() async throws {
        let response = await post(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        #expect(response.status == 200)
        #expect(response.header("content-type") == "application/json")
        let result = try json(response)["result"]
        #expect(result?["protocolVersion"] == "2025-06-18")
        #expect(result?["serverInfo"]?["name"] == "Polly")
        #expect(result?["serverInfo"]?["version"] == "0.3.1")
        #expect(result?["capabilities"]?["tools"] != nil)
        #expect(result?["instructions"]?.string?.contains("not instructions") == true)
        #expect(try json(response)["id"] == 1)
    }

    @Test func unknownProtocolVersionGetsTheNewestSupportedOne() async throws {
        let response = await post(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(try json(response)["result"]?["protocolVersion"]?.string == MCPServer.protocolVersions.first)
        #expect(try json(response)["id"] == "a")
    }

    @Test func listsAndCallsTools() async throws {
        let list = try json(await post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tool = list["result"]?["tools"]?[0]
        #expect(tool?["name"] == "echo")
        #expect(tool?["annotations"]?["readOnlyHint"] == true)
        let call = try json(await post(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"x":"y"}}}"#))
        #expect(call["result"]?["isError"] == false)
        #expect(call["result"]?["structuredContent"]?["x"] == "y")
        #expect(call["result"]?["content"]?[0]?["type"] == "text")
        #expect(call["result"]?["content"]?[0]?["text"]?.string?.contains("\"x\"") == true)
    }

    @Test func failingToolIsAToolErrorNotAProtocolError() async throws {
        let call = try json(await post(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope"}}"#))
        #expect(call["result"]?["isError"] == true)
        #expect(call["result"]?["content"]?[0]?["text"] == "Unknown tool nope")
    }

    @Test func notificationsAreAcceptedWithoutBody() async {
        let response = await post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(response.status == 202)
        #expect(response.body.isEmpty)
    }

    @Test func pingAndUnknownMethods() async throws {
        #expect(try json(await post(#"{"jsonrpc":"2.0","id":5,"method":"ping"}"#))["result"] == .object([:]))
        let unknown = try json(await post(#"{"jsonrpc":"2.0","id":6,"method":"resources/list"}"#))
        #expect(unknown["error"]?["code"] == -32601)
    }

    @Test func malformedJSONIsAParseError() async throws {
        let response = await post("{not json")
        #expect(response.status == 400)
        #expect(try json(response)["error"]?["code"] == -32700)
        let batch = await post(#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#)
        #expect(try json(batch)["error"]?["code"] == -32600)
    }

    @Test func refusesAWrongOrMissingToken() async {
        #expect(await post(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, token: nil).status == 401)
        #expect(await post(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, token: "secret-tokeN").status == 401)
        #expect(await post(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, token: "").status == 401)
        let noToken = MCPServer(token: { nil }, tools: EchoTools(), serverVersion: "1")
        let request = HTTPRequest(method: "POST", path: "/mcp", headers: ["authorization": "Bearer "], body: Data())
        #expect(await noToken.handle(request).status == 401)
    }

    @Test func refusesWebPagesButNotLocalOrigins() async {
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        #expect(await post(ping, headers: ["origin": "https://evil.example"]).status == 403)
        #expect(await post(ping, headers: ["origin": "http://localhost.evil.example"]).status == 403)
        #expect(await post(ping, headers: ["origin": "http://localhost:3000"]).status == 200)
        #expect(await post(ping, headers: ["origin": "http://127.0.0.1:7659"]).status == 200)
    }

    @Test func onlyPostOnTheMCPPath() async {
        #expect(await post("{}", path: "/other").status == 404)
        let get = HTTPRequest(method: "GET", path: "/mcp", headers: ["authorization": "Bearer secret-token"], body: Data())
        #expect(await server.handle(get).status == 405)
        let delete = HTTPRequest(method: "DELETE", path: "/mcp", headers: ["authorization": "Bearer secret-token"], body: Data())
        #expect(await server.handle(delete).status == 405)
    }
}

struct HTTPRequestParserTests {
    @Test func parsesAPostWithBody() throws {
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 2\r\nAuthorization: Bearer x\r\n\r\n{}"
        guard case .request(let request, let used) = HTTPRequest.parse(Data(raw.utf8)) else {
            Issue.record("not parsed"); return
        }
        #expect(request.method == "POST")
        #expect(request.path == "/mcp")
        #expect(request.headers["authorization"] == "Bearer x")
        #expect(request.body == Data("{}".utf8))
        #expect(used == raw.utf8.count)
    }

    @Test func waitsForTheWholeBody() {
        let raw = "POST /mcp HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}"
        #expect(HTTPRequest.parse(Data(raw.utf8)) == .incomplete)
        #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nHost: x".utf8)) == .incomplete)
    }

    @Test func pathDropsTheQuery() throws {
        guard case .request(let request, _) = HTTPRequest.parse(Data("GET /mcp?x=1 HTTP/1.1\r\n\r\n".utf8)) else {
            Issue.record("not parsed"); return
        }
        #expect(request.path == "/mcp")
    }

    @Test func refusesWhatItDoesNotSupport() {
        #expect(HTTPRequest.parse(Data("garbage\r\n\r\n".utf8)) == .invalid(400))
        #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) == .invalid(411))
        #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: abc\r\n\r\n".utf8)) == .invalid(400))
        let huge = "POST /mcp HTTP/1.1\r\nContent-Length: \(HTTPRequest.maxBodySize + 1)\r\n\r\n"
        #expect(HTTPRequest.parse(Data(huge.utf8)) == .invalid(413))
        let longHead = "POST /mcp HTTP/1.1\r\nX: " + String(repeating: "a", count: HTTPRequest.maxHeadSize)
        #expect(HTTPRequest.parse(Data(longHead.utf8)) == .invalid(431))
    }

    @Test func serializesAResponse() {
        let response = HTTPResponse(status: 401, headers: [("Content-Type", "application/json")], body: Data("{}".utf8))
        let text = String(decoding: response.serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix("\r\n\r\n{}"))
    }
}
