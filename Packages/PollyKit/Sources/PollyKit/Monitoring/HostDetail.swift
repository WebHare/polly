import Foundation

/// The state of one check, healthy ones included (a `ServiceProblem` only describes checks that are not OK).
public enum CheckState: String, Sendable, CaseIterable {
    case up, down, unreachable
    case ok, warning, critical, unknown
    case pending

    /// As Nagios shows it: "OK", "CRITICAL", "DOWN".
    public var word: String { rawValue.uppercased() }

    public var isProblem: Bool {
        switch self {
        case .down, .unreachable, .warning, .critical, .unknown: true
        case .up, .ok, .pending: false
        }
    }
}

/// One check of a host as the monitoring system reports it right now. `name` is empty for the host check itself.
public struct CheckDetail: Equatable, Sendable {
    public var name: String
    public var state: CheckState
    public var output: String
    public var longOutput: String
    public var since: Date?
    public var lastCheck: Date?
    public var nextCheck: Date?
    public var acknowledged: Bool
    public var downtimeDepth: Int
    public var checkAttempt: CheckAttempt?
    /// For an item of a feed: its own key, deadline, page and extra facts (see `ServiceProblem`).
    public var itemID: String?
    public var due: Date?
    public var link: URL?
    public var fields: [ProblemField]

    public init(name: String, state: CheckState, output: String = "", longOutput: String = "", since: Date? = nil,
                lastCheck: Date? = nil, nextCheck: Date? = nil, acknowledged: Bool = false, downtimeDepth: Int = 0,
                checkAttempt: CheckAttempt? = nil, itemID: String? = nil, due: Date? = nil, link: URL? = nil,
                fields: [ProblemField] = []) {
        self.name = name
        self.state = state
        self.output = output
        self.longOutput = longOutput
        self.since = since
        self.lastCheck = lastCheck
        self.nextCheck = nextCheck
        self.acknowledged = acknowledged
        self.downtimeDepth = downtimeDepth
        self.checkAttempt = checkAttempt
        self.itemID = itemID
        self.due = due
        self.link = link
        self.fields = fields
    }
}

/// A host with all its checks, fetched on request (`MonitorBackend.fetchHost`). For a feed, a group with its items.
public struct HostDetail: Equatable, Sendable {
    public var name: String
    /// The host check itself.
    public var host: CheckDetail
    /// Every service on the host, sorted by name.
    public var services: [CheckDetail]
    public var fetchedAt: Date

    public init(name: String, host: CheckDetail, services: [CheckDetail], fetchedAt: Date = .now) {
        self.name = name
        self.host = host
        self.services = services
        self.fetchedAt = fetchedAt
    }
}
