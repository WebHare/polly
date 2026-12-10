import Foundation
import Testing
@testable import PollyKit

@Suite struct ProblemCopyTests {
    let server = NagiosServer(name: "monitor", baseURL: URL(string: "https://monitor.example.com")!, username: "")
    let utc = TimeZone(identifier: "UTC")!

    private func entry(_ problem: ServiceProblem) -> ProblemEntry { ProblemEntry(server: server, problem: problem) }

    @Test func severalRowsGoOnSeparateLines() {
        let rows = [entry(ServiceProblem(host: "web1", service: "HTTP", severity: .critical, output: "503")),
                    entry(ServiceProblem(host: "web2", service: "Disk", severity: .warning)),
                    entry(ServiceProblem(host: "db1", service: "Load", severity: .warning, output: "load 6"))]
        #expect(rows.copyName == "web1/HTTP\nweb2/Disk\ndb1/Load")
        // Rows without output have nothing to add.
        #expect(rows.copyMessage == "503\nload 6")
        #expect(rows.prefix(2).copyMessage == "503")
        #expect(Array(rows[1...1]).copyMessage.isEmpty)
        // The details of each row are several lines; an empty line separates the rows.
        #expect(rows.copyDetails(timeZone: utc) == rows.map { $0.copyDetails(checkURL: $0.pageURL, timeZone: utc) }
            .joined(separator: "\n\n"))
    }

    @Test func nameIsHostAndService() {
        #expect(entry(ServiceProblem(host: "web1", service: "HTTP", severity: .critical)).copyName == "web1/HTTP")
        #expect(entry(.host("web1", .down)).copyName == "web1")
        #expect(entry(ServiceProblem(host: "", service: "Ticket 12", severity: .warning)).copyName == "Ticket 12")
    }

    @Test func messageIsTheFullOutput() {
        let problem = ServiceProblem(host: "web1", service: "HTTP", severity: .critical,
                                     output: "HTTP CRITICAL - 503", longOutput: "line 2\nline 3")
        #expect(entry(problem).copyMessage == "HTTP CRITICAL - 503\nline 2\nline 3")
        #expect(entry(ServiceProblem(host: "a", service: "b", severity: .warning, output: "only")).copyMessage == "only")
        #expect(entry(ServiceProblem(host: "a", service: "b", severity: .warning, longOutput: "long")).copyMessage == "long")
    }

    @Test func messageOfAHostWithoutOutputSaysWhatIsWrong() {
        #expect(entry(.host("web1", .unreachable)).copyMessage == "Host unreachable")
    }

    @Test func detailsHoldEverythingKnown() {
        let problem = ServiceProblem(host: "web1", service: "HTTP", severity: .critical,
                                     since: Date(timeIntervalSince1970: 1_700_000_000),
                                     output: "HTTP CRITICAL - 503", longOutput: "line 2",
                                     lastCheck: Date(timeIntervalSince1970: 1_700_000_600), acknowledged: true,
                                     downtimeDepth: 1, checkAttempt: CheckAttempt(hard: true, current: 3, max: 3),
                                     nextCheck: Date(timeIntervalSince1970: 1_700_000_900),
                                     fields: [ProblemField(label: "Owner", value: "ops")])
        let details = entry(problem).copyDetails(checkURL: URL(string: "https://monitor.example.com/x"), timeZone: utc)
        #expect(details == """
            web1/HTTP
            State: CRITICAL · HARD 3/3 · acknowledged · in downtime
            Source: monitor
            Since: 2023-11-14 22:13:20 +00:00
            Last check: 2023-11-14 22:23:20 +00:00
            Next check: 2023-11-14 22:28:20 +00:00
            Owner: ops
            Link: https://monitor.example.com/x

            HTTP CRITICAL - 503
            line 2
            """)
    }

    @Test func detailsLeaveOutWhatIsUnknown() {
        let details = entry(.host("web1", .down)).copyDetails(checkURL: nil, timeZone: utc)
        #expect(details == """
            web1
            State: DOWN
            Source: monitor

            Host down
            """)
    }

    @Test func detailsOfAFeedItemHaveItsDueDateAndOwnLink() {
        let problem = ServiceProblem(host: "Support", service: "Ticket 12", severity: .warning, output: "Waiting",
                                     itemID: "12", due: Date(timeIntervalSince1970: 1_700_000_000),
                                     link: URL(string: "https://tickets.example.com/12"))
        let details = entry(problem).copyDetails(checkURL: nil, timeZone: utc)
        #expect(details == """
            Support/Ticket 12
            State: WARNING
            Source: monitor
            Due: 2023-11-14 22:13:20 +00:00
            Link: https://tickets.example.com/12

            Waiting
            """)
    }

    @Test func detailsLinkToTheCheckInNagios() {
        let details = entry(ServiceProblem(host: "web1", service: "HTTP", severity: .warning, output: "x")).copyDetails
        #expect(details.contains("Link: https://monitor.example.com/"))
        #expect(details.contains("extinfo.cgi"))
    }

    @Test func detailsNeverShowCredentialsInALink() {
        let details = entry(ServiceProblem(host: "a", service: "b", severity: .warning, output: "x"))
            .copyDetails(checkURL: URL(string: "https://user:secret@monitor.example.com/x"), timeZone: utc)
        #expect(!details.contains("secret"))
        #expect(!details.contains("Link:"))
    }
}
