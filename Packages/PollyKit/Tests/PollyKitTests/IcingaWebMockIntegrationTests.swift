/* node mock/nagios-mock.mjs --no-rotate &
   POLLY_MOCK_URL=http://localhost:8080 swift test --package-path Packages/PollyKit --filter MockIntegrationTests */
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

/// Runs the real Icinga Web client against the icingadb pages of `mock/nagios-mock.mjs` (under `/icingaweb2`). Nested in
/// `MockIntegrationTests` like the other mock suites, so they never change the shared mock at the same time.
extension MockIntegrationTests {
    @Suite struct IcingaWeb {
        private let base = URL(string: ProcessInfo.processInfo.environment["POLLY_MOCK_URL"] ?? "http://localhost:8080")!
        private let host = "web1.example.com"

        private func client(password: String = "nagios") -> IcingaWebClient {
            let server = NagiosServer(name: "Mock", baseURL: base.appending(path: "icingaweb2"), username: "nagiosadmin", kind: .icinga)
            return IcingaWebClient(server: server, password: password, session: URLSession(configuration: .ephemeral))
        }

        private func control(_ path: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: URL(string: path, relativeTo: base)!)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
        }

        @Test func connectionTestNeedsTheRightLogin() async throws {
            try await control("/mock/reset")
            try await client().testConnection()
            await #expect(throws: IcingaWebError.unauthorized) { try await client(password: "wrong").testConnection() }
            try await control("/mock/config?fault=redirect")
            await #expect(throws: IcingaWebError.redirect) { try await client().testConnection() }
            try await control("/mock/reset")
        }

        @Test func statusListsTheProblems() async throws {
            try await control("/mock/reset")
            var status = try await client().fetchStatus()
            #expect(status.problems.isEmpty)
            #expect(status.hosts == HostCounts(up: 6))
            #expect(status.services.ok == 23)
            #expect(status.notificationsEnabled == nil)

            try await control("/mock/set?host=\(host)&service=HTTP&status=critical")
            try await control("/mock/set?host=\(host)&service=Load&status=warning")
            try await control("/mock/sethost?host=db1.example.com&status=down")
            try await control("/mock/sethost?host=dns1.example.com&status=unreachable")
            status = try await client().fetchStatus()
            #expect(status.hosts == HostCounts(up: 4, down: 1, unreachable: 1))
            #expect(status.services.critical == 1 && status.services.warning == 1)
            let http = try #require(status.problems.first { $0.host == host && $0.service == "HTTP" })
            #expect(http.severity == .critical)
            #expect(http.output == "CRITICAL - service not responding")
            #expect(http.longOutput.contains("Response time"))
            #expect(http.since != nil && http.lastCheck != nil && http.checkAttempt != nil)
            #expect(status.problems.contains { $0.host == "db1.example.com" && $0.hostState == .down })
            #expect(status.problems.contains { $0.host == "dns1.example.com" && $0.hostState == .unreachable })
            try await control("/mock/reset")
        }

