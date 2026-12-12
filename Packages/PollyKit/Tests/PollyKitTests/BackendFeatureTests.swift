import Foundation
import Testing
@testable import PollyKit

struct BackendPlatformTests {
    @Test func nagiosBackendIsAvailable() throws {
        let server = NagiosServer(name: "Mock", baseURL: URL(string: "http://localhost")!, username: "")
        #expect(try server.makeBackend(password: nil) is NagiosClient)
    }

    /// The views ask the kind, so a context menu doesn't read the password; it must say what the backend says.
    @Test func kindKnowsWhatItsBackendSupports() throws {
        for kind in BackendKind.allCases {
            let server = NagiosServer(name: "x", baseURL: URL(string: "https://example.com/feed.json")!, username: "", kind: kind)
            guard let backend = try? server.makeBackend(password: nil) else { continue }
            #expect(backend.capabilities == kind.capabilities, "\(kind)")
        }
        #expect(BackendKind.nagios.capabilities.isSuperset(of: [.recheck, .allChecks]))
    }

    #if !canImport(Security)
    @MainActor @Test func unsupportedURLBackendFailsThroughEveryCaller() async throws {
        let server = NagiosServer(name: "Site", baseURL: URL(string: "https://example.com")!, username: "", kind: .url)
        let error = BackendError("URL monitoring is only supported on Apple platforms.")
        #expect(throws: error) { try server.makeBackend(password: nil) }

        let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore())
        try store.add(server, password: nil)
        let model = MonitorModel(store: store)
        #expect(throws: error) { try model.backend(for: server) }
        await model.refreshAll()
        #expect(model.states[server.id] == .failed(error.message))

        let form = ServerFormModel(kind: .url)
        form.urlText = server.baseURL.absoluteString
        #expect(await form.testConnection() == false)
        #expect(form.checkState == .failed(error.message))
    }
    #endif
}

private func problem(_ severity: Severity = .critical, service: String = "HTTP", acknowledged: Bool = false,
                     downtimeDepth: Int = 0) -> ServiceProblem {
    ServiceProblem(host: "web1", service: service, severity: severity, acknowledged: acknowledged, downtimeDepth: downtimeDepth)
}

struct NotificationPolicyTests {
    @Test func firstResultIsTheBaseline() {
        #expect(NotificationPolicy.changes(previous: nil, current: [problem()]).isEmpty)
    }

    @Test func reportsNewChangedAndRecoveredProblems() {
        let changes = NotificationPolicy.changes(previous: [problem(.warning), problem(service: "Disk")],
                                                 current: [problem(.critical), problem(service: "Load")])
        #expect(changes.raised.map(\.id) == ["web1/HTTP", "web1/Load"])
        #expect(changes.recovered.map(\.id) == ["web1/Disk"])
        #expect(NotificationPolicy.changes(previous: [problem()], current: [problem()]).isEmpty)
    }

    @Test func staysQuietForAcknowledgedProblemsAndDowntime() {
        #expect(NotificationPolicy.changes(previous: [], current: [problem(acknowledged: true)]).isEmpty)
        #expect(NotificationPolicy.changes(previous: [], current: [problem(downtimeDepth: 1)]).isEmpty)
        // A check that recovers during its downtime was planned work.
        #expect(NotificationPolicy.changes(previous: [problem(downtimeDepth: 1)], current: []).isEmpty)
        #expect(NotificationPolicy.changes(previous: [problem(acknowledged: true)], current: []).recovered.count == 1)
    }
}

struct SoftStateNotificationTests {
    private let soft = ServiceProblem(host: "web1", service: "HTTP", severity: .critical,
                                      checkAttempt: CheckAttempt(hard: false, current: 1, max: 3))
    private let hard = ServiceProblem(host: "web1", service: "HTTP", severity: .critical,
                                      checkAttempt: CheckAttempt(hard: true, current: 3, max: 3))
    private let waiting = ProblemFilter(hideSoftStates: true)

