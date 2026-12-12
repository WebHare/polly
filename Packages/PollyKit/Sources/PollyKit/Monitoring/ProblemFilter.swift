import Foundation

/// Which problems the user wants left out of the overview, the counts, the menu bar, MCP and the public status.
/// **All** still lists everything.
public struct ProblemFilter: Equatable, Sendable {
    /// A host that is down stands for everything on it, so its services are left out.
    public var hideServicesOnDownHosts: Bool
    /// Scheduled maintenance is not news.
    public var hideInDowntime: Bool
    /// Someone is already on it.
    public var hideAcknowledged: Bool
    /// Wait until the last retry confirms a problem.
    public var hideSoftStates: Bool

    public init(hideServicesOnDownHosts: Bool = true, hideInDowntime: Bool = true, hideAcknowledged: Bool = false,
                hideSoftStates: Bool = false) {
        self.hideServicesOnDownHosts = hideServicesOnDownHosts
        self.hideInDowntime = hideInDowntime
        self.hideAcknowledged = hideAcknowledged
        self.hideSoftStates = hideSoftStates
    }

    /// The problems to show, in their original order.
    public func apply(_ problems: [ServiceProblem]) -> [ServiceProblem] {
        let shown = hideServicesOnDownHosts ? problems.hidingServicesOnDownHosts : problems
        return shown.filter { !hides($0) }
    }

    /// Whether the problem itself is hidden, apart from hiding the services on a down host.
    func hides(_ problem: ServiceProblem) -> Bool {
        (hideInDowntime && problem.downtimeDepth > 0)
            || (hideAcknowledged && problem.acknowledged)
            || (hideSoftStates && problem.isSoft)
    }
}

public extension ServerStatus {
    /// The status with the problems the filter hides taken out of its list and its problem counts, so the numbers
    /// agree with what the overview lists. A hidden problem counts as up or OK instead, so the totals of hosts and
    /// services stay as the source reports them.
    func applying(_ filter: ProblemFilter) -> ServerStatus {
        let shown = Set(filter.apply(problems).map(\.id))
        var result = self
        func move(_ count: WritableKeyPath<ServerStatus, Int>, to fine: WritableKeyPath<ServerStatus, Int>) {
            guard result[keyPath: count] > 0 else { return }
            result[keyPath: count] -= 1
            result[keyPath: fine] += 1
        }
        for problem in problems where !shown.contains(problem.id) {
            switch (problem.hostState, problem.severity) {
            case (.down?, _): move(\.hosts.down, to: \.hosts.up)
            case (.unreachable?, _): move(\.hosts.unreachable, to: \.hosts.up)
            case (nil, .critical): move(\.services.critical, to: \.services.ok)
            case (nil, .warning): move(\.services.warning, to: \.services.ok)
            case (nil, .unknown): move(\.services.unknown, to: \.services.ok)
            case (nil, .ok): break
            }
        }
        result.problems = problems.filter { shown.contains($0.id) }
        return result
    }
}

public extension ServiceProblem {
    /// Still retrying: not confirmed yet. A problem without a retry state (such as a feed item) is confirmed.
    var isSoft: Bool { checkAttempt?.hard == false }
}
