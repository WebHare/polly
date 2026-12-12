import Foundation

/// Common envelope of every statusjson.cgi response.
struct StatusJSONEnvelope<DataPayload: Decodable>: Decodable {
    struct Result: Decodable {
        var type_code: Int
        var type_text: String?
        var message: String?
        var query: String?
    }
    var result: Result
    var data: DataPayload?
}

public struct HostCounts: Equatable, Sendable, Decodable {
    public var up = 0, down = 0, unreachable = 0, pending = 0
    public init(up: Int = 0, down: Int = 0, unreachable: Int = 0, pending: Int = 0) {
        self.up = up; self.down = down; self.unreachable = unreachable; self.pending = pending
    }
}

public struct ServiceCounts: Equatable, Sendable, Decodable {
    public var ok = 0, warning = 0, critical = 0, unknown = 0, pending = 0
    public init(ok: Int = 0, warning: Int = 0, critical: Int = 0, unknown: Int = 0, pending: Int = 0) {
        self.ok = ok; self.warning = warning; self.critical = critical; self.unknown = unknown; self.pending = pending
    }
}

/// Overall severity, ordered so `max()` gives the worst.
public enum Severity: Int, Comparable, Sendable {
    case ok, unknown, warning, critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Where a check is in its retries: a problem only counts as confirmed ("hard") after the last attempt.
public struct CheckAttempt: Hashable, Sendable {
    public var hard: Bool
    public var current: Int
    public var max: Int

    public init(hard: Bool, current: Int, max: Int) {
        self.hard = hard
        self.current = current
        self.max = max
    }

    public var label: String { "\(hard ? "HARD" : "SOFT") \(current)/\(max)" }
}

/// Why a host itself is a problem.
public enum HostState: String, Hashable, Sendable {
    case down, unreachable
}

/// A check that is not OK: a service, or the host itself when `hostState` is set.
public struct ServiceProblem: Identifiable, Hashable, Sendable {
    public var host: String
    /// Empty for a host problem.
    public var service: String
    /// Set when the problem is the host itself being down or unreachable.
    public var hostState: HostState?
    public var severity: Severity
    /// When the service entered its current state (Nagios `last_state_change`).
    public var since: Date?
    /// First line of the check's output.
    public var output: String
    /// Further output lines, separated by newlines.
    public var longOutput: String
    public var lastCheck: Date?
    public var acknowledged: Bool
    /// Number of scheduled downtimes the check is currently in; 0 means none.
    public var downtimeDepth: Int
    public var checkAttempt: CheckAttempt?
    public var nextCheck: Date?
    /// The source's own key for an item that isn't a host or service, such as a feed item. Identifies the problem
    /// instead of host and service, so a renamed item is still the same problem.
    public var itemID: String?
    /// When the item has to be dealt with, if the source says so.
    public var due: Date?
    /// The item's own page, for a source that has one per item.
    public var link: URL?
    /// Extra facts about the item to show in its detail, in the source's order.
    public var fields: [ProblemField]
    public var id: String { itemID ?? "\(host)/\(service)" }

    public var isHost: Bool { hostState != nil }

    /// The host check itself: a host problem, or a host row of the All list while the host is up.
    public var isHostCheck: Bool { isHost || (service.isEmpty && itemID == nil) }

    /// Whether there is a problem to acknowledge: not OK and not acknowledged yet. A host that is up has nothing to
    /// acknowledge, also when one of its services fails.
    public var canAcknowledge: Bool { !acknowledged && severity != .ok && (isHost || !isHostCheck) }

    /// "DOWN" / "UNREACHABLE" for the status pill of a host problem; nil for a service, which shows its severity.
    public var stateLabel: String? { hostState?.rawValue.uppercased() }

    /// What to show after the host name: the service, or "Host down" / "Host unreachable".
    public var title: String {
        switch hostState {
        case .down: "Host down"
        case .unreachable: "Host unreachable"
        case nil: service
        }
    }

    /// " · acknowledged · in downtime": the states to show after the service name, each with its separator.
    public var stateNote: String {
        [acknowledged ? "acknowledged" : nil, downtimeDepth > 0 ? "in downtime" : nil]
            .compactMap { $0 }.map { " · \($0)" }.joined()
    }

    public init(host: String, service: String, severity: Severity, since: Date? = nil, output: String = "",
                longOutput: String = "", lastCheck: Date? = nil, acknowledged: Bool = false, downtimeDepth: Int = 0,
                checkAttempt: CheckAttempt? = nil, nextCheck: Date? = nil, hostState: HostState? = nil,
                itemID: String? = nil, due: Date? = nil, link: URL? = nil, fields: [ProblemField] = []) {
        self.host = host
        self.service = hostState == nil ? service : ""
        self.hostState = hostState
        self.severity = severity
        self.since = since
        self.output = output
        self.longOutput = longOutput
        self.lastCheck = lastCheck
        self.acknowledged = acknowledged
        self.downtimeDepth = downtimeDepth
        self.checkAttempt = checkAttempt
        self.nextCheck = nextCheck
        self.itemID = itemID
        self.due = due
        self.link = link
        self.fields = fields
    }
}

/// A label and value the source reports about a problem, shown as they are.
public struct ProblemField: Hashable, Sendable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// What a source that isn't about hosts and services calls the things it counts ("ticket", "tickets").
public struct ItemNoun: Equatable, Sendable {
    public var one: String
    public var other: String

