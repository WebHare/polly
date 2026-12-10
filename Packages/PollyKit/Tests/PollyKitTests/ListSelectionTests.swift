import Foundation
import Testing
@testable import PollyKit

struct ListSelectionTests {
    let order = ["a", "b", "c", "d", "e"]

    @Test func aClickSelectsOnlyThatRow() {
        var selection = ListSelection()
        selection.click("b", .plain, in: order)
        selection.click("d", .plain, in: order)
        #expect(selection.ids == ["d"])
    }

    @Test func clickingTheOnlySelectedRowAgainClearsIt() {
        var selection = ListSelection()
        selection.click("b", .plain, in: order)
        selection.click("b", .plain, in: order)
        #expect(selection.ids.isEmpty)
    }

    @Test func aPlainClickOnOneOfSeveralSelectedRowsKeepsOnlyThatOne() {
        var selection = ListSelection()
        selection.click("b", .plain, in: order)
        selection.click("d", .toggle, in: order)
        selection.click("b", .plain, in: order)
        #expect(selection.ids == ["b"])
    }

    @Test func commandClickAddsAndRemovesOneRow() {
        var selection = ListSelection()
        selection.click("a", .plain, in: order)
        selection.click("c", .toggle, in: order)
        #expect(selection.ids == ["a", "c"])
        selection.click("a", .toggle, in: order)
        #expect(selection.ids == ["c"])
    }

    @Test func shiftClickAddsTheRangeFromTheLastClickedRow() {
        var selection = ListSelection()
        selection.click("e", .plain, in: order)
        selection.click("a", .toggle, in: order)
        // The range runs from the last row clicked without Shift, in either direction, and keeps what was selected.
        selection.click("c", .extend, in: order)
        #expect(selection.ids == ["a", "b", "c", "e"])
        #expect(selection.ordered(in: order) == ["a", "b", "c", "e"])
    }

    @Test func shiftClickWithoutAnAnchorSelectsJustThatRow() {
        var selection = ListSelection()
        selection.click("c", .extend, in: order)
        #expect(selection.ids == ["c"])
        // The anchor went away from the list: the next Shift-click starts over.
        selection.click("d", .plain, in: order)
        selection.keep(only: ["a", "b", "c"])
        selection.click("b", .extend, in: ["a", "b", "c"])
        #expect(selection.ids == ["b"])
    }

    @Test func modifierKeysPickTheKindOfClick() {
        #expect(ListSelection.Click(command: false, shift: false) == .plain)
        #expect(ListSelection.Click(command: true, shift: false) == .toggle)
        // Shift wins, as in Finder.
        #expect(ListSelection.Click(command: true, shift: true) == .extend)
    }

    @Test func rowsThatLeaveTheListLeaveTheSelection() {
        var selection = ListSelection()
        selection.click("a", .plain, in: order)
        selection.click("c", .toggle, in: order)
        selection.keep(only: ["b", "c"])
        #expect(selection.ids == ["c"])
        selection.clear()
        #expect(selection.ids.isEmpty)
    }
}

struct HoverIntentTests {
    @Test func aPopoverOpensAfterTheOpenDelay() {
        var hover = HoverIntent<String>()
        #expect(hover.pending == nil)
        hover.pointer(onRow: "a", true)
        #expect(hover.shown == nil)
        #expect(hover.pending == HoverIntent<String>.openDelay)
        hover.settle()
        #expect(hover.shown == "a")
        #expect(hover.pending == nil)
    }

    @Test func movingToAnotherRowSwitchesRightAway() {
        var hover = HoverIntent<String>()
        hover.pointer(onRow: "a", true)
        hover.settle()
        // The new row's enter can come before the old row's exit.
        hover.pointer(onRow: "b", true)
        hover.pointer(onRow: "a", false)
        #expect(hover.pending == .zero)
        hover.settle()
        #expect(hover.shown == "b")
    }

    @Test func thePopoverStaysWhileThePointerIsOnIt() {
        var hover = HoverIntent<String>()
        hover.pointer(onRow: "a", true)
        hover.settle()
        hover.pointer(onRow: "a", false)
        #expect(hover.pending == HoverIntent<String>.closeDelay)
        // Reaching the popover within the close delay keeps it.
        hover.pointer(inPopover: true)
        #expect(hover.pending == nil)
        hover.settle()
        #expect(hover.shown == "a")
        hover.pointer(inPopover: false)
        #expect(hover.pending == HoverIntent<String>.closeDelay)
        hover.settle()
        #expect(hover.shown == nil)
    }

