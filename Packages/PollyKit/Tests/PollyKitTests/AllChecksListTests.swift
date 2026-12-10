import Foundation
import Testing
@testable import PollyKit

@MainActor
@Suite struct AllChecksListTests {
    let nagios = NagiosServer(name: "monitor", baseURL: URL(string: "https://monitor.example.com")!, username: "")
    let site = NagiosServer(name: "site", baseURL: URL(string: "https://www.example.com")!, username: "", kind: .url)

    private func status(_ problems: [ServiceProblem] = []) -> MonitorModel.ServerState {
        .ok(ServerStatus(hosts: HostCounts(up: 3), services: ServiceCounts(ok: 6), problems: problems,
                         fetchedAt: Date(timeIntervalSince1970: 1000)))
    }

    private var hosts: [HostDetail] {
        [
            HostDetail(name: "web1", host: CheckDetail(name: "", state: .up), services: [
                CheckDetail(name: "SSH", state: .ok), CheckDetail(name: "Disk /", state: .ok),
                CheckDetail(name: "Load", state: .warning, output: "load 6.1"), CheckDetail(name: "HTTP", state: .critical),
            ]),
            HostDetail(name: "db1", host: CheckDetail(name: "", state: .down), services: [
                CheckDetail(name: "PING", state: .critical), CheckDetail(name: "Disk /var", state: .ok),
            ]),
            HostDetail(name: "app1", host: CheckDetail(name: "", state: .up), services: [
                CheckDetail(name: "Disk /", state: .ok), CheckDetail(name: "Queue", state: .pending),
            ]),
        ]
    }

    @Test func hostsRunAlphabeticallyWithTheirWorstChecksFirst() throws {
        let list = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)])
        let section = try #require(list.sections.first)
        #expect(section.server == nagios)
        #expect(section.hosts.map(\.name) == ["app1", "db1", "web1"])
        let web1 = section.hosts[2]
        #expect(web1.rows.map(\.entry.problem.service) == ["HTTP", "Load", "Disk /", "SSH"])
        #expect(web1.worst == .critical)
        #expect(web1.summary == "1 critical · 1 warning · 2 OK")
        #expect(section.hosts[0].summary == "1 OK · 1 pending")
        #expect(section.hosts[0].worst == .ok)
        // A host that is down is critical, whatever its services say.
        #expect(section.hosts[1].summary == "Host down · 1 critical · 1 OK")
        #expect(section.hosts[1].worst == .critical)
        #expect(list.checkCount == 8)
    }

    @Test func checksOpenAsEntriesWithTheSameIDAsTheirProblem() throws {
        let list = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)])
        let web1 = try #require(list.sections.first?.hosts.last)
        let http = web1.rows[0].entry
        #expect(http.id == ProblemEntry(server: nagios, problem: ServiceProblem(host: "web1", service: "HTTP", severity: .critical)).id)
        #expect(http.problem.severity == .critical)
        let ssh = web1.rows[3].entry.problem
        #expect(ssh.severity == .ok)
        #expect(ssh.service == "SSH")
        #expect(list.entries.map(\.problem.service).prefix(4) == ["Disk /", "Queue", "PING", "Disk /var"])
    }

    @Test func selectableRowsAreTheHostsWithTheChecksOfOpenHosts() throws {
        let list = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)])
        let db1 = try #require(list.sections.first?.hosts[1])
        // A host is selectable as itself: a host check, so rechecking it rechecks the host.
        #expect(db1.entry.problem.host == "db1")
        #expect(db1.entry.problem.service.isEmpty)
        #expect(db1.entry.server == nagios)
        #expect(db1.entry.id != db1.rows[0].entry.id)
        let rows = list.visibleRows { $0.name == "db1" }
        #expect(rows.map { "\($0.problem.host)/\($0.problem.service)" } == ["app1/", "db1/", "db1/PING", "db1/Disk /var", "web1/"])
    }

    @Test func searchMatchesHostsAndChecks() {
        let all = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)], query: "WEB")
        #expect(all.sections.first?.hosts.map(\.name) == ["web1"])
        #expect(all.sections.first?.hosts.first?.rows.count == 4)
        let disks = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)], query: "disk")
        #expect(disks.sections.first?.hosts.map(\.name) == ["app1", "db1", "web1"])
        #expect(disks.entries.map(\.problem.service) == ["Disk /", "Disk /var", "Disk /"])
        // The summary still describes the whole host.
        #expect(disks.sections.first?.hosts.last?.summary == "1 critical · 1 warning · 2 OK")
        let none = AllChecksList(servers: [nagios], states: [nagios.id: status()], allHosts: [nagios.id: .ok(hosts)], query: "nothing")
        #expect(none.sections.isEmpty)
    }

    @Test func ignoredHostsStayHidden() {
        var ignoring = nagios
        ignoring.ignoredHosts = ["web1"]
        let list = AllChecksList(servers: [ignoring], states: [ignoring.id: status()], allHosts: [ignoring.id: .ok(hosts)])
        #expect(list.sections.first?.hosts.map(\.name) == ["app1", "db1"])
    }

    /// A source that can't list its healthy checks shows what it reports: its problems.
    @Test func sourcesThatOnlyReportProblemsShowThem() {
        let problems = [ServiceProblem(host: "www.example.com", service: "HTTPS certificate", severity: .warning, output: "expires in 9 days")]
        let list = AllChecksList(servers: [nagios, site], states: [nagios.id: status(), site.id: status(problems)],
                                 allHosts: [nagios.id: .loading, site.id: .problemsOnly])
        #expect(list.sections.map(\.server) == [nagios, site])
        #expect(list.sections[0].isLoading)
        #expect(list.sections[0].hosts.isEmpty)
        #expect(list.sections[1].hosts.map(\.name) == ["www.example.com"])
        #expect(list.sections[1].hosts[0].rows.map(\.entry.problem.output) == ["expires in 9 days"])
        #expect(list.sections[1].hosts[0].summary == "1 warning")
    }

    @Test func failuresDisabledAndPausedSources() {
        var paused = site
        paused.pausedSince = Date(timeIntervalSince1970: 0)
        var disabled = NagiosServer(name: "off", baseURL: URL(string: "https://off.example.com")!, username: "")
        disabled.enabled = false
        let list = AllChecksList(servers: [nagios, paused, disabled], states: [nagios.id: status()],
                                 allHosts: [nagios.id: .failed("HTTP 500")])
        #expect(list.sections.map(\.server.name) == ["monitor"])
        #expect(list.sections[0].error == "HTTP 500")
        // Without an answer from the source itself there is nothing to list yet.
        let unanswered = AllChecksList(servers: [nagios], states: [nagios.id: .failed("refused")], allHosts: [nagios.id: .ok(hosts)])
        #expect(unanswered.sections.first?.error == "refused")
        #expect(unanswered.sections.first?.hosts.isEmpty == true)
    }
}

