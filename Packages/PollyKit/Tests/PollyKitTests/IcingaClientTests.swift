import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

struct IcingaClientTests {
    private let client = IcingaClient(baseURL: URL(string: "https://icinga.example.com:5665")!, username: "polly", password: "s3cret")

    private func objects(_ json: String) throws -> [IcingaCheckable] {
        try IcingaClient.objects(from: Data(json.utf8), statusCode: 200)
    }

    @Test func queriesObjectsWithAMethodOverrideAndBasicAuth() throws {
        let request = try client.objectsRequest(.services, filter: "service.host_name == host", variables: ["host": "web\"1"])
        #expect(request.url?.absoluteString == "https://icinga.example.com:5665/v1/objects/services")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-HTTP-Method-Override") == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic cG9sbHk6czNjcmV0")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        // A name goes in filter_vars, never into the filter text, so quotes in it can't change the filter.
        #expect(body["filter"] as? String == "service.host_name == host")
        #expect((body["filter_vars"] as? [String: String]) == ["host": "web\"1"])
        #expect((body["attrs"] as? [String])?.contains("last_check_result") == true)
        #expect((body["attrs"] as? [String])?.contains("host_name") == true)
    }

    /// Icinga refuses an attribute the type doesn't have per object, so a host is never asked for its host_name.
    @Test func asksHostsOnlyForHostAttributes() throws {
        let request = try client.objectsRequest(.hosts)
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        let attrs = try #require(body["attrs"] as? [String])
        #expect(!attrs.contains("host_name"))
        #expect(attrs.contains("last_reachable"))
    }

    /// Such a refusal comes as a result without attrs: an error, never an object that is silently missing.
    @Test func refusedAttributeIsAnError() {
        #expect(throws: IcingaClientError.apiError(400, "Invalid field specified: host_name")) {
            try IcingaClient.objects(from: Data("""
                {"results":[{"type":"Host","name":"web1","code":400,"status":"Invalid field specified: host_name"}]}
                """.utf8), statusCode: 200)
        }
    }

    @Test func decodesServiceProblems() throws {
        let checks = try objects("""
            {"results":[
              {"attrs":{"name":"HTTP","host_name":"web1","state":2.0,"state_type":1.0,"last_state_change":1731590000.5,
                        "last_check":1731590060.0,"next_check":1731590120.0,"check_attempt":1.0,"max_check_attempts":3.0,
                        "acknowledgement":1.0,"downtime_depth":2.0,"last_reachable":true,
                        "last_check_result":{"output":"HTTP CRITICAL - timeout\\nline 2\\nline 3 ","state":2.0}},
               "joins":{},"meta":{},"name":"web1!HTTP","type":"Service"},
              {"attrs":{"name":"Disk","host_name":"web1","state":1.0,"state_type":0.0,"last_state_change":0,"check_attempt":2.0,
                        "max_check_attempts":4.0,"acknowledgement":0.0,"downtime_depth":0.0,
                        "last_check_result":{"output":"DISK WARNING"}},"name":"web1!Disk","type":"Service"}
            ]}
            """)
        let problems = IcingaCheckable.serviceProblems(checks)
        #expect(problems.map(\.id) == ["web1/HTTP", "web1/Disk"])
        let http = problems[0]
        #expect(http.severity == .critical)
        #expect(http.output == "HTTP CRITICAL - timeout")
        #expect(http.longOutput == "line 2\nline 3")
        #expect(http.since == Date(timeIntervalSince1970: 1_731_590_000.5))
        #expect(http.lastCheck == Date(timeIntervalSince1970: 1_731_590_060))
        #expect(http.nextCheck == Date(timeIntervalSince1970: 1_731_590_120))
        #expect(http.acknowledged)
        #expect(http.downtimeDepth == 2)
        #expect(http.checkAttempt == CheckAttempt(hard: true, current: 1, max: 3))
        let disk = problems[1]
        #expect(disk.severity == .warning)
        #expect(disk.since == nil)
        #expect(!disk.acknowledged)
        #expect(disk.checkAttempt == CheckAttempt(hard: false, current: 2, max: 4))
    }

    /// Icinga gives a service that never ran state 3 (UNKNOWN) without a check result: that is pending, not a problem.
    @Test func uncheckedServiceIsNoProblem() throws {
        let checks = try objects("""
            {"results":[{"attrs":{"name":"New","host_name":"web1","state":3.0,"last_check_result":null},"name":"web1!New"},
                        {"attrs":{"name":"Old","host_name":"web1","state":3.0,"last_check_result":{"output":"UNKNOWN"}},"name":"web1!Old"}]}
            """)
        #expect(IcingaCheckable.serviceProblems(checks).map(\.service) == ["Old"])
        #expect(checks[0].check(named: "New").state == .pending)
        #expect(checks[1].check(named: "Old").state == .unknown)
    }

    /// Icinga has no UNREACHABLE state: a host that is DOWN while its parent is down too has last_reachable false.
    @Test func decodesHostProblems() throws {
        let checks = try objects("""
            {"results":[
              {"attrs":{"name":"db1","state":1.0,"last_reachable":false,"last_check_result":{"output":"PING CRITICAL"}},"name":"db1"},
              {"attrs":{"name":"app1","state":1.0,"last_reachable":true,"acknowledgement":2.0,
                        "last_check_result":{"output":"PING CRITICAL"}},"name":"app1"},
              {"attrs":{"name":"web1","state":0.0,"last_reachable":true,"last_check_result":{"output":"PING OK"}},"name":"web1"},
              {"attrs":{"name":"new1","state":1.0,"last_check_result":null},"name":"new1"}
            ]}
            """)
        let problems = IcingaCheckable.hostProblems(checks)
        #expect(problems.map(\.host) == ["app1", "db1"])
        #expect(problems.map(\.hostState) == [.down, .unreachable])
        #expect(problems[0].acknowledged)
        #expect(problems.allSatisfy { $0.severity == .critical })
        #expect(checks.map { $0.check(named: "").state } == [.unreachable, .down, .up, .pending])
    }

    @Test func combinesCountsWithTheProblems() throws {
        let cib: IcingaResults<IcingaStatusEntry<IcingaCIB>> = try IcingaClient.decode(data: Data("""
            {"results":[{"name":"CIB","perfdata":[],"status":{"num_hosts_up":5.0,"num_hosts_down":2.0,"num_hosts_pending":1.0,
             "num_hosts_unreachable":1.0,"num_services_ok":20.0,"num_services_warning":1.0,"num_services_critical":2.0,
             "num_services_unknown":4.0,"num_services_pending":3.0,"num_services_unreachable":4.0}}]}
            """.utf8), statusCode: 200)
        let hosts = [ServiceProblem.host("db1", .unreachable), .host("app1", .down)]
        let status = try IcingaClient.status(cib: try #require(cib.results.first?.status), hostProblems: hosts,
                                             serviceProblems: [], notificationsEnabled: false, fetchedAt: .now)
        // num_hosts_down also counts hosts that never ran, so down and unreachable come from the hosts themselves.
        #expect(status.hosts == HostCounts(up: 5, down: 1, unreachable: 1, pending: 1))
        // A service that never ran has state UNKNOWN, so num_services_unknown counts the pending ones too.
        #expect(status.services == ServiceCounts(ok: 20, warning: 1, critical: 2, unknown: 1, pending: 3))
        #expect(status.notificationsEnabled == false)
    }

    /// An installation without any host or service is what an API user may be shown that can't see anything.
    @Test func emptyInstallationIsAnError() throws {
        #expect(throws: IcingaClientError.empty) {
            try IcingaClient.status(cib: IcingaCIB(), hostProblems: [], serviceProblems: [], notificationsEnabled: nil, fetchedAt: .now)
        }
    }

    @Test func decodesTheNotificationSetting() throws {
        let app: IcingaResults<IcingaStatusEntry<IcingaApplicationStatus>> = try IcingaClient.decode(data: Data("""
            {"results":[{"name":"IcingaApplication","perfdata":[],"status":{"icingaapplication":{"app":
             {"enable_notifications":false,"node_name":"icinga","version":"r2.14.2-1"}}}}]}
            """.utf8), statusCode: 200)
        #expect(app.results.first?.status.icingaapplication.app.enableNotifications == false)
    }

    @Test func mapsErrors() {
        func decode(_ body: String, _ code: Int) throws {
            let _: IcingaResults<IcingaCheckable> = try IcingaClient.decode(data: Data(body.utf8), statusCode: code)
        }
        #expect(throws: IcingaClientError.unauthorized) {
            try decode(#"{"error":401,"status":"Unauthorized. Please check your user credentials."}"#, 401)
        }
        #expect(throws: IcingaClientError.forbidden("No permission to access this resource.")) {
            try decode(#"{"error":403,"status":"No permission to access this resource."}"#, 403)
        }
        // What Icinga answers a filter it can't evaluate.
        #expect(throws: IcingaClientError.apiError(404, "No objects found.")) { try decode(#"{"error":404,"status":"No objects found."}"#, 404) }
        #expect(throws: IcingaClientError.httpStatus(404)) { try decode("<html>Not Found</html>", 404) }
        #expect(throws: IcingaClientError.httpStatus(503)) { try decode("", 503) }
        #expect(throws: IcingaClientError.notIcinga) { try decode("<html>Icinga Web 2</html>", 200) }
        // An answer without results must never be read as "no problems".
        #expect(throws: IcingaClientError.notIcinga) { try decode(#"{"error":0}"#, 200) }
    }

    @Test func icingaURLsAreCutBackToTheAPI() throws {
        func parse(_ text: String) -> String? { ServerURLParser.parse(text, kind: .icingaAPI)?.baseURL.absoluteString }
        // Without a port the API's own port is meant: Icinga Web on 443 has no API.
        #expect(parse("icinga.example.com") == "https://icinga.example.com:5665")
        #expect(parse("https://polly:pw@icinga.example.com:5665/v1/objects/services?x=1") == "https://icinga.example.com:5665")
        #expect(parse("https://icinga.example.com/icingaweb2/dashboard#!/x") == "https://icinga.example.com:5665")
        // A port that was typed stays, as does a path before /v1 (the API behind a reverse proxy).
        #expect(parse("https://proxy.example.com:443/icinga-api/v1/status") == "https://proxy.example.com:443/icinga-api")
        #expect(parse("http://localhost:8089") == "http://localhost:8089")
        #expect(ServerURLParser.parse("https://polly:pw@icinga.example.com", kind: .icingaAPI)?.username == "polly")
        // The other kinds parse as before.
        #expect(ServerURLParser.parse("https://mon.example.com/nagios/cgi-bin/status.cgi", kind: .nagios)?.baseURL.absoluteString
                == "https://mon.example.com")
        #expect(ServerURLParser.parse("https://www.example.com/a?b", kind: .url)?.baseURL.absoluteString == "https://www.example.com/a?b")
    }

    @Test func icingaSourcesAreStoredWithTheirType() throws {
        let parsed = try SettingsFile.parse("sources:\n  - url: https://icinga.example.com:5665\n    type: icinga-api\n    username: polly\n")
        #expect(parsed.servers[0].server.kind == .icingaAPI)
        #expect(try parsed.servers[0].server.makeBackend(password: "x") is IcingaClient)
        #expect(SettingsFile.render(parsed).contains("    type: icinga-api\n"))
    }
}
