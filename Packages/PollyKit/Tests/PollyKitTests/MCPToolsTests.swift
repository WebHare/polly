import Foundation
import Testing
@testable import PollyKit

@MainActor
struct MCPToolsTests {
    struct FakeBackend: MonitorBackend {
        var capabilities: BackendCapabilities = [.links, .hostDetails]
        var detail: HostDetail?
        func testConnection() async throws {}
        func fetchHostNames() async throws -> Set<String> { [] }
        func fetchStatus() async throws -> ServerStatus { throw BackendError("unused") }
        func checkURL(for problem: ServiceProblem) throws -> URL {
            URL(string: "https://mon.example.com/extinfo?host=\(problem.host)")!
        }
        func fetchHost(_ name: String) async throws -> HostDetail {
            guard let detail, detail.name == name else { throw BackendError("The host '\(name)' could not be found.") }
            return detail
        }
    }

    final class FakeSource: MCPStatusSource {
        var servers: [NagiosServer] = []
        var states: [UUID: MonitorModel.ServerState] = [:]
        var lastAttempts: [UUID: Date] = [:]
        var lastSuccesses: [UUID: Date] = [:]
        var problemFilter = ProblemFilter()
        var backends: [UUID: FakeBackend] = [:]
        var secrets: [String] = ["hunter2"]
        func backend(for server: NagiosServer) throws -> any MonitorBackend {
            guard let backend = backends[server.id] else { throw BackendError("no backend") }
            return backend
        }
        func mcpSecrets() -> [String] { secrets }
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let nagios = NagiosServer(name: "Prod", baseURL: URL(string: "https://mon.example.com")!, username: "u")
    let feed = NagiosServer(name: "Tickets", baseURL: URL(string: "https://portal.example.com/feed.json")!, username: "",
                            kind: .feed)

    func source() -> FakeSource {
        let source = FakeSource()
        var paused = NagiosServer(name: "Old", baseURL: URL(string: "https://old.example.com")!, username: "")
        paused.pausedSince = now
        var disabled = NagiosServer(name: "Off", baseURL: URL(string: "https://off.example.com")!, username: "")
        disabled.enabled = false
        let broken = NagiosServer(name: "Lab", baseURL: URL(string: "https://lab.example.com")!, username: "")
        source.servers = [nagios, feed, paused, disabled, broken]
        source.states[nagios.id] = .ok(ServerStatus(
            hosts: HostCounts(up: 9, down: 1), services: ServiceCounts(ok: 40, warning: 1, critical: 1),
            problems: [
                .host("db1", .down, since: now - 600, output: "PING CRITICAL"),
                ServiceProblem(host: "db1", service: "MySQL", severity: .critical, output: "down"),
                ServiceProblem(host: "web1", service: "HTTP", severity: .warning, since: now - 120,
                               output: "slow, password hunter2", longOutput: "line 2", acknowledged: true,
                               checkAttempt: CheckAttempt(hard: true, current: 3, max: 3)),
            ], fetchedAt: now - 30))
        source.states[broken.id] = .failed("Connection refused")
        source.lastSuccesses[nagios.id] = now - 30
        source.lastAttempts[nagios.id] = now - 30
        source.backends[nagios.id] = FakeBackend(detail: HostDetail(
            name: "web1", host: CheckDetail(name: "", state: .up, output: "PING OK"),
            services: [CheckDetail(name: "Disk", state: .ok, output: "70% used"),
                       CheckDetail(name: "HTTP", state: .warning, output: "slow")], fetchedAt: now))
        source.backends[feed.id] = FakeBackend(capabilities: [])
        return source
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:], source: FakeSource? = nil) async -> MCPToolResult {
        await MCPTools(source: source ?? self.source(), now: { [now] in now }).call(tool, arguments: arguments)
    }

    func value(_ result: MCPToolResult) throws -> JSONValue {
        guard case .success(let value) = result else { throw BackendError("tool failed: \(result)") }
        return value
    }

    @Test func offersFourReadOnlyTools() {
        let names = MCPTools(source: source()).tools.map(\.name)
        #expect(names == ["list_sources", "list_problems", "get_host", "get_check"])
    }

    @Test func listSourcesLeavesOutDisabledOnes() async throws {
        let sources = try value(await call("list_sources"))["sources"]
        guard case .array(let list) = sources else { Issue.record("no list"); return }
        #expect(list.map { $0["name"]?.string } == ["Prod", "Tickets", "Old", "Lab"])
        #expect(list.map { $0["state"]?.string } == ["ok", "checking", "paused", "unreachable"])
        #expect(list[0]["type"] == "nagios")
        #expect(list[0]["hostsDown"] == 1)
        // The services on a host that is down are left out, as in the overview.
        #expect(list[0]["problems"] == 2)
        #expect(list[0]["servicesCritical"] == 0)
        #expect(list[0]["services"] == 42)
        #expect(list[0]["supportsGetHost"] == true)
        #expect(list[0]["lastSuccess"] == JSONValue(now - 30))
        #expect(list[3]["error"] == "Connection refused")
        #expect(list[0]["url"] == nil)
    }

    @Test func listProblemsFollowsTheOverview() async throws {
        let result = try value(await call("list_problems"))
        guard case .array(let problems) = result["problems"] else { Issue.record("no list"); return }
        // The services of a host that is down are left out, as in the overview.
        #expect(problems.map { $0["host"]?.string } == ["db1", "web1"])
        #expect(problems[0]["check"] == "Host down")
        #expect(problems[0]["service"] == .null)
        #expect(problems[0]["state"] == "down")
        #expect(problems[0]["ageSeconds"] == 600)
        #expect(problems[1]["severity"] == "warning")
        #expect(problems[1]["acknowledged"] == true)
        #expect(problems[1]["checkAttempt"] == "HARD 3/3")
        #expect(problems[1]["source"] == "Prod")
        #expect(result["unreachableSources"]?[0]?["name"] == "Lab")
        #expect(result["notCheckedYet"]?[0] == "Tickets")
    }

