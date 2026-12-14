import Foundation

// Everything the app needs from a monitoring system. Implemented by Nagios, Icinga, by a plain "check this URL"
// backend and by Polly feeds, so nothing in here may mention CGI names, HTML or Nagios status bits.

/// The type of monitoring system a server runs. Stored as `type` in polly.yaml.
public enum BackendKind: String, Sendable, CaseIterable, Identifiable {
    /// A Nagios server, read through statusjson.cgi.
    case nagios
    /// An Icinga 2 server, read through Icinga Web 2 (its icingadb module, `IcingaWebClient`) with the user's own login.
    case icinga
    /// An Icinga 2 server, read through its REST API (`IcingaClient`) as an API user.
    case icingaAPI = "icinga-api"
    /// A website checked by Polly itself: DNS, HTTP and certificate (`URLMonitor`).
    case url
    /// A JSON document listing what needs attention, in Polly's own format (`FeedClient`, doc/feed-format.md).
    case feed

    public var id: String { rawValue }

    /// The name of the monitoring system as shown to the user.
    public var displayName: String {
        switch self {
        case .nagios: "Nagios"
        case .icinga, .icingaAPI: "Icinga"
        case .url: "URL"
        case .feed: "Feed"
        }
    }

    /// Example URL for the form's URL field.
    public var urlPlaceholder: String {
        switch self {
        case .nagios: "https://nagios.example.com"
        case .icinga: "https://icinga.example.com/icingaweb2"
        case .icingaAPI: "https://icinga.example.com:5665"
        case .url: "https://www.example.com/"
        case .feed: "https://portal.example.com/polly/feed.json"
        }
    }

    /// The label of the button that opens a problem in the browser.
    public var openLabel: String {
        switch self {
        case .nagios: "Open in Nagios"
        case .icinga, .icingaAPI: "Open in Icinga"
        case .url, .feed: "Open in browser"
        }
    }

    /// Whether the URL entered for this kind points at a monitoring system (and is cut back to its base
    /// URL) rather than being the address to check.
    public var urlIsMonitoringSystem: Bool { [.nagios, .icinga, .icingaAPI].contains(self) }

    /// The types the Type control offers. Both ways to reach Icinga are one entry there (see `connectionChoices`).
    public static let typeChoices: [BackendKind] = [.nagios, .icinga, .url, .feed]

    /// The entry of `typeChoices` this kind is shown as.
    public var typeChoice: BackendKind { self == .icingaAPI ? .icinga : self }

    /// The ways to connect to this kind's monitoring system, when it has more than one; the first is the default.
    public var connectionChoices: [BackendKind] { typeChoice == .icinga ? [.icinga, .icingaAPI] : [] }

    /// How this kind connects, for the choice between `connectionChoices`.
    public var connectionLabel: String {
        switch self {
        case .icinga: "Icinga Web login"
        case .icingaAPI: "REST API user"
        default: displayName
        }
    }

    /// What a backend of this kind supports, known without creating it (which reads the password).
    public var capabilities: BackendCapabilities {
        switch self {
        case .nagios: [.links, .relatedLinks, .commands, .monitorNotifications, .hostDetails, .recheck, .allChecks]
        case .icinga: [.links, .commands, .hostDetails, .recheck, .allChecks]
        case .icingaAPI: [.hostDetails, .allChecks]
        case .url: []
        case .feed: [.links, .allChecks]
        }
    }
}

public struct BackendCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// `checkURL(for:)` works.
    public static let links = BackendCapabilities(rawValue: 1 << 0)
    /// `relatedURL(for:)` works.
    public static let relatedLinks = BackendCapabilities(rawValue: 1 << 3)
    /// `prepareCommand(_:for:)` works.
    public static let commands = BackendCapabilities(rawValue: 1 << 1)
    /// `setNotificationsEnabled(_:)` works.
    public static let monitorNotifications = BackendCapabilities(rawValue: 1 << 2)
    /// `fetchHost(_:)` works.
    public static let hostDetails = BackendCapabilities(rawValue: 1 << 4)
    /// `recheck(_:)` works.
    public static let recheck = BackendCapabilities(rawValue: 1 << 5)
    /// `fetchAllHosts()` works.
    public static let allChecks = BackendCapabilities(rawValue: 1 << 6)
}

