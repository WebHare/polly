import Foundation

/// What the overview lists: the problems (the default), the problems of one severity, or every check.
public enum OverviewFilter: Hashable, Sendable {
    case problems
    case severity(Severity)
    case all

    /// The filter bar shows whenever something answered: with problems and when all is quiet, so All stays
    /// reachable. The empty, waiting and unreachable screens have their own buttons instead.
    public func showsFilterBar(on screen: MonitorSummary.Screen) -> Bool {
        screen == .problems || screen == .ok
    }

    /// The filter to use once the problems changed: a severity without problems left falls back to Problems.
    public func keeping(in summary: MonitorSummary) -> OverviewFilter {
        if case .severity(let severity) = self, summary.count(severity) == 0 { return .problems }
        return self
    }
}

public extension MonitorSummary {
    /// The problem groups the filter shows; none for All, which lists checks instead (`AllChecksList`).
    func groups(for filter: OverviewFilter) -> [Group] {
        switch filter {
        case .problems: groups
        case .severity(let severity): groups.filter { $0.severity == severity }
        case .all: []
        }
    }

    /// How many checks All lists: every service, and every item of a feed.
    var checkCount: Int { services + items }
}

/// What a source answered when asked for every check (`MonitorModel.allHosts`).
public enum AllHostsState: Equatable, Sendable {
    case loading
    case ok([HostDetail])
    case failed(String)
    /// The source can't list its healthy checks; All shows its problems.
    case problemsOnly
}

public extension CheckState {
    /// The severity this state counts as: a host that is down is critical, pending counts as OK.
    var severity: Severity {
        switch self {
        case .down, .unreachable, .critical: .critical
        case .warning: .warning
        case .unknown: .unknown
        case .up, .ok, .pending: .ok
        }
    }

    init(_ severity: Severity) {
        switch severity {
        case .ok: self = .ok
        case .warning: self = .warning
        case .critical: self = .critical
        case .unknown: self = .unknown
        }
    }
}

public extension ServiceProblem {
    /// A check from the full list as a problem, so it opens in the problem detail. It has the same `id` as the
    /// problem the status reports for it; `severity` is `.ok` for a healthy check.
    init(check: CheckDetail, host: String) {
        let hostState: HostState? = check.name.isEmpty ? (check.state == .down ? .down : check.state == .unreachable ? .unreachable : nil) : nil
        self.init(host: host, service: check.name, severity: check.state.severity, since: check.since, output: check.output,
                  longOutput: check.longOutput, lastCheck: check.lastCheck, acknowledged: check.acknowledged,
                  downtimeDepth: check.downtimeDepth, checkAttempt: check.checkAttempt, nextCheck: check.nextCheck,
                  hostState: hostState, itemID: check.itemID, due: check.due, link: check.link, fields: check.fields)
    }
}

/// One host in the All list, with its checks worst first.
public struct HostChecks: Identifiable, Sendable {
    public struct Row: Identifiable, Sendable {
        public var entry: ProblemEntry
        public var state: CheckState
        public var id: String { entry.id }
    }

    public var server: NagiosServer
    public var name: String
    /// The host check itself; nil for a source that only reports problems.
    public var hostState: CheckState?
    /// The checks shown, after searching.
    public var rows: [Row]
    /// The worst state of the host and all its checks, also those a search leaves out.
    public var worst: Severity
    /// "Host down · 1 critical · 1 warning · 2 OK", about all its checks.
    public var summary: String
    /// Whether the host check itself is acknowledged or in downtime.
    public var hostAcknowledged = false
    public var hostDowntimeDepth = 0
    public var id: String { "\(server.id)/\(name)" }

    /// The host itself as a host check: what its context menu, its details and a recheck of the host work on. A host
    /// that is down or unreachable is a host problem, so acknowledging it acknowledges the host.
    public var entry: ProblemEntry {
        let state: HostState? = hostState == .down ? .down : hostState == .unreachable ? .unreachable : nil
        return ProblemEntry(server: server, problem: ServiceProblem(host: name, service: "", severity: worst,
                                                                    acknowledged: hostAcknowledged,
                                                                    downtimeDepth: hostDowntimeDepth, hostState: state))
    }
}

/// Every check of every source, per source and host, for the All filter. Hosts run A–Z, their checks worst first
/// and then A–Z. A search keeps the hosts whose name matches with all their checks, and of other hosts the checks
/// whose name matches.
public struct AllChecksList: Sendable {
    public struct Section: Identifiable, Sendable {
        public var server: NagiosServer
        public var hosts: [HostChecks]
        /// The checks are still being fetched.
        public var isLoading = false
        /// Why the checks can't be shown.
        public var error: String?
        public var id: UUID { server.id }
    }

