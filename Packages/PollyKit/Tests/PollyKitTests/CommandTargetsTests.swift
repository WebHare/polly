import Foundation
import Testing
@testable import PollyKit

/// Acknowledge and downtime from the context menu, for one row or several selected rows.
struct CommandTargetsTests {
    let nagios = NagiosServer(name: "Prod", baseURL: URL(string: "https://nagios.example.com")!, username: "")
    let other = NagiosServer(name: "Lab", baseURL: URL(string: "https://lab.example.com")!, username: "")
    let feed = NagiosServer(name: "Portal", baseURL: URL(string: "https://portal.example.com/feed.json")!, username: "",
                            kind: .feed)

    private func entry(_ host: String, _ service: String, _ severity: Severity = .critical, acknowledged: Bool = false,
                       on server: NagiosServer? = nil) -> ProblemEntry {
        ProblemEntry(server: server ?? nagios,
                     problem: ServiceProblem(host: host, service: service, severity: severity, acknowledged: acknowledged))
    }

    @Test func onlyProblemsThatAreNotAcknowledgedCanBeAcknowledged() {
        #expect(ServiceProblem(host: "web1", service: "HTTP", severity: .warning).canAcknowledge)
        #expect(!ServiceProblem(host: "web1", service: "HTTP", severity: .warning, acknowledged: true).canAcknowledge)
        #expect(!ServiceProblem(host: "web1", service: "HTTP", severity: .ok).canAcknowledge)
        #expect(ServiceProblem(host: "web1", service: "", severity: .critical, hostState: .down).canAcknowledge)
        // A host row in All that is up, but has a failing service: its host check has nothing to acknowledge.
        #expect(!ServiceProblem(host: "web1", service: "", severity: .critical).canAcknowledge)
    }

    @Test func oneRowKeepsThePlainTitles() {
        let targets = CommandTargets(.acknowledge, selection: [entry("web1", "HTTP")])
        #expect(targets.menuTitle == "Acknowledge…")
        #expect(targets.isEnabled)
        #expect(CommandTargets(.downtime, selection: [entry("web1", "HTTP")]).menuTitle == "Schedule downtime…")
        #expect(!CommandTargets(.acknowledge, selection: [entry("web1", "HTTP", acknowledged: true)]).isEnabled)
        #expect(CommandTargets(.downtime, selection: [entry("web1", "HTTP", acknowledged: true)]).isEnabled)
    }

    @Test func severalRowsCountWhatTheCommandAppliesTo() {
        let selection = [entry("web1", "HTTP"), entry("web1", "Disk", acknowledged: true), entry("web2", "HTTP", .ok),
                         entry("web2", "Load", .warning)]
        let acknowledge = CommandTargets(.acknowledge, selection: selection)
        #expect(acknowledge.entries.map(\.copyName) == ["web1/HTTP", "web2/Load"])
        #expect(acknowledge.menuTitle == "Acknowledge 2…")
        #expect(acknowledge.isEnabled)
        let downtime = CommandTargets(.downtime, selection: selection)
        #expect(downtime.entries.count == 4)
        #expect(downtime.menuTitle == "Schedule downtime for 4…")
        #expect(downtime.isEnabled)
    }

    @Test func nothingToAcknowledgeDisablesIt() {
        let targets = CommandTargets(.acknowledge, selection: [entry("web1", "HTTP", acknowledged: true), entry("web2", "HTTP", .ok)])
        #expect(targets.entries.isEmpty)
        #expect(targets.menuTitle == "Acknowledge…")
        #expect(!targets.isEnabled)
    }

    @Test func sourcesWithoutCommandsAreLeftOut() {
        let selection = [entry("web1", "HTTP"), entry("Orders", "Invoice", on: feed)]
        #expect(CommandTargets(.acknowledge, selection: selection).menuTitle == "Acknowledge 1…")
        #expect(!CommandTargets(.downtime, selection: [entry("Orders", "Invoice", on: feed)]).isEnabled)
        #expect(!CommandTargets(.downtime, selection: [entry("Orders", "Invoice", on: feed)]).isOffered)
        #expect(CommandTargets(.downtime, selection: selection).isOffered)
    }