    @Test func dismissingClosesUntilThePointerEntersARowAgain() {
        var hover = HoverIntent<String>()
        hover.pointer(onRow: "a", true)
        hover.settle()
        hover.dismiss()
        #expect(hover.shown == nil)
        #expect(hover.pending == nil)
        hover.pointer(onRow: "a", false)
        hover.pointer(onRow: "a", true)
        #expect(hover.pending == HoverIntent<String>.openDelay)
    }
}

struct RecheckFailureTests {
    let server = NagiosServer(name: "monitor", baseURL: URL(string: "https://monitor.example.com")!, username: "")

    private func failure(_ host: String, _ service: String, _ message: String) -> MonitorModel.RecheckFailure {
        MonitorModel.RecheckFailure(entry: ProblemEntry(server: server, problem: ServiceProblem(host: host, service: service,
                                                                                              severity: .critical)),
                                    message: message)
    }

    @Test func oneFailureIsItsMessage() {
        #expect(MonitorModel.RecheckFailure.describe([failure("web1", "HTTP", "Not allowed.")]) == "web1/HTTP: Not allowed.")
    }

    @Test func manyFailuresAreListedUpToFive() {
        let failures = (1...7).map { failure("web\($0)", "", "Timed out.") }
        #expect(MonitorModel.RecheckFailure.describe(failures) == """
            web1: Timed out.
            web2: Timed out.
            web3: Timed out.
            web4: Timed out.
            web5: Timed out.
            And 2 more.
            """)
    }
}

struct IgnoreHostsTests {
    let monitor = NagiosServer(name: "Monitor", baseURL: URL(string: "https://monitor.example.com")!, username: "")
    let other = NagiosServer(name: "Backup", baseURL: URL(string: "https://backup.example.com")!, username: "")

    private func entry(_ server: NagiosServer, _ host: String, _ service: String = "") -> ProblemEntry {
        ProblemEntry(server: server, problem: ServiceProblem(host: host, service: service, severity: .critical))
    }

    @Test func eachHostOnceInListOrderPerSource() {
        let request = IgnoreHostsRequest(entries: [entry(monitor, "web1", "HTTP"), entry(monitor, "db1"),
                                                   entry(monitor, "web1", "PING"), entry(other, "web1")])
        #expect(request.hosts.map(\.host) == ["web1", "db1", "web1"])
        #expect(request.hosts.map(\.sourceID) == [monitor.id, monitor.id, other.id])
    }

    @Test func oneHostNamesItAndItsSource() {
        let request = IgnoreHostsRequest(entries: [entry(monitor, "web1", "HTTP"), entry(monitor, "web1", "PING")])
        #expect(request.menuTitle == "Ignore host web1")
        #expect(request.title == "Ignore web1?")
        #expect(request.message == "Polly hides the problems of web1 on Monitor and stops notifying about them. "
                + "You can restore it in Settings → Ignored Hosts.")
    }

    @Test func severalHostsAreCountedAndNamed() {
        let names = ["a1", "a2", "a3", "a4", "a5", "a6", "a7"]
        let two = IgnoreHostsRequest(entries: [entry(monitor, "web1"), entry(other, "db1")])
        #expect(two.menuTitle == "Ignore 2 hosts")
        #expect(two.title == "Ignore 2 hosts?")
        #expect(two.message == "Polly hides the problems of web1 and db1 and stops notifying about them. "
                + "You can restore them in Settings → Ignored Hosts.")
        let many = IgnoreHostsRequest(entries: names.map { entry(monitor, $0) })
        #expect(many.message.hasPrefix("Polly hides the problems of a1, a2, a3, a4, a5 and 2 more hosts and"))
    }
}

@MainActor @Test func ignoringSeveralHostsIgnoresEachOnItsOwnSource() throws {
    let settings = try SettingsFile.parse("""
        passwordStorage: file
        sources:
          - url: https://monitor.example.com/nagios
            username: a
          - url: https://backup.example.com/nagios
            username: b
        """)
    let monitor = MonitorModel(store: try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore(), initial: settings))
    let (first, second) = (monitor.servers[0], monitor.servers[1])
    let entries = [("web1", first), ("db1", first), ("web1", second)].map {
        ProblemEntry(server: $0.1, problem: ServiceProblem(host: $0.0, service: "HTTP", severity: .critical))
    }
    try monitor.ignore(IgnoreHostsRequest(entries: entries))
    #expect(monitor.servers[0].ignoredHosts.sorted() == ["db1", "web1"])
    #expect(monitor.servers[1].ignoredHosts == ["web1"])
}