    public private(set) var sections: [Section] = []

    @MainActor
    public init(servers: [NagiosServer], states: [UUID: MonitorModel.ServerState], allHosts: [UUID: AllHostsState],
                query: String = "") {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        for server in servers where server.isActive {
            var section = Section(server: server, hosts: [])
            switch states[server.id] {
            case .failed(let message):
                section.error = message
            case .loading, nil:
                section.isLoading = true
            case .ok(let status):
                switch allHosts[server.id] {
                case .ok(let details):
                    section.hosts = details.filter { !server.ignoredHosts.contains($0.name) }
                        .map { Self.host($0, server: server) }
                case .problemsOnly:
                    section.hosts = Self.hosts(problems: status.problems.filter { !server.ignoredHosts.contains($0.host) },
                                               server: server)
                case .failed(let message):
                    section.error = message
                case .loading, nil:
                    section.isLoading = true
                }
            }
            section.hosts.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if !query.isEmpty {
                section.hosts = section.hosts.compactMap { Self.search($0, for: query) }
                if section.hosts.isEmpty { continue }
            }
            sections.append(section)
        }
    }

    /// Every row in display order.
    public var entries: [ProblemEntry] { sections.flatMap { $0.hosts.flatMap { $0.rows.map(\.entry) } } }

    /// The rows the list shows, in order, for selecting them: each host, followed by its checks when it is open.
    public func visibleRows(open: (HostChecks) -> Bool) -> [ProblemEntry] {
        sections.flatMap { $0.hosts.flatMap { [$0.entry] + (open($0) ? $0.rows.map(\.entry) : []) } }
    }

    public var checkCount: Int { sections.reduce(0) { $0 + $1.hosts.reduce(0) { $0 + $1.rows.count } } }

    private static func host(_ detail: HostDetail, server: NagiosServer) -> HostChecks {
        let rows = detail.services.map { check in
            HostChecks.Row(entry: ProblemEntry(server: server, problem: ServiceProblem(check: check, host: detail.name)),
                           state: check.state)
        }
        var host = make(server: server, name: detail.name, hostState: detail.host.state, rows: rows)
        host.hostAcknowledged = detail.host.acknowledged
        host.hostDowntimeDepth = detail.host.downtimeDepth
        return host
    }

    /// The hosts of a source that only reports what is wrong: a host problem becomes the host's state.
    private static func hosts(problems: [ServiceProblem], server: NagiosServer) -> [HostChecks] {
        Dictionary(grouping: problems, by: \.host).map { name, problems in
            let hostProblem = problems.first(where: \.isHost)
            let hostState: CheckState? = hostProblem.map { $0.hostState == .down ? .down : .unreachable }
            let rows = problems.filter { !$0.isHost }.map {
                HostChecks.Row(entry: ProblemEntry(server: server, problem: $0), state: CheckState($0.severity))
            }
            var host = make(server: server, name: name, hostState: hostState, rows: rows)
            host.hostAcknowledged = hostProblem?.acknowledged ?? false
            host.hostDowntimeDepth = hostProblem?.downtimeDepth ?? 0
            return host
        }
    }

    private static func make(server: NagiosServer, name: String, hostState: CheckState?, rows: [HostChecks.Row]) -> HostChecks {
        let sorted = rows.sorted {
            ($0.state.severity, $1.entry.problem.service.lowercased()) > ($1.state.severity, $0.entry.problem.service.lowercased())
        }
        let worst = ([hostState?.severity ?? .ok] + rows.map(\.state.severity)).max() ?? .ok
        var parts: [String] = []
        if hostState == .down { parts.append("Host down") }
        if hostState == .unreachable { parts.append("Host unreachable") }
        let order: [(CheckState, String)] = [(.critical, "critical"), (.warning, "warning"), (.unknown, "unknown"),
                                             (.ok, "OK"), (.pending, "pending")]
        for (state, word) in order {
            let count = rows.filter { $0.state == state }.count
            if count > 0 { parts.append("\(count) \(word)") }
        }
        return HostChecks(server: server, name: name, hostState: hostState, rows: sorted, worst: worst,
                          summary: parts.isEmpty ? "No checks" : parts.joined(separator: " · "))
    }

    private static func search(_ host: HostChecks, for query: String) -> HostChecks? {
        if host.name.localizedCaseInsensitiveContains(query) { return host }
        var result = host
        result.rows = host.rows.filter { $0.entry.problem.service.localizedCaseInsensitiveContains(query) }
        return result.rows.isEmpty ? nil : result
    }
}
