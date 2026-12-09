import Foundation

/// What the user needs to connect an assistant to Polly's MCP server.
public enum MCPSetup {
    /// "POLY" on a phone keypad.
    public static let defaultPort = 7659
    public static let serverName = "Polly"
    public static let tokenPlaceholder = "$TOKEN"

    public static func url(port: Int) -> String { "http://127.0.0.1:\(port)\(MCPServer.path)" }

    /// The Claude Code command that adds Polly for all projects. Without a token it shows `$TOKEN`, so the
    /// command can be shown on screen; the token itself is URL-safe and needs no further quoting.
    public static func claudeCommand(port: Int, token: String? = nil) -> String {
        "claude mcp add --scope user --transport http \(serverName) \(url(port: port)) "
            + "--header \"Authorization: Bearer \(token ?? tokenPlaceholder)\""
    }

    /// 32 random bytes, base64url without padding.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