        @Test func hostNamesListEveryHost() async throws {
            try await control("/mock/reset")
            #expect(try await client().fetchHostNames() == ["backup.example.com", "db1.example.com", "dns1.example.com",
                                                             "mail.example.com", "web1.example.com", "web2.example.com"])
        }

        @Test func hostDetailListsEveryCheckOfTheHost() async throws {
            try await control("/mock/reset")
            try await control("/mock/set?host=\(host)&service=HTTP&status=critical")
            let detail = try await client().fetchHost(host)
            #expect(detail.name == host)
            #expect(detail.host.state == .up)
            #expect(detail.services.map(\.name) == ["Disk /", "HTTP", "HTTPS cert", "Load", "PING"])
            #expect(detail.services.contains { $0.name == "HTTP" && $0.state == .critical && !$0.longOutput.isEmpty })
            try await control("/mock/sethost?host=\(host)&status=down")
            #expect(try await client().fetchHost(host).host.state == .down)
            await #expect(throws: IcingaWebError.unknownHost("nope.example.com")) { try await client().fetchHost("nope.example.com") }
            try await control("/mock/reset")
        }

        @Test func allHostsListsEveryCheckOfEveryHost() async throws {
            try await control("/mock/reset")
            try await control("/mock/set?host=\(host)&service=HTTP&status=warning")
            let all = try await client().fetchAllHosts()
            #expect(all.map(\.name) == ["backup.example.com", "db1.example.com", "dns1.example.com", "mail.example.com",
                                         "web1.example.com", "web2.example.com"])
            let web1 = try #require(all.first { $0.name == host })
            #expect(web1.services.count == 5)
            #expect(web1.services.contains { $0.name == "HTTP" && $0.state == .warning })
            try await control("/mock/reset")
        }

        private func problem(_ service: String) async throws -> ServiceProblem? {
            try await client().fetchStatus().problems.first { $0.host == host && $0.service == service }
        }

        @Test func acknowledgeDowntimeAndRecheck() async throws {
            try await control("/mock/reset")
            try await control("/mock/set?host=\(host)&service=HTTP&status=critical")
            let target = try #require(try await problem("HTTP"))

            let acknowledge = try await client().prepareCommand(.acknowledge, for: target)
            try await acknowledge.submit(CommandInput(comment: "Investigating"))
            #expect(try await problem("HTTP")?.acknowledged == true)

            let downtime = try await client().prepareCommand(.downtime, for: target)
            var input = downtime.defaults
            input.comment = "Maintenance"
            try await downtime.submit(input)
            #expect(try await problem("HTTP")?.downtimeDepth == 1)

            let checked = try #require(try await problem("HTTP")?.lastCheck)
            try await Task.sleep(for: .milliseconds(20))
            try await client().recheck(target)
            #expect(try #require(try await problem("HTTP")?.lastCheck) > checked)
            try await control("/mock/reset")
        }

        /// Icinga answers an acknowledgement of a check that is OK with an error inside an HTTP 200.
        @Test func refusedCommandIsNoSuccess() async throws {
            try await control("/mock/reset")
            let ok = ServiceProblem(host: host, service: "PING", severity: .warning)
            let acknowledge = try await client().prepareCommand(.acknowledge, for: ok)
            await #expect(throws: BackendError.self) { try await acknowledge.submit(CommandInput(comment: "x")) }
            await #expect(throws: IcingaWebError.refused(404, "Service not found")) {
                try await client().recheck(ServiceProblem(host: host, service: "No such check", severity: .ok))
            }
        }

        @Test func hostDowntimeWithItsServicesAndAcknowledgement() async throws {
            try await control("/mock/reset")
            try await control("/mock/sethost?host=\(host)&status=down")
            let down = try #require(try await client().fetchStatus().problems.first { $0.isHost && $0.host == host })
            let downtime = try await client().prepareCommand(.downtime, for: down)
            #expect(downtime.options.contains(.alsoAcknowledge))
            var input = downtime.defaults
            input.comment = "Replacing disks"
            input.scope = .hostAndServices
            input.alsoAcknowledge = true
            try await downtime.submit(input)
            let detail = try await client().fetchHost(host)
            #expect(detail.host.downtimeDepth == 1 && detail.host.acknowledged)
            #expect(detail.services.allSatisfy { $0.downtimeDepth == 1 })
            try await control("/mock/reset")
        }

        @MainActor @Test func modelPollsAnIcingaWebSource() async throws {
            try await control("/mock/reset")
            try await control("/mock/set?host=\(host)&service=HTTP&status=critical")
            let settings = try SettingsFile.parse("""
                passwordStorage: file
                sources:
                  - url: \(base.appending(path: "icingaweb2"))
                    type: icinga
                    username: nagiosadmin
                    password: nagios
                """)
            let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore(), initial: settings)
            let monitor = MonitorModel(store: store)
            await monitor.refreshAll()
            #expect(monitor.summary.count(.critical) == 1)
            try await control("/mock/reset")
        }
    }
}
