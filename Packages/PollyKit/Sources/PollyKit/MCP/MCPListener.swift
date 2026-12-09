#if canImport(Network)
import Foundation
import Network

/// Accepts HTTP connections on 127.0.0.1 and hands each request to an `MCPServer`. One request per connection.
@MainActor
@Observable
public final class MCPListener {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case listening(port: Int)
        case failed(String)

        /// Started or failed: no change expected without a new `start()` or `stop()`.
        public var isFinal: Bool {
            switch self {
            case .listening, .failed, .stopped: true
            case .starting: false
            }
        }
    }

    public private(set) var state = State.stopped
    @ObservationIgnored public let port: Int
    @ObservationIgnored private let server: MCPServer
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "nl.webhare.polly.mcp")
    /// The longest a client may take to send its request.
    nonisolated static let requestTimeout: TimeInterval = 30

    /// `port` 0 lets the system choose one (tests).
    public init(port: Int, server: MCPServer) {
        self.port = port
        self.server = server
    }

    public func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback),
                                                     port: NWEndpoint.Port(rawValue: UInt16(port)) ?? .any)
        parameters.acceptLocalOnly = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            state = .failed(Self.message(for: error, port: port))
            return
        }
        self.listener = listener
        state = .starting
        let port = self.port
        listener.stateUpdateHandler = { [weak self, weak listener] update in
            let actual = listener?.port.map { Int($0.rawValue) }
            Task { @MainActor in
                guard let self, self.listener === listener else { return }
                switch update {
                case .ready: self.state = .listening(port: actual ?? port)
                case .failed(let error), .waiting(let error):
                    self.state = .failed(Self.message(for: error, port: port))
                    self.listener?.cancel()
                    self.listener = nil
                case .cancelled, .setup: break
                @unknown default: break
                }
            }
        }
        let server = self.server, queue = self.queue
        listener.newConnectionHandler = { connection in
            Self.serve(connection, server: server, queue: queue)
        }
        listener.start(queue: queue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        state = .stopped
    }

    nonisolated static func message(for error: Error, port: Int) -> String {
        if case NWError.posix(let code) = error, code == .EADDRINUSE {
            return "Port \(port) is already in use by another program."
        }
        return "Could not listen on port \(port): \(error.localizedDescription)"
    }

    // MARK: - Connections

    private nonisolated static func serve(_ connection: NWConnection, server: MCPServer, queue: DispatchQueue) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + requestTimeout) { connection.cancel() }
        receive(connection, buffer: Data(), server: server)
    }

    private nonisolated static func receive(_ connection: NWConnection, buffer: Data, server: MCPServer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer) {
            case .request(let request, _):
                Task {
                    let response = await server.handle(request)
                    send(response, on: connection)
                }
            case .invalid(let status):
                send(HTTPResponse(status: status), on: connection)
            case .incomplete:
                if error != nil || isComplete { connection.cancel() } else { receive(connection, buffer: buffer, server: server) }
            }
        }
    }

    private nonisolated static func send(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif
