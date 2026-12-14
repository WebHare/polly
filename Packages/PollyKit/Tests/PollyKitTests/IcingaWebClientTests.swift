import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

struct IcingaWebClientTests {
    private let client = IcingaWebClient(baseURL: URL(string: "https://icinga.example.com/icingaweb2")!, username: "arnold",
                                         password: "s3cret")

    @Test func requestsJSONWithAFilterAndBasicAuth() throws {
        let request = try client.request("services", filter: [("host.name", "web&1 (x)")])
        #expect(request.url?.absoluteString == "https://icinga.example.com/icingaweb2/icingadb/services?host.name=web%261%20%28x%29")
        // Icinga Web only answers JSON to exactly this Accept header.
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic YXJub2xkOnMzY3JldA==")
        #expect(request.value(forHTTPHeaderField: "X-Requested-With") == nil)
        #expect(try client.request("tactical").url?.absoluteString == "https://icinga.example.com/icingaweb2/icingadb/tactical")
    }

    @Test func decodesServiceProblems() throws {
        let services = try IcingaWebClient.objects(from: Data("""
            [{"name":"http","display_name":"HTTP","max_check_attempts":3,"host_id":"ab",
              "host":{"name":"web1","display_name":"Web 1","state":{"soft_state":0}},
              "state":{"service_id":"cd","state_type":"hard","soft_state":2,"hard_state":2,"check_attempt":1,
                       "output":"HTTP CRITICAL - timeout","long_output":"line 2\\nline 3","is_problem":true,
                       "is_reachable":true,"is_acknowledged":true,"in_downtime":false,
                       "last_update":"2026-12-14T09:31:05.123+00:00","last_state_change":"2026-12-14T08:00:00.000+00:00",
                       "next_check":"2026-12-14T09:32:05+00:00"}},
             {"name":"disk","max_check_attempts":"4","host":{"name":"web1"},
              "state":{"state_type":"soft","soft_state":"1","check_attempt":"2","output":null,"long_output":null,
                       "is_acknowledged":false,"in_downtime":true,"last_state_change":null}}]
            """.utf8), statusCode: 200)
        let problems = IcingaWebObject.serviceProblems(services)
        #expect(problems.map(\.id) == ["web1/http", "web1/disk"])
        let http = problems[0]
        #expect(http.severity == .critical)
        #expect(http.output == "HTTP CRITICAL - timeout")
        #expect(http.longOutput == "line 2\nline 3")
        #expect(http.since == ISO8601DateFormatter().date(from: "2026-12-14T08:00:00Z"))
        #expect(http.lastCheck.map { abs($0.timeIntervalSince1970 - 1_797_240_665.123) < 0.001 } == true)
        #expect(http.nextCheck == ISO8601DateFormatter().date(from: "2026-12-14T09:32:05Z"))
        #expect(http.acknowledged && http.downtimeDepth == 0)
        #expect(http.checkAttempt == CheckAttempt(hard: true, current: 1, max: 3))
        let disk = problems[1]
        #expect(disk.severity == .warning)
        #expect(disk.output.isEmpty && disk.since == nil)
        #expect(disk.downtimeDepth == 1)
        #expect(disk.checkAttempt == CheckAttempt(hard: false, current: 2, max: 4))
    }

    /// Icinga DB reports a check that never ran as state 99; that is pending, not a problem.
    @Test func pendingIsNoProblem() throws {
        let services = try IcingaWebClient.objects(from: Data("""
            [{"name":"new","host":{"name":"web1"},"state":{"soft_state":99,"is_problem":false}}]
            """.utf8), statusCode: 200)
        #expect(IcingaWebObject.serviceProblems(services).isEmpty)
        #expect(services[0].check(named: "new").state == .pending)
    }

    /// Icinga has no UNREACHABLE state: a host that is down while its parent is down too isn't reachable.
    @Test func decodesHostProblems() throws {
        let hosts = try IcingaWebClient.objects(from: Data("""
            [{"name":"db1","state":{"soft_state":1,"is_reachable":false,"output":"PING CRITICAL"}},
             {"name":"app1","state":{"soft_state":1,"is_reachable":true,"is_acknowledged":true}},
             {"name":"web1","state":{"soft_state":0,"is_reachable":true}},
             {"name":"new1","state":{"soft_state":99}}]
            """.utf8), statusCode: 200)
        let problems = IcingaWebObject.hostProblems(hosts)
        #expect(problems.map(\.host) == ["app1", "db1"])
        #expect(problems.map(\.hostState) == [.down, .unreachable])
        #expect(problems[0].acknowledged)
        #expect(hosts.map { $0.check(named: "").state } == [.unreachable, .down, .up, .pending])
    }

