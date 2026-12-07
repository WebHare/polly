import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PollyKit

/// How often Polly checks a source: chosen per source, from a fixed list.
struct PollIntervalTests {
    private func source(_ interval: PollInterval = .default) -> NagiosServer {
        var server = NagiosServer(name: "Prod", baseURL: URL(string: "https://nagios.example.com")!, username: "admin")
        server.pollInterval = interval
        return server
    }

    @Test func offersFiveChoicesWithAMinuteAsDefault() {
        #expect(PollInterval.allCases.map(\.label) == ["5 seconds", "15 seconds", "1 minute", "5 minutes", "15 minutes"])
        #expect(PollInterval.allCases.map(\.shortLabel) == ["5 s", "15 s", "1 min", "5 min", "15 min"])
        #expect(PollInterval.allCases.map(\.seconds) == [5, 15, 60, 300, 900])
        #expect(PollInterval.default == .oneMinute)
        #expect(NagiosServer(name: "x", baseURL: URL(string: "https://x")!, username: "").pollInterval == .oneMinute)
    }

    @Test func roundTripsInTheSettingsFile() throws {
        let settings = PollySettings(servers: [.init(server: source(.fiveMinutes))])
        let yaml = SettingsFile.render(settings)
        #expect(yaml.contains("    pollSeconds: 300\n"))
        #expect(try SettingsFile.parse(yaml) == settings)
        // The default isn't written, so existing files stay as they are.
        #expect(!SettingsFile.render(PollySettings(servers: [.init(server: source())])).contains("pollSeconds"))
    }

    @Test func rejectsAnIntervalThatIsNotOnTheList() {
        let yaml = "sources:\n  - name: Prod\n    url: https://nagios.example.com\n    pollSeconds: 42\n"
        #expect(throws: SettingsFileError.self) { try SettingsFile.parse(yaml) }
    }

    @Test func isSharedThroughICloud() throws {
        let list = [SyncedSource(source(.fifteenSeconds)), SyncedSource(source())]
        let yaml = SyncedSource.render(list)
        #expect(yaml.components(separatedBy: "pollSeconds: 15\n").count == 2)
        #expect(try SyncedSource.parse(yaml) == list)
        #expect(SyncedSource(source(.fifteenMinutes)).applied(to: source()).pollInterval == .fifteenMinutes)
    }

    /// A newer Polly may offer an interval this one doesn't know: use the default rather than refuse the list.
    @Test func unknownSharedIntervalFallsBackToTheDefault() throws {
        let yaml = "version: 1\nsources:\n  - id: 00000000-0000-0000-0000-00000000000a\n    name: Prod\n    type: nagios\n"
            + "    url: https://nagios.example.com\n    username: admin\n    enabled: true\n    pollSeconds: 2\n"
        #expect(try SyncedSource.parse(yaml).map(\.pollInterval) == [.oneMinute])
    }

    @Test func aChangedIntervalIsMerged() {
        let a = UUID()
        var mine = source()
        mine.id = a
        var changed = mine
        changed.pollInterval = .fiveSeconds
        let base = [SyncedSource(mine)]
        let merge = SourceSync.merge(local: [mine], base: base, remote: [SyncedSource(changed)])
        #expect(merge.servers.map(\.pollInterval) == [.fiveSeconds])
    }

    @MainActor @Test func theFormSetsTheInterval() {
        let form = ServerFormModel()
        #expect(form.pollInterval == .oneMinute)
        form.urlText = "https://nagios.example.com"
        form.pollInterval = .fiveMinutes
        #expect(form.makeServer()?.pollInterval == .fiveMinutes)
    }

    @MainActor @Test func editingKeepsTheIntervalAndChangingItNeedsNoConnectionTest() {
        let server = source(.fifteenMinutes)
        let form = ServerFormModel(editing: server, password: nil)
        #expect(form.pollInterval == .fifteenMinutes)
        form.pollInterval = .fiveSeconds
        #expect(!form.needsConnectionTest)
        #expect(form.makeServer()?.pollInterval == .fiveSeconds)
        #expect(ServerFormModel(duplicating: server, password: nil).pollInterval == .fifteenMinutes)
    }
}

extension TransportTests {
    /// Each source is checked on its own schedule: a fast one doesn't wait for a slow one, and the next check is
    /// planned from that source's last answer.
    @MainActor @Test func eachSourceIsPolledAtItsOwnInterval() async throws {
        let requests = Box<[String: Int]>([:])
        StubProtocol.handler = { request in
            if request.url?.query?.contains("servicelist") == true, let host = request.url?.host() {
                requests.value[host, default: 0] += 1
            }
            return statusJSON(for: request)
        }
        defer { StubProtocol.handler = nil }
        var fast = NagiosServer(name: "Fast", baseURL: URL(string: "https://fast.test")!, username: "")
        fast.pollInterval = .fiveSeconds
        var slow = NagiosServer(name: "Slow", baseURL: URL(string: "https://slow.test")!, username: "")
        slow.pollInterval = .fifteenMinutes
        let store = try ServerStore(fileURL: nil, credentials: InMemoryCredentialStore())
        try store.add(fast, password: nil)
        try store.add(slow, password: nil)
        let model = MonitorModel(store: store, session: StubProtocol.session())
        // One second takes a millisecond here.
        model.sleep = { try await Task.sleep(for: $0 / 1000) }

        model.startPolling()
        let deadline = ContinuousClock.now + .seconds(3)
        while (requests.value["fast.test"] ?? 0) < 4, ContinuousClock.now < deadline { await Task.yield() }
        #expect((requests.value["fast.test"] ?? 0) >= 4)
        #expect(requests.value["slow.test"] == 1)
        let slowNext = try #require(model.nextPollAt(for: slow.id))
        let slowLast = try #require(model.lastAttempts[slow.id])
        #expect(abs(slowNext.timeIntervalSince(slowLast) - 900) < 1)
        // The overall next poll is the earliest one (the slow one itself while the fast one is being checked).
        if let next = model.nextPollAt { #expect(next <= slowNext) }

        // Making the slow source fast reschedules it without waiting out the old 15 minutes. (Through the store,
        // as `MonitorModel.update` also checks the source right away, outside the poll loop.)
        slow.pollInterval = .fiveSeconds
        try store.update(slow, password: nil)
        model.reload()
        let rescheduled = ContinuousClock.now + .seconds(3)
        while (requests.value["slow.test"] ?? 0) < 4, ContinuousClock.now < rescheduled { await Task.yield() }
        #expect((requests.value["slow.test"] ?? 0) >= 4)

        // Wait for the requests in flight before the stub goes away.
        await model.stopPollingAndWait()
        #expect(model.nextPollAt == nil)
        #expect(model.nextPollAt(for: fast.id) == nil)
    }
}