    public init(one: String, other: String) {
        self.one = one
        self.other = other
    }

    public static let items = ItemNoun(one: "item", other: "items")

    public func callAsFunction(_ count: Int) -> String { count == 1 ? one : other }
}

public extension ServiceProblem {
    /// The host itself is down or unreachable; that is always critical.
    static func host(_ host: String, _ state: HostState, since: Date? = nil, output: String = "", longOutput: String = "",
                     lastCheck: Date? = nil, acknowledged: Bool = false, downtimeDepth: Int = 0,
                     checkAttempt: CheckAttempt? = nil, nextCheck: Date? = nil) -> ServiceProblem {
        ServiceProblem(host: host, service: "", severity: .critical, since: since, output: output, longOutput: longOutput,
                       lastCheck: lastCheck, acknowledged: acknowledged, downtimeDepth: downtimeDepth,
                       checkAttempt: checkAttempt, nextCheck: nextCheck, hostState: state)
    }
}

public extension Array where Element == ServiceProblem {
    /// The hosts that are down or unreachable themselves.
    var downHosts: Set<String> { Set(filter(\.isHost).map(\.host)) }

    /// The problems to show: a host that is down stands for everything on it, so its services are left out.
    var hidingServicesOnDownHosts: [ServiceProblem] {
        let down = downHosts
        return filter { $0.isHost || !down.contains($0.host) }
    }
}

public struct ServerStatus: Equatable, Sendable {
    public var hosts: HostCounts
    public var services: ServiceCounts
    public var problems: [ServiceProblem]
    public var fetchedAt: Date
    /// Whether the monitoring system itself sends notifications to its contacts (Nagios' program-wide
    /// `enable_notifications`); nil when it doesn't report this.
    public var notificationsEnabled: Bool? = nil
    /// Set for a source that counts items instead of hosts and services (a feed). Its items are then counted in
    /// `services`, and `hosts` stays empty.
    public var itemNoun: ItemNoun? = nil
    /// When the source's data was last written, for a feed file: its modification time.
    public var updatedAt: Date? = nil
    /// The items that are fine, for a source whose answer lists them too (a feed); nil for a source that only lists
    /// its problems. They are never problems: only `services.ok` counts them.
    public var okItems: [ServiceProblem]? = nil

    /// Every check of the source per host (for a feed: every item per group), A–Z, when the answer itself lists
    /// them all, so All needs no request of its own; nil when it doesn't.
    /// A group has no state of its own, so it is reported as a host that is up: it is shown by its items.
    public var allHosts: [HostDetail]? {
        guard let okItems else { return nil }
        return Dictionary(grouping: problems + okItems, by: \.host)
            .map { name, items in
                let checks = items.map { item in
                    CheckDetail(name: item.service, state: CheckState(item.severity), output: item.output,
                                longOutput: item.longOutput, since: item.since, lastCheck: item.lastCheck,
                                acknowledged: item.acknowledged, itemID: item.itemID, due: item.due, link: item.link,
                                fields: item.fields)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return HostDetail(name: name, host: CheckDetail(name: "", state: .up), services: checks, fetchedAt: fetchedAt)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func excluding(hosts ignored: Set<String>) -> Self {
        var result = self
        result.problems = problems.filter { !ignored.contains($0.host) }
        result.okItems = okItems?.filter { !ignored.contains($0.host) }
        // Aggregate counts come from separate requests. Only named problems can be attributed to a host.
        result.hosts.down = result.problems.filter { $0.hostState == .down }.count
        result.hosts.unreachable = result.problems.filter { $0.hostState == .unreachable }.count
        let services = result.problems.filter { !$0.isHost }
        result.services.warning = services.filter { $0.severity == .warning }.count
        result.services.critical = services.filter { $0.severity == .critical }.count
        result.services.unknown = services.filter { $0.severity == .unknown }.count
        return result
    }

    public var severity: Severity {
        if hosts.down + hosts.unreachable > 0 || services.critical > 0 { return .critical }
        if services.warning > 0 { return .warning }
        if services.unknown > 0 { return .unknown }
        return .ok
    }
}

// statusjson.cgi bit values for service states (see cgi/statusjson.c / include/statusdata.h).
enum NagiosServiceState: Int {
    case pending = 1, ok = 2, warning = 4, unknown = 8, critical = 16

    var severity: Severity? {
        switch self {
        case .warning: .warning
        case .unknown: .unknown
        case .critical: .critical
        case .ok, .pending: nil
        }
    }
}

// statusjson.cgi bit values for host states.
enum NagiosHostState: Int {
    case pending = 1, up = 2, down = 4, unreachable = 8

    var problem: HostState? {
        switch self {
        case .down: .down
        case .unreachable: .unreachable
        case .up, .pending: nil
        }
    }
}