    @Test func listProblemsCanShowServicesOnDownHosts() async throws {
        let source = source()
        source.problemFilter.hideServicesOnDownHosts = false
        let result = try value(await call("list_problems", source: source))
        guard case .array(let problems) = result["problems"] else { Issue.record("no list"); return }
        #expect(problems.count == 3)
    }

    @Test func listProblemsFollowsTheDowntimeFilter() async throws {
        let source = source()
        guard case .ok(var status) = source.states[nagios.id] else { Issue.record("no status"); return }
        status.problems.append(ServiceProblem(host: "web2", service: "Disk", severity: .warning, downtimeDepth: 1))
        source.states[nagios.id] = .ok(status)
        guard case .array(let hidden) = try value(await call("list_problems", source: source))["problems"] else {
            Issue.record("no list"); return
        }
        source.problemFilter.hideInDowntime = false
        guard case .array(let shown) = try value(await call("list_problems", source: source))["problems"] else {
            Issue.record("no list"); return
        }
        #expect(shown.count == hidden.count + 1)
    }

    @Test func passwordsAreRedacted() async throws {
        let text = String(decoding: try value(await call("list_problems")).encoded(), as: UTF8.self)
        #expect(!text.contains("hunter2"))
        #expect(text.contains("slow, password [redacted]"))
    }

    @Test func linksAreDroppedRatherThanMangled() {
        let value: JSONValue = ["output": "pw nagios", "links": [
            "page": "https://mon.example.com/nagios/cgi-bin/extinfo.cgi",
            "related": "https://runbook.example.com/?src=nagios",
            "item": "https://portal.example.com/1",
        ]]
        guard case .success(let result) = MCPTools.redact(.success(value), secrets: ["nagios"]) else {
            Issue.record("failed"); return
        }
        #expect(result["output"] == "pw [redacted]")
        #expect(result["links"]?["page"] == "https://mon.example.com/nagios/cgi-bin/extinfo.cgi")
        #expect(result["links"]?["related"] == nil)
        #expect(result["links"]?["item"] == "https://portal.example.com/1")
    }

    @Test func sourceByNameOrID() async throws {
        let byName = try value(await call("list_problems", ["source": "prod"]))
        guard case .array(let problems) = byName["problems"] else { Issue.record("no list"); return }
        #expect(problems.count == 2)
        let byID = try value(await call("list_problems", ["source": .string(feed.id.uuidString)]))
        #expect(byID["problems"] == [])
        guard case .failure(let message) = await call("list_problems", ["source": "nope"]) else {
            Issue.record("found a source"); return
        }
        #expect(message.contains("Prod"))
    }

    @Test func sameNameTwiceIsAnError() async {
        let source = source()
        source.servers.append(NagiosServer(name: "Prod", baseURL: URL(string: "https://prod2.example.com")!, username: ""))
        guard case .failure(let message) = await call("get_host", ["source": "Prod", "host": "web1"], source: source) else {
            Issue.record("picked one"); return
        }
        #expect(message.contains(nagios.id.uuidString))
    }

    @Test func getHostListsEveryCheck() async throws {
        let result = try value(await call("get_host", ["source": "Prod", "host": "web1"]))
        #expect(result["host"] == "web1")
        #expect(result["state"] == "up")
        #expect(result["services"]?[0]?["name"] == "Disk")
        #expect(result["services"]?[0]?["state"] == "ok")
        #expect(result["services"]?[1]?["state"] == "warning")
    }

    @Test func getHostNeedsAHostAndASupportingSource() async {
        guard case .failure(let missing) = await call("get_host", ["source": "Prod"]) else { Issue.record("no error"); return }
        #expect(missing.contains("host"))
        guard case .failure(let feedError) = await call("get_host", ["source": "Tickets", "host": "x"]) else {
            Issue.record("no error"); return
        }
        #expect(feedError.contains("Feed"))
        guard case .failure(let unknown) = await call("get_host", ["source": "Prod", "host": "nope"]) else {
            Issue.record("no error"); return
        }
        #expect(unknown.contains("could not be found"))
    }

    @Test func getCheckFromTheCurrentProblems() async throws {
        let result = try value(await call("get_check", ["source": "Prod", "host": "web1", "service": "HTTP"]))
        #expect(result["state"] == "warning")
        #expect(result["output"] == "slow, password [redacted]")
        #expect(result["longOutput"] == "line 2")
        #expect(result["links"]?["page"] == "https://mon.example.com/extinfo?host=web1")
        let host = try value(await call("get_check", ["source": "Prod", "host": "db1"]))
        #expect(host["state"] == "down")
        #expect(host["service"] == .null)
    }

    @Test func getCheckOfAHealthyServiceAsksTheSource() async throws {
        let result = try value(await call("get_check", ["source": "Prod", "host": "web1", "service": "Disk"]))
        #expect(result["state"] == "ok")
        #expect(result["output"] == "70% used")
        guard case .failure(let message) = await call("get_check", ["source": "Prod", "host": "web1", "service": "Nope"]) else {
            Issue.record("no error"); return
        }
        #expect(message.contains("Nope"))
    }

    @Test func unknownToolFails() async {
        #expect(await call("delete_everything") == .failure("Unknown tool: delete_everything"))
    }
}