    @Test func countsComeFromTheTacticalOverview() throws {
        let tactical = try IcingaWebClient.tactical(from: Data("""
            [{"type":"host_state","hosts_up":"11","hosts_pending":1,"hosts_down_handled":0,"hosts_down_unhandled":2,
              "hosts_total":14,"services_ok":null},
             {"type":"service_state","hosts_up":null,"services_ok":"20","services_pending":3,
              "services_warning_handled":1,"services_warning_unhandled":"1","services_critical_handled":0,
              "services_critical_unhandled":2,"services_unknown_handled":0,"services_unknown_unhandled":1}]
            """.utf8), statusCode: 200)
        let hosts = [ServiceProblem.host("db1", .unreachable), .host("app1", .down)]
        let status = try IcingaWebClient.status(tactical: tactical, hostProblems: hosts, serviceProblems: [], fetchedAt: .now)
        // The overview doesn't tell down from unreachable, so those come from the hosts themselves.
        #expect(status.hosts == HostCounts(up: 11, down: 1, unreachable: 1, pending: 1))
        #expect(status.services == ServiceCounts(ok: 20, warning: 2, critical: 2, unknown: 1, pending: 3))
        // Icinga Web has no way to show the monitor's own notification setting.
        #expect(status.notificationsEnabled == nil)
    }

    /// What Icinga Web shows a login that may not see any host or service.
    @Test func emptyOverviewIsAnError() throws {
        let tactical = try IcingaWebClient.tactical(from: Data(#"[{"type":"host_state"},{"type":"service_state"}]"#.utf8),
                                                    statusCode: 200)
        #expect(throws: IcingaWebError.empty) {
            try IcingaWebClient.status(tactical: tactical, hostProblems: [], serviceProblems: [], fetchedAt: .now)
        }
    }

    @Test func mapsErrors() {
        func decode(_ body: String, _ code: Int) throws { _ = try IcingaWebClient.objects(from: Data(body.utf8), statusCode: code) }
        #expect(throws: IcingaWebError.unauthorized) { try decode("<html>401 Unauthorized</html>", 401) }
        #expect(throws: IcingaWebError.refused(403, "No permission to access this route")) {
            try decode(#"{"status":"error","message":"No permission to access this route"}"#, 403)
        }
        #expect(throws: IcingaWebError.httpStatus(404)) { try decode("<html>Not found</html>", 404) }
        // An HTML page, or a JSON array that broke off halfway (Icinga Web sends 200 before it reads the rows).
        #expect(throws: IcingaWebError.notIcingaWeb) { try decode("<!DOCTYPE html><html>Icinga Web 2 Login</html>", 200) }
        #expect(throws: IcingaWebError.notIcingaWeb) { try decode(#"[{"name":"web1","state":{"soft_state":0}},<br />Fatal error"#, 200) }
    }

    @Test func icingaWebSourcesAreStoredWithTheirType() throws {
        let parsed = try SettingsFile.parse("sources:\n  - url: https://icinga.example.com/icingaweb2\n    type: icinga\n    username: arnold\n")
        #expect(parsed.servers[0].server.kind == .icinga)
        #expect(try parsed.servers[0].server.makeBackend(password: "x") is IcingaWebClient)
        #expect(SettingsFile.render(parsed).contains("    type: icinga\n"))
    }
}

/// Links to Icinga Web and the commands, which Icinga Web takes as a POST with form fields (doc/09-Automation.md).
struct IcingaWebCommandTests {
    private let client = IcingaWebClient(baseURL: URL(string: "https://icinga.example.com/icingaweb2")!, username: "arnold",
                                         password: "s3cret")
    private let http = ServiceProblem(host: "web 1", service: "HTTP&S", severity: .critical)
    private let down = ServiceProblem.host("db1", .down)