    /// By default a soft state notifies like any other problem.
    @Test func softStatesNotifyByDefault() {
        #expect(NotificationPolicy.changes(previous: [], current: [soft]).raised.map(\.id) == ["web1/HTTP"])
    }

    /// Waiting for the last retry: a soft state is quiet, and notifies once it is confirmed.
    @Test func hiddenSoftStatesWaitUntilConfirmed() {
        #expect(NotificationPolicy.changes(previous: [], current: [soft], filter: waiting).isEmpty)
        #expect(NotificationPolicy.changes(previous: [soft], current: [hard], filter: waiting).raised.map(\.id) == ["web1/HTTP"])
        // A soft state that clears again was never news, so its recovery isn't either.
        #expect(NotificationPolicy.changes(previous: [soft], current: [], filter: waiting).isEmpty)
    }
}

struct HostDownNotificationTests {
    private let http = ServiceProblem(host: "web1", service: "HTTP", severity: .critical)
    private let down = ServiceProblem.host("web1", .down)

    /// The host is the news; its services failing with it are not, and they haven't recovered either.
    @Test func reportsTheHostNotItsServices() {
        let changes = NotificationPolicy.changes(previous: [http], current: [down, http, problem(.warning, service: "Disk")])
        #expect(changes.raised.map(\.id) == ["web1/"])
        #expect(changes.recovered.isEmpty)
        let hidden = NotificationPolicy.changes(previous: [problem(.warning)], current: [down, http])
        #expect(hidden.recovered.isEmpty)
        #expect(hidden.raised.map(\.id) == ["web1/"])
    }

    /// With the filter off, services failing with their host notify like any other problem.
    @Test func servicesNotifyWhenNotHidden() {
        let changes = NotificationPolicy.changes(previous: [], current: [down, http], filter: ProblemFilter(hideServicesOnDownHosts: false))
        #expect(changes.raised.map(\.id) == ["web1/", "web1/HTTP"])
        let gone = NotificationPolicy.changes(previous: [http], current: [down], filter: ProblemFilter(hideServicesOnDownHosts: false))
        #expect(gone.recovered.map(\.id) == ["web1/HTTP"])
    }

    /// When the host comes back, a service that is still broken was already known and is not raised again.
    @Test func hostRecoveryLeavesKnownServiceProblemsQuiet() {
        let changes = NotificationPolicy.changes(previous: [down, http], current: [http])
        #expect(changes.recovered.map(\.id) == ["web1/"])
        #expect(changes.raised.isEmpty)
    }
}

struct NagiosLinkTests {
    private let client = NagiosClient(endpoint: URL(string: "http://mon.example.com/ops/nagios/cgi-bin/statusjson.cgi")!,
                                      username: "alice", password: "s3cret")
    private let page = URL(string: "https://mon.example.com/nagios/cgi-bin/extinfo.cgi")!

    @Test func checkURLEncodesHostAndService() throws {
        let url = try client.checkURL(for: ServiceProblem(host: "host & one", service: "DB + web?", severity: .critical))
        #expect(url.absoluteString
            == "http://mon.example.com/ops/nagios/cgi-bin/extinfo.cgi?host=host%20%26%20one&service=DB%20%2B%20web%3F&type=2")
    }

    @Test func checkURLForAHostOpensTheHostPage() throws {
        let url = try client.checkURL(for: .host("host & one", .down))
        #expect(url.absoluteString == "http://mon.example.com/ops/nagios/cgi-bin/extinfo.cgi?host=host%20%26%20one&type=1")
    }

    @Test func relatedURLPrefersActionOverNotes() throws {
        let html = "<A HREF='/notes'><img alt='View Additional Notes For This Service'></A>"
            + "<A HREF='https://cms.example/?a=1&amp;b=2'><img alt='Perform Additional Actions On This Service'></A>"
        #expect(try NagiosHTML.relatedURL(html: html, pageURL: page).absoluteString == "https://cms.example/?a=1&b=2")
        let notes = "<a href='/notes'><img alt='View Additional Notes For This Service'></a>"
        #expect(try NagiosHTML.relatedURL(html: notes, pageURL: page).absoluteString == "https://mon.example.com/notes")
        #expect(throws: BackendError.self) { try NagiosHTML.relatedURL(html: "<a href='/x'>other</a>", pageURL: page) }
    }

    @Test func relatedURLRejectsUnsafeTargets() {
        for unsafe in ["javascript:alert(1)", "file:///tmp/foo", "https://user:password@cms.example", "https://cms.example/$HOSTNAME$"] {
            #expect(throws: BackendError.self) {
                try NagiosHTML.relatedURL(html: "<a href='\(unsafe)'><img alt='Perform Additional Actions On This Service'></a>", pageURL: page)
            }
        }
    }
}