    /// Downtime times are in the server's own notation and time zone, which may differ per source.
    @Test func downtimeIsOneSourceAtATime() {
        let selection = [entry("web1", "HTTP"), entry("lab1", "HTTP", on: other)]
        let downtime = CommandTargets(.downtime, selection: selection)
        #expect(!downtime.isEnabled)
        #expect(downtime.menuTitle == "Schedule downtime… (one source at a time)")
        let acknowledge = CommandTargets(.acknowledge, selection: selection)
        #expect(acknowledge.isEnabled)
        #expect(acknowledge.menuTitle == "Acknowledge 2…")
    }

    @Test func formLabelsNameTheTargets() {
        let one = FakeCommand(kind: .downtime, problems: [ServiceProblem(host: "web1", service: "HTTP", severity: .critical)])
        #expect(one.ownScopeLabel == "This service only")
        #expect(one.hostScopeLabel == "Host web1 and its services")
        #expect(one.targetSummary == nil)
        #expect(one.acknowledgedNote == nil)
        let host = FakeCommand(kind: .downtime, problems: [ServiceProblem(host: "web1", service: "", severity: .ok)])
        #expect(host.ownScopeLabel == "This host only")

        let sameHost = FakeCommand(kind: .downtime, problems: [ServiceProblem(host: "web1", service: "HTTP", severity: .critical),
                                                               ServiceProblem(host: "web1", service: "Disk", severity: .warning)])
        #expect(sameHost.ownScopeLabel == "Only these 2 checks")
        #expect(sameHost.hostScopeLabel == "Host web1 and its services")
        #expect(sameHost.targetSummary == "web1/HTTP and web1/Disk")

        let many = FakeCommand(kind: .acknowledge, problems: (1...7).map {
            ServiceProblem(host: "web\($0)", service: "HTTP", severity: .critical, acknowledged: $0 > 1)
        })
        #expect(many.hostScopeLabel == "Their 7 hosts and all their services")
        #expect(many.targetSummary == "web1/HTTP, web2/HTTP, web3/HTTP, web4/HTTP, web5/HTTP and 2 more")

        let acknowledged = FakeCommand(kind: .downtime, problems: [ServiceProblem(host: "web1", service: "HTTP", severity: .critical,
                                                                                  acknowledged: true)])
        #expect(acknowledged.acknowledgedNote == "The problem is already acknowledged.")
        let allAcknowledged = FakeCommand(kind: .downtime, problems: [
            ServiceProblem(host: "web1", service: "HTTP", severity: .critical, acknowledged: true),
            ServiceProblem(host: "web1", service: "Disk", severity: .ok),
        ])
        #expect(allAcknowledged.acknowledgedNote == "There is nothing to acknowledge.")
        #expect(many.acknowledgedNote == nil)
    }

    /// A host in the All list stands for its host check: when it is down that is a host problem, with the host
    /// check's own acknowledgement and downtime.
    @MainActor @Test func hostRowCarriesItsHostCheck() throws {
        let up = HostDetail(name: "web1", host: CheckDetail(name: "", state: .up),
                            services: [CheckDetail(name: "HTTP", state: .critical)])
        let down = HostDetail(name: "web2", host: CheckDetail(name: "", state: .down, acknowledged: true, downtimeDepth: 1),
                              services: [])
        let status = MonitorModel.ServerState.ok(ServerStatus(hosts: HostCounts(up: 1), services: ServiceCounts(ok: 0),
                                                              problems: [], fetchedAt: Date(timeIntervalSince1970: 1000)))
        let list = AllChecksList(servers: [nagios], states: [nagios.id: status], allHosts: [nagios.id: .ok([up, down])])
        let hosts = list.sections.flatMap(\.hosts)
        let web1 = try #require(hosts.first { $0.name == "web1" }).entry.problem
        #expect(!web1.isHost)
        #expect(!web1.canAcknowledge)
        let web2 = try #require(hosts.first { $0.name == "web2" }).entry.problem
        #expect(web2.hostState == .down)
        #expect(web2.acknowledged)
        #expect(web2.downtimeDepth == 1)
    }
}

private struct FakeCommand: PreparedCommand {
    var kind: CommandKind
    var problems: [ServiceProblem]
    var defaults = CommandInput()
    func validate(_ input: CommandInput) throws {}
    func submit(_ input: CommandInput) async throws {}
}