public enum CommandKind: String, Sendable {
    case acknowledge, downtime
}

/// What a downtime covers.
public enum DowntimeScope: String, Sendable, CaseIterable {
    /// Only the problem's own check: its service, or the host itself for a host problem.
    case service
    /// The problem's host and every service on it.
    case hostAndServices
}

/// Common downtime lengths, counted from the start time.
public enum DowntimePreset: String, Sendable, CaseIterable, Identifiable {
    case thirtyMinutes, oneHour, twoHours, untilTomorrowMorning

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .thirtyMinutes: "30 min"
        case .oneHour: "1 hour"
        case .twoHours: "2 hours"
        case .untilTomorrowMorning: "Until 09:00 tomorrow"
        }
    }
}

/// Parts of a command form that depend on what the server allows for this problem.
public struct CommandOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// A downtime can cover the host and all its services (`DowntimeScope.hostAndServices`).
    public static let hostScope = CommandOptions(rawValue: 1 << 0)
    /// A downtime can acknowledge the problem as well (`CommandInput.alsoAcknowledge`).
    public static let alsoAcknowledge = CommandOptions(rawValue: 1 << 1)
    /// The server records the login as the author, so there is no author to fill in.
    public static let authorIsLogin = CommandOptions(rawValue: 1 << 2)
}

/// What the user fills in for a command. `start`, `end`, `scope` and `alsoAcknowledge` are only used for a downtime.
public struct CommandInput: Equatable, Sendable {
    public var author: String
    public var comment: String
    public var start: String
    public var end: String
    public var notify: Bool
    public var scope: DowntimeScope
    public var alsoAcknowledge: Bool

    public init(author: String = "", comment: String = "", start: String = "", end: String = "", notify: Bool = false,
                scope: DowntimeScope = .service, alsoAcknowledge: Bool = false) {
        self.author = author
        self.comment = comment
        self.start = start
        self.end = end
        self.notify = notify
        self.scope = scope
        self.alsoAcknowledge = alsoAcknowledge
    }
}

/// A command form fetched from the server, ready to be filled in. Nothing is sent until `submit`.
public protocol PreparedCommand: Sendable {
    var kind: CommandKind { get }
    /// What the command is about: one problem, or the rows selected together, in list order.
    var problems: [ServiceProblem] { get }
    /// Proposed values. `start`/`end` are in the notation and time zone the server itself uses.
    var defaults: CommandInput { get }
    /// What the server offers beyond the basic command.
    var options: CommandOptions { get }
    /// The end time for `preset`, counted from `start`, in the server's notation; nil when it can't be calculated.
    func end(for preset: DowntimePreset, from start: String) -> String?
    /// Runs the same checks as `submit` without sending anything.
    func validate(_ input: CommandInput) throws
    /// Sends the command once. It is never retried: a second attempt could acknowledge or schedule twice.
    func submit(_ input: CommandInput) async throws
}

public extension PreparedCommand {
    var options: CommandOptions { [] }
    func end(for preset: DowntimePreset, from start: String) -> String? { nil }

    /// The downtime scope that covers only the selected checks.
    var ownScopeLabel: String {
        guard problems.count == 1 else { return "Only these \(problems.count) checks" }
        return problems[0].isHostCheck ? "This host only" : "This service only"
    }

    /// The downtime scope that covers the hosts of the selected checks with all their services.
    var hostScopeLabel: String {
        let hosts = problems.map(\.host).uniqued()
        return hosts.count == 1 ? "Host \(hosts[0]) and its services" : "Their \(hosts.count) hosts and all their services"
    }

    /// "web1/HTTP and web2/Disk" for a command on several checks, the first five and how many more; nil for one.
    var targetSummary: String? {
        guard problems.count > 1 else { return nil }
        let names = problems.map { [$0.host, $0.service].filter { !$0.isEmpty }.joined(separator: "/") }
        let shown = names.count > 6 ? 5 : names.count
        return shown < names.count ? "\(names.prefix(shown).joined(separator: ", ")) and \(names.count - shown) more"
            : "\(names.dropLast().joined(separator: ", ")) and \(names.last!)"
    }

    /// Why a downtime doesn't offer to acknowledge as well; nil when something can be acknowledged.
    var acknowledgedNote: String? {
        guard !problems.contains(where: \.canAcknowledge) else { return nil }
        return problems.count == 1 && problems[0].acknowledged ? "The problem is already acknowledged." : "There is nothing to acknowledge."
    }
}

extension Array {
    /// The elements in order, leaving out those whose `key` was seen before.
    func uniqued<Key: Hashable>(by key: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        return filter { seen.insert(key($0)).inserted }
    }
}

extension Array where Element: Hashable {
    /// The elements in order, each only the first time.
    func uniqued() -> [Element] { uniqued { $0 } }
}

/// A command that takes several requests (e.g. a downtime plus an acknowledgement) stopped halfway. The requests
/// before `failed` were accepted, so the whole command must not be sent again.
public struct CommandSequenceError: LocalizedError, Equatable, Sendable {
    public var accepted: [String]
    public var failed: String
    public var notSent: [String]
    public var reason: String

    public init(accepted: [String], failed: String, notSent: [String], reason: String) {
        self.accepted = accepted
        self.failed = failed
        self.notSent = notSent
        self.reason = reason
    }

    public var errorDescription: String? {
        var parts = [reason, "Accepted: \(accepted.joined(separator: ", ")).", "Not confirmed: \(failed)."]
        if !notSent.isEmpty { parts.append("Not sent: \(notSent.joined(separator: ", ")).") }
        return parts.joined(separator: " ")
    }
}

public struct BackendError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public protocol MonitorBackend: Sendable {
    var capabilities: BackendCapabilities { get }
    func testConnection() async throws
    func fetchHostNames() async throws -> Set<String>
    func fetchStatus() async throws -> ServerStatus
    /// The page for this check in the monitoring system's web UI, to open in the browser.
    func checkURL(for problem: ServiceProblem) throws -> URL
    /// A link configured for the check (action or notes URL), resolved by the monitoring system.
    func relatedURL(for problem: ServiceProblem) async throws -> URL
    /// Fetches what is needed to send a command, without sending it.
    func prepareCommand(_ kind: CommandKind, for problem: ServiceProblem) async throws -> any PreparedCommand
    /// One form for several problems of this source: submitting it sends the command for each of them.
    func prepareCommand(_ kind: CommandKind, for problems: [ServiceProblem]) async throws -> any PreparedCommand
    /// Turns the monitoring system's own notifications to all its contacts on or off. Sent once, never retried;
    /// the change shows in a later `fetchStatus()`.
    func setNotificationsEnabled(_ enabled: Bool) async throws
    /// One host with all its checks, healthy ones included, asked for right now.
    func fetchHost(_ name: String) async throws -> HostDetail
    /// Every host with all its checks, healthy ones included, sorted by host name. Heavier than `fetchStatus()`, so
    /// only asked for while the user looks at the full list.
    func fetchAllHosts() async throws -> [HostDetail]
    /// Asks the monitoring system to run the check now: the service, or the host itself for a host problem. Sent
    /// once, never retried; the result shows in a later `fetchStatus()`.
    func recheck(_ problem: ServiceProblem) async throws
}

public extension MonitorBackend {
    var capabilities: BackendCapabilities { [] }

    func checkURL(for problem: ServiceProblem) throws -> URL {
        throw BackendError("Opening checks is not supported for this source type.")
    }

    func relatedURL(for problem: ServiceProblem) async throws -> URL {
        throw BackendError("Check links are not supported for this source type.")
    }

    func prepareCommand(_ kind: CommandKind, for problem: ServiceProblem) async throws -> any PreparedCommand {
        throw BackendError("Commands are not supported for this source type.")
    }

    func prepareCommand(_ kind: CommandKind, for problems: [ServiceProblem]) async throws -> any PreparedCommand {
        guard problems.count == 1 else { throw BackendError("Commands are not supported for this source type.") }
        return try await prepareCommand(kind, for: problems[0])
    }

    func setNotificationsEnabled(_ enabled: Bool) async throws {
        throw BackendError("Notifications can't be switched for this source type.")
    }

    func fetchHost(_ name: String) async throws -> HostDetail {
        throw BackendError("Host details are not supported for this source type.")
    }

    func fetchAllHosts() async throws -> [HostDetail] {
        throw BackendError("Listing every check is not supported for this source type.")
    }

    func recheck(_ problem: ServiceProblem) async throws {
        throw BackendError("Rechecking is not supported for this source type.")
    }
}