@MainActor
@Suite struct OverviewFilterTests {
    let nagios = NagiosServer(name: "monitor", baseURL: URL(string: "https://monitor.example.com")!, username: "")

    @Test func problemsAndSeverityFilters() {
        let problems = [ServiceProblem(host: "a", service: "x", severity: .warning),
                        ServiceProblem(host: "b", service: "y", severity: .critical),
                        ServiceProblem(host: "c", service: "z", severity: .unknown)]
        let summary = MonitorSummary(servers: [nagios], states: [nagios.id: .ok(ServerStatus(
            hosts: HostCounts(up: 3), services: ServiceCounts(ok: 7, warning: 1, critical: 1, unknown: 1), problems: problems,
            fetchedAt: .now))])
        #expect(summary.groups(for: .problems).map(\.severity) == [.critical, .warning, .unknown])
        #expect(summary.groups(for: .severity(.warning)).map(\.severity) == [.warning])
        #expect(summary.groups(for: .severity(.critical)).flatMap(\.entries).map(\.problem.host) == ["b"])
        #expect(summary.groups(for: .all).isEmpty)
        #expect(summary.checkCount == 10)
        #expect(OverviewFilter.problems.showsFilterBar(on: .problems))
        #expect(OverviewFilter.problems.showsFilterBar(on: .ok))
        #expect(!OverviewFilter.problems.showsFilterBar(on: .unreachable))
        #expect(!OverviewFilter.all.showsFilterBar(on: .empty))
        // A severity that is gone falls back to Problems; All stays.
        #expect(OverviewFilter.severity(.unknown).keeping(in: summary) == .severity(.unknown))
        let quiet = MonitorSummary(servers: [nagios], states: [nagios.id: .ok(ServerStatus(
            hosts: HostCounts(up: 3), services: ServiceCounts(ok: 7), problems: [], fetchedAt: .now))])
        #expect(OverviewFilter.severity(.unknown).keeping(in: quiet) == .problems)
        #expect(OverviewFilter.all.keeping(in: quiet) == .all)
    }
}