struct NagiosCommandFormTests {
    private let target = ServiceProblem(host: "host & one", service: "Disk", severity: .critical)

    @Test func readsFormInputsIncludingTheUnclosedCSRFField() {
        // Nagios emits the nagFormId input without its closing '>' in some versions.
        let form = NagiosCommandForm.inputs("<INPUT TYPE='hidden' NAME='nagFormId' VALUE='abc123'\n<INPUT NAME='cmd_typ' VALUE='34'>"
            + "<input name=host value='host &amp; one'><input name='service' value='Disk'><input name='cmd_mod' value='2'>")
        #expect(form == ["nagFormId": "abc123", "cmd_typ": "34", "host": "host & one", "service": "Disk", "cmd_mod": "2"])
    }

    @Test func acknowledgeBodyKeepsTheCSRFTokenAndEncodesStrictly() throws {
        let input = CommandInput(author: "Wouter", comment: "Check + fix & wait")
        let body = String(decoding: try NagiosCommandForm.body(.acknowledge, problem: target, input: input,
                                                               form: ["nagFormId": "abc123"]), as: UTF8.self)
        #expect(body == "cmd_mod=2&cmd_typ=34&com_author=Wouter&com_data=Check%20%2B%20fix%20%26%20wait"
            + "&host=host%20%26%20one&nagFormId=abc123&service=Disk&sticky_ack=on")
        let notifying = try NagiosCommandForm.body(.acknowledge, problem: target,
                                                   input: CommandInput(author: "me", comment: "x", notify: true), form: [:])
        #expect(String(decoding: notifying, as: UTF8.self).contains("send_notification=on"))
    }

    /// These values end up in Nagios' semicolon-delimited external command file.
    @Test func rejectsEmptyAndInjectingValues() {
        for bad in ["", "   ", "inject;command", "line\nbreak"] {
            #expect(throws: BackendError.self) {
                try NagiosCommandForm.body(.acknowledge, problem: target, input: CommandInput(author: "me", comment: bad), form: [:])
            }
        }
    }

    @Test func downtimeBodyAndDateValidation() throws {
        let form = ["nagFormId": "token", "start_time": "11-13-2026 09:00:00"]
        let input = CommandInput(author: "me", comment: "Maintenance", start: "11-13-2026 15:00:00", end: "11-13-2026 16:00:00")
        let body = String(decoding: try NagiosCommandForm.body(.serviceDowntime, problem: target, input: input, form: form), as: UTF8.self)
        #expect(body.contains("cmd_typ=56"))
        #expect(body.contains("fixed=1"))
        #expect(body.contains("end_time=11-13-2026%2016%3A00%3A00"))

        // date_format=iso8601, as on monitor.webhare.net. Without a token in the form, none is sent.
        let iso = CommandInput(author: "me", comment: "Maintenance", start: "2026-11-14 23:11:46", end: "2026-11-15 01:11:46")
        let isoBody = String(decoding: try NagiosCommandForm.body(.serviceDowntime, problem: target, input: iso,
                                                                  form: ["start_time": "2026-11-14 23:11:46"]), as: UTF8.self)
        #expect(isoBody.contains("start_time=2026-11-14%2023%3A11%3A46"))
        #expect(!isoBody.contains("nagFormId"))

        for (start, end) in [("11-13-2026 16:00:00", "11-13-2026 15:00:00"), ("02-30-2026 10:00:00", "03-01-2026 10:00:00"),
                             ("11-13-2026 10:00:00", "11-13-2026 25:00:00"), ("11-13-2026", "11-14-2026"), ("", "")] {
            #expect(throws: BackendError.self) {
                try NagiosCommandForm.body(.serviceDowntime, problem: target,
                                           input: CommandInput(author: "me", comment: "x", start: start, end: end), form: form)
            }
        }
    }

    @Test func hostDowntimesNameNoService() throws {
        let form = ["start_time": "11-13-2026 09:00:00"]
        let input = CommandInput(author: "me", comment: "Maintenance", start: "11-13-2026 15:00:00", end: "11-13-2026 16:00:00")
        let host = String(decoding: try NagiosCommandForm.body(.hostDowntime, problem: target, input: input, form: form), as: UTF8.self)
        #expect(host.contains("cmd_typ=55"))
        #expect(host.contains("childoptions=0"))
        #expect(!host.contains("service="))
        let services = String(decoding: try NagiosCommandForm.body(.hostServicesDowntime, problem: target, input: input, form: form),
                              as: UTF8.self)
        #expect(services.contains("cmd_typ=86"))
        #expect(!services.contains("service=") && !services.contains("childoptions"))
    }

    @Test func recognizesOnlyTheRequestedForm() {
        let service = ["cmd_typ": "56", "cmd_mod": "2", "host": "host & one", "service": "Disk"]
        #expect(NagiosCommandForm.isForm(service, for: .serviceDowntime, problem: target))
        #expect(!NagiosCommandForm.isForm(service, for: .hostServicesDowntime, problem: target))
        #expect(NagiosCommandForm.isForm(["cmd_typ": "86", "cmd_mod": "2", "host": "host & one"], for: .hostServicesDowntime, problem: target))
        #expect(!NagiosCommandForm.isForm(["cmd_typ": "86", "cmd_mod": "2", "host": "other"], for: .hostServicesDowntime, problem: target))
        #expect(!NagiosCommandForm.isForm([:], for: .acknowledge, problem: target))
    }

    /// The program-wide commands name no host or service (cgi/cmd.c, request_command_data).
    @Test func recognizesTheProgramWideNotificationForms() {
        let off = ["cmd_typ": "11", "cmd_mod": "2", "nagFormId": "abc"]
        #expect(NagiosCommandForm.isForm(off, for: .disableNotifications))
        #expect(!NagiosCommandForm.isForm(off, for: .enableNotifications))
        #expect(!NagiosCommandForm.isForm(["cmd_typ": "11", "cmd_mod": "2", "host": "web1"], for: .disableNotifications))
        #expect(!NagiosCommandForm.isForm([:], for: .enableNotifications))
    }

    /// Without `CMT_DISABLE_NOTIFICATIONS` in cgi.cfg the form has no author or comment, and none is sent.
    @Test func programWideBodyOnlyCarriesACommentWhenTheFormAsksForOne() throws {
        let plain = String(decoding: try NagiosCommandForm.body(.disableNotifications, form: ["nagFormId": "abc"], author: "alice"),
                           as: UTF8.self)
        #expect(plain == "cmd_mod=2&cmd_typ=11&nagFormId=abc")
        let commented = String(decoding: try NagiosCommandForm.body(.enableNotifications,
                                                                    form: ["com_author": "Alice Admin", "com_data": ""], author: "alice"),
                               as: UTF8.self)
        #expect(commented == "cmd_mod=2&cmd_typ=12&com_author=Alice%20Admin&com_data=Notifications%20turned%20on%20from%20Polly")
        let prefilled = String(decoding: try NagiosCommandForm.body(.disableNotifications,
                                                                    form: ["com_author": "", "com_data": "Maintenance window"],
                                                                    author: "alice"), as: UTF8.self)
        #expect(prefilled == "cmd_mod=2&cmd_typ=11&com_author=alice&com_data=Maintenance%20window")
    }

    /// SCHEDULE_SVC_CHECK / SCHEDULE_HOST_CHECK with force_check: the check time is the form's own "now", in the
    /// server's notation, so Polly never has to write a date itself.
    @Test func recheckBodyForcesTheCheckAtTheFormsTime() throws {
        let form = ["nagFormId": "t", "start_time": "11-13-2026 09:00:00"]
        #expect(NagiosCommand.recheck(target) == .serviceCheck)
        let service = String(decoding: try NagiosCommandForm.recheckBody(.serviceCheck, problem: target, form: form, author: "me"),
                             as: UTF8.self)
        #expect(service == "cmd_mod=2&cmd_typ=7&force_check=on&host=host%20%26%20one&nagFormId=t&service=Disk"
            + "&start_time=11-13-2026%2009%3A00%3A00")
        let hostProblem = ServiceProblem.host("host & one", .down)
        #expect(NagiosCommand.recheck(hostProblem) == .hostCheck)
        let host = String(decoding: try NagiosCommandForm.recheckBody(.hostCheck, problem: hostProblem, form: form, author: "me"),
                          as: UTF8.self)
        #expect(host == "cmd_mod=2&cmd_typ=96&force_check=on&host=host%20%26%20one&nagFormId=t&start_time=11-13-2026%2009%3A00%3A00")
        // Only with CMT_SCHEDULE_SVC_CHECK in cgi.cfg does the form ask for a comment.
        let commented = String(decoding: try NagiosCommandForm.recheckBody(.serviceCheck, problem: target,
                                                                           form: form.merging(["com_author": "", "com_data": ""]) { $1 },
                                                                           author: "me"), as: UTF8.self)
        #expect(commented.contains("com_author=me&com_data=Recheck%20from%20Polly"))
        #expect(throws: BackendError.self) {
            try NagiosCommandForm.recheckBody(.serviceCheck, problem: target, form: ["nagFormId": "t"], author: "me")
        }
        #expect(throws: BackendError.self) {
            try NagiosCommandForm.recheckBody(.serviceCheck, problem: ServiceProblem(host: "a;b", service: "Disk", severity: .ok),
                                              form: form, author: "me")
        }
        #expect(NagiosCommandForm.isForm(["cmd_typ": "7", "cmd_mod": "2", "host": "host & one", "service": "Disk"],
                                         for: .serviceCheck, problem: target))
        #expect(NagiosCommandForm.isForm(["cmd_typ": "96", "cmd_mod": "2", "host": "host & one"], for: .hostCheck, problem: hostProblem))
    }

    @Test func http200AloneIsNotConfirmation() throws {
        try NagiosCommandForm.validateResult("<DIV CLASS='infoMessage'>Your command request was successfully submitted to Nagios for processing.<BR></DIV>")
        for html in ["<html>Login</html>", "<div class='errorMessage'>Not authorized</div>",
                     "<p>Error: Invalid or missing CSRF cookie!</p>", "<div>successfully submitted</div>"] {
            #expect(throws: BackendError.self) { try NagiosCommandForm.validateResult(html) }
        }
    }
}

