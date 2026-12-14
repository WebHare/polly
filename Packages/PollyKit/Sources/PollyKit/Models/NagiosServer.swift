import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How often Polly checks a source. A fixed list, so every source is checked at a sensible rate.
public enum PollInterval: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case fiveSeconds = 5
    case fifteenSeconds = 15
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    public static let `default` = PollInterval.oneMinute

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var duration: Duration { .seconds(rawValue) }

    /// "5 seconds", "1 minute", for the picker.
    public var label: String {
        switch self {
        case .fiveSeconds: "5 seconds"
        case .fifteenSeconds: "15 seconds"
        case .oneMinute: "1 minute"
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        }
    }

    /// "5 s", "1 min", for running text and lists.
    public var shortLabel: String {
        rawValue < 60 ? "\(rawValue) s" : "\(rawValue / 60) min"
    }
}

/// A server to monitor: a Nagios or Icinga server, a URL that Polly checks itself or a Polly feed (see `kind`). The password is not part of this record; `ServerStore` keeps it
/// in the keychain or the settings file depending on its `passwordStorage` setting.
public struct NagiosServer: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Nagios: base URL of the server, without credentials and without the `/nagios/...` path.
    /// Icinga: the address of its REST API (usually port 5665), without credentials and without `/v1/...`.
    /// URL monitor: the URL to check, without credentials.
    /// Feed: the feed's URL, with its path and query.
    public var baseURL: URL
    public var username: String
    /// When set, the password is sent as the value of this header instead of HTTP Basic authentication, and
    /// `username` is not used.
    public var authHeader: String?
    /// When false the server is kept in the settings but left out everywhere else: not polled, not shown in the
    /// overview ("disabled", the switch in Settings).
    public var enabled: Bool
    /// When set, the server is shown in the overview but not polled or counted, since that moment ("paused", the
    /// switch in the source detail).
    public var pausedSince: Date?
    public var kind: BackendKind
    public var ignoredHosts: Set<String> = []
    /// A feed file on this Mac: the permission to read it, from choosing it with Browse… (a security-scoped
    /// bookmark). Never shared with other devices.
    public var fileBookmark: Data?
    /// A feed file is stale when it hasn't changed for this long; nil is `defaultStaleAfter`.
    public var staleAfter: TimeInterval?

    public static let defaultStaleAfter: TimeInterval = 15 * 60
    /// How often Polly checks this source.
    public var pollInterval: PollInterval = .default
    /// Refuse an https server whose certificate the system doesn't trust. When false, Polly trusts whatever
    /// certificate this source presents (a self-signed one, for example), and only for this source.
    public var verifyTLS = true

    /// A feed read from a file on this Mac instead of a server.
    public var isFileFeed: Bool { kind == .feed && baseURL.isFileURL }
    /// Show local notifications when this server's problems change.
    public var notifications: Bool

    public init(id: UUID = UUID(), name: String, baseURL: URL, username: String, enabled: Bool = true,
                pausedSince: Date? = nil, kind: BackendKind = .nagios, notifications: Bool = false,
                authHeader: String? = nil) {
        self.id = id
        self.enabled = enabled
        self.pausedSince = pausedSince
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.kind = kind
        self.notifications = notifications
        self.authHeader = authHeader
    }

    public func availableHosts(in inventory: Set<String>) -> [String] {
        inventory.subtracting(ignoredHosts).sorted()
    }

    /// How requests to this server authenticate with `password`.
    public func credentials(password: String?) -> SourceCredentials {
        SourceCredentials(username: authHeader == nil ? username : "", password: password, headerName: authHeader)
    }

    public var isPaused: Bool { pausedSince != nil }

    /// Polled and counted: enabled and not paused.
    public var isActive: Bool { enabled && pausedSince == nil }

    /// The statusjson.cgi endpoint for this server.
    public var statusJSONURL: URL {
        baseURL.appending(path: "nagios/cgi-bin/statusjson.cgi")
    }

    /// The client for this server's monitoring system. Throws when its type is unavailable on this platform.
    public func makeBackend(password: String?, session: URLSession = .shared, wireLog: WireLog? = nil) throws -> any MonitorBackend {
        switch kind {
        case .nagios:
            var client = NagiosClient(server: self, password: password, session: session)
            client.wireLog = wireLog
            client.verifyTLS = verifyTLS
            return client
        case .icinga:
            var client = IcingaWebClient(server: self, password: password, session: session)
            client.wireLog = wireLog
            client.verifyTLS = verifyTLS
            return client
        case .icingaAPI:
            var client = IcingaClient(server: self, password: password, session: session)
            client.wireLog = wireLog
            client.verifyTLS = verifyTLS
            return client
        case .url:
            #if canImport(Security)
            var monitor = URLMonitor(server: self, password: password, session: session)
            monitor.wireLog = wireLog
            monitor.verifyTLS = verifyTLS
            return monitor
            #else
            throw BackendError("URL monitoring is only supported on Apple platforms.")
            #endif
        case .feed:
            var client = FeedClient(server: self, password: password, session: session)
            client.wireLog = wireLog
            client.verifyTLS = verifyTLS
            return client
        }
    }
}