    @Test func linksOpenTheDetailPages() throws {
        #expect(try client.checkURL(for: http).absoluteString
                == "https://icinga.example.com/icingaweb2/icingadb/service?name=HTTP%26S&host.name=web%201")
        #expect(try client.checkURL(for: down).absoluteString == "https://icinga.example.com/icingaweb2/icingadb/host?name=db1")
        // A host row of the All list, while the host is up.
        #expect(try client.checkURL(for: ServiceProblem(host: "web1", service: "", severity: .ok)).absoluteString
                == "https://icinga.example.com/icingaweb2/icingadb/host?name=web1")
        #expect(BackendKind.icinga.capabilities.isSuperset(of: [.links, .commands, .recheck, .hostDetails, .allChecks]))
        // Icinga Web has no API for the monitor's own notifications, and resolves action and notes links itself.
        #expect(!BackendKind.icinga.capabilities.contains(.monitorNotifications))
        #expect(!BackendKind.icinga.capabilities.contains(.relatedLinks))
    }

    @Test func commandRequestsPostFormFieldsToTheObjectsRoute() throws {
        let request = try client.commandRequest("acknowledge", for: http, fields: [("comment", "Looking"), ("notify", "n")])
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString
                == "https://icinga.example.com/icingaweb2/icingadb/service/acknowledge?name=HTTP%26S&host.name=web%201")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let type = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(type.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("Content-Disposition: form-data; name=\"comment\"\r\n\r\nLooking\r\n"))
        #expect(body.contains("name=\"notify\"\r\n\r\nn\r\n"))
        #expect(try client.commandRequest("check-now", for: down, fields: []).url?.absoluteString
                == "https://icinga.example.com/icingaweb2/icingadb/host/check-now?name=db1")
    }

    /// HTTP 200 alone isn't success: Icinga Web also answers 200 when Icinga refused the command.
    @Test func onlyAConfirmedCommandSucceeds() throws {
        func check(_ body: String, _ code: Int = 200) throws { try IcingaWebClient.validateCommand(data: Data(body.utf8), statusCode: code) }
        try check(#"{"status":"success","data":[{"type":"success","message":"Acknowledged problem successfully"}]}"#)
        #expect(throws: BackendError("Icinga refused the command: Command 'acknowledge-problem' failed")) {
            try check(#"{"status":"success","data":[{"type":"error","message":"Command 'acknowledge-problem' failed"}]}"#)
        }
        #expect(throws: BackendError("Icinga Web did not confirm the command.")) { try check(#"{"status":"success","data":[]}"#) }
        #expect(throws: BackendError("Icinga Web did not confirm the command.")) { try check("<html>Acknowledge</html>") }
        #expect(throws: BackendError("Icinga Web refused the form: comment: This field is required.")) {
            try check(#"{"status":"fail","data":{"comment":["This field is required."],"notify":[]}}"#, 422)
        }
        #expect(throws: IcingaWebError.refused(403, "No permission for icingadb/command/acknowledge-problem")) {
            try check(#"{"status":"error","message":"No permission for icingadb/command/acknowledge-problem"}"#, 403)
        }
        #expect(throws: IcingaWebError.unauthorized) { try check("", 401) }
    }

    @Test func downtimeTimesAreWallClockTimesWithPresets() async throws {
        let command = try await client.prepareCommand(.downtime, for: [http])
        let notation = /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/
        #expect(command.defaults.start.wholeMatch(of: notation) != nil)
        #expect(command.defaults.end.wholeMatch(of: notation) != nil)
        #expect(command.defaults.author == "arnold")
        #expect(command.options.contains(.authorIsLogin) && command.options.contains(.hostScope))
        #expect(command.end(for: .oneHour, from: "2026-12-14T10:15:00") == "2026-12-14T11:15:00")
        #expect(command.end(for: .untilTomorrowMorning, from: "2026-12-14T23:30:00") == "2026-12-15T09:00:00")
        #expect(command.end(for: .oneHour, from: "14-12-2026 10:15") == nil)
        #expect(throws: BackendError("Enter the start and end as 2026-12-14T10:15:00.")) {
            try command.validate(CommandInput(comment: "x", start: "tomorrow", end: "2026-12-14T11:15:00"))
        }
        #expect(throws: BackendError("The end must be after the start.")) {
            try command.validate(CommandInput(comment: "x", start: "2026-12-14T11:15:00", end: "2026-12-14T10:15:00"))
        }
        #expect(throws: BackendError("Enter a comment.")) {
            try command.validate(CommandInput(comment: " ", start: "2026-12-14T10:15:00", end: "2026-12-14T11:15:00"))
        }
    }
}