struct NagiosDateNotationTests {
    private let now = Date(timeIntervalSince1970: 1_794_738_300) // 2026-11-15 10:25:00 UTC

    @Test func candidatesFollowThePrefilledForm() {
        #expect(NagiosDateNotation.candidates(prefilledStart: "11-15-2026 11:25:00", prefilledEnd: "11-15-2026 13:25:00", now: now) == [.us])
        #expect(NagiosDateNotation.candidates(prefilledStart: "15-11-2026 11:25:00", prefilledEnd: "15-11-2026 13:25:00", now: now) == [.euro])
        #expect(NagiosDateNotation.candidates(prefilledStart: "2026-11-15 11:25:00", prefilledEnd: "2026-11-15 13:25:00", now: now) == [.iso8601])
        #expect(NagiosDateNotation.candidates(prefilledStart: "2026-11-15T11:25:00", prefilledEnd: "2026-11-15T13:25:00", now: now)
            == [.strictISO8601])
        // Day and month both 11 or lower: us and euro both fit when the dates are close to now.
        let early = Date(timeIntervalSince1970: 1_793_780_700) // 2026-11-04 08:25 UTC
        #expect(NagiosDateNotation.candidates(prefilledStart: "11-04-2026 09:25:00", prefilledEnd: "11-04-2026 11:25:00", now: early) == [.us])
        let same = Date(timeIntervalSince1970: 1_794_391_860) // 2026-11-11 10:11 UTC
        #expect(NagiosDateNotation.candidates(prefilledStart: "11-11-2026 11:11:00", prefilledEnd: "11-11-2026 13:11:00", now: same)
            == [.us, .euro])
        // Not the server's "now", or not 2 hours apart: no notation.
        #expect(NagiosDateNotation.candidates(prefilledStart: "11-15-2025 11:25:00", prefilledEnd: "11-15-2025 13:25:00", now: now).isEmpty)
        #expect(NagiosDateNotation.candidates(prefilledStart: "11-15-2026 11:25:00", prefilledEnd: "11-15-2026 12:25:00", now: now).isEmpty)
    }

    @Test func presetsCountFromTheStartInWallClockTime() {
        let us = [NagiosDateNotation.us]
        #expect(NagiosDateNotation.end(for: .thirtyMinutes, from: "11-15-2026 23:45:00", candidates: us) == "11-16-2026 00:15:00")
        #expect(NagiosDateNotation.end(for: .oneHour, from: "12-31-2026 23:30:00", candidates: us) == "01-01-2027 00:30:00")
        #expect(NagiosDateNotation.end(for: .twoHours, from: "11-15-2026 11:25:00", candidates: us) == "11-15-2026 13:25:00")
        #expect(NagiosDateNotation.end(for: .untilTomorrowMorning, from: "11-15-2026 01:00:00", candidates: us) == "11-16-2026 09:00:00")
        #expect(NagiosDateNotation.end(for: .untilTomorrowMorning, from: "2026-11-15T22:00:00", candidates: [.strictISO8601])
            == "2026-11-16T09:00:00")
        #expect(NagiosDateNotation.end(for: .oneHour, from: "not a date", candidates: us) == nil)
    }

    /// When us and euro both fit, a preset only works if both give the same text.
    @Test func ambiguousNotationsOnlyAllowPresetsTheyAgreeOn() {
        let both = [NagiosDateNotation.us, .euro]
        #expect(NagiosDateNotation.end(for: .oneHour, from: "11-11-2026 11:11:00", candidates: both) == "11-11-2026 12:11:00")
        #expect(NagiosDateNotation.end(for: .untilTomorrowMorning, from: "11-11-2026 11:11:00", candidates: both) == nil)
        #expect(NagiosDateNotation.end(for: .oneHour, from: "11-11-2026 11:11:00", candidates: []) == nil)
    }

    @Test func editedStartMustRemainValidInEveryServerNotation() {
        let both = [NagiosDateNotation.us, .euro]
        #expect(NagiosDateNotation.end(for: .untilTomorrowMorning, from: "11-15-2026 10:00:00", candidates: both) == nil)
        #expect(NagiosDateNotation.end(for: .oneHour, from: "15-11-2026 10:00:00", candidates: both) == nil)
    }
}

struct CommandSequenceErrorTests {
    @Test func namesWhatWentThroughAndWhatDidNot() {
        let error = CommandSequenceError(accepted: ["the downtime of host web1"], failed: "the downtime of the services on web1",
                                         notSent: ["the acknowledgement"], reason: "Nagios did not confirm submission.")
        #expect(error.localizedDescription == "Nagios did not confirm submission. Accepted: the downtime of host web1."
            + " Not confirmed: the downtime of the services on web1. Not sent: the acknowledgement.")
    }
}
