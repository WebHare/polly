#if canImport(Network)
import Foundation

/// Runs the MCP server while the setting is on, on the configured port, with the current token.
@MainActor
@Observable
public final class MCPService {
    public private(set) var listener: MCPListener?
    /// Read from the store once and kept, so a request never waits for the keychain.
    public private(set) var token: String?
    @ObservationIgnored private let monitor: MonitorModel
    @ObservationIgnored private let version: String
    @ObservationIgnored private let currentToken = TokenBox()

    public init(monitor: MonitorModel, version: String) {
        self.monitor = monitor
        self.version = version
    }

    public var state: MCPListener.State { listener?.state ?? .stopped }

    public var statusText: String { Self.statusText(state, enabled: monitor.mcpEnabled) }

    static func statusText(_ state: MCPListener.State, enabled: Bool) -> String {
        switch state {
        case .stopped: enabled ? "Not running." : "Off. Assistants can't reach Polly."
        case .starting: "Starting…"
        case .listening(let port): "Listening on \(MCPSetup.url(port: port))"
        case .failed(let message): "Not running: \(message)"
        }
    }

    /// Starts or stops the listener to match the settings. Call at launch and after the settings changed.
    public func apply() {
        guard monitor.mcpEnabled else {
            listener?.stop()
            listener = nil
            return
        }
        // Also turned on by hand in polly.yaml, or with the token removed there: make one.
        if token == nil { setToken(try? monitor.store.mcpToken() ?? monitor.store.newMCPToken()) }
        // A listener that failed (such as a port in use) is tried again.
        if let listener, listener.port == monitor.mcpPort {
            switch listener.state {
            case .listening, .starting: return
            case .failed, .stopped: break
            }
        }
        listener?.stop()
        let box = currentToken
        let server = MCPServer(token: { box.value }, tools: MCPTools(source: monitor), serverVersion: version)
        let listener = MCPListener(port: monitor.mcpPort, server: server)
        self.listener = listener
        listener.start()
    }

    public func setEnabled(_ enabled: Bool) throws {
        defer { apply() }
        try monitor.setMCPEnabled(enabled)
        if enabled { setToken(try monitor.store.mcpToken()) }
    }

    /// Replaces the token; assistants configured with the old one are refused from now on.
    public func newToken() throws {
        setToken(try monitor.store.newMCPToken())
    }

    private func setToken(_ token: String?) {
        self.token = token
        currentToken.value = token
    }
}

/// The token as the listener's queue reads it.
private final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif
