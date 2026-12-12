import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// App-wide state: the configured servers and their latest status. Polls periodically.
@MainActor
@Observable
public final class MonitorModel {
    public enum ServerState: Equatable, Sendable {
        case loading
        case ok(ServerStatus)
        case failed(String)
    }

    public private(set) var servers: [NagiosServer] = []
    private var reportedStates: [UUID: ServerState] = [:]

    public var states: [UUID: ServerState] {
        var visible = reportedStates
        for server in servers where !server.ignoredHosts.isEmpty {
            if server.kind == .url, let host = server.baseURL.host(percentEncoded: false),
               !server.ignoredHosts.contains(host) { continue }
            if case .ok(let status) = reportedStates[server.id] {
                visible[server.id] = .ok(status.excluding(hosts: server.ignoredHosts))
            }
        }
        return visible
    }

    public func setIgnored(_ ignored: Bool, host: String, for id: UUID) throws {
        try store.setIgnored(ignored, host: host, for: id)
        reload()
    }

    /// Ignores every host of the request, each on its own source.
    public func ignore(_ request: IgnoreHostsRequest) throws {
        defer { reload() }
        for host in request.hosts { try store.setIgnored(true, host: host.host, for: host.sourceID) }
    }
    public private(set) var lastError: String?
    public private(set) var passwordStorage: PasswordStorage = .keychain
    public private(set) var showDockIcon = false
    public private(set) var debugLog = false
    /// The Alerts filters: which problems the overview, the counts, MCP and the public status leave out.
    public private(set) var problemFilter = ProblemFilter()
    public private(set) var syncWithICloud = true
    /// macOS: answer AI assistants over MCP (see `MCPService`).
    public private(set) var mcpEnabled = false
    public private(set) var mcpPort = MCPSetup.defaultPort
    /// Why the last sync with iCloud failed; nil when it worked or isn't on.
    public private(set) var syncError: String?
    /// When each source is checked next; a source has none while it is being checked or polling isn't running.
    public private(set) var nextPolls: [UUID: Date] = [:]
    /// The earliest next check of any source; nil while none is planned.
    public var nextPollAt: Date? { nextPolls.values.min() }
    /// Completed attempts, including failures; a started or canceled request is not a measurement.
    public private(set) var lastAttempts: [UUID: Date] = [:]
    public private(set) var lastSuccesses: [UUID: Date] = [:]
    public private(set) var lastPollCompletedAt: Date?
    /// Changes of a monitoring system's own notifications that were sent but may not show in its status yet.
    public private(set) var notificationRequests: [UUID: NotificationRequest] = [:]
    /// Every check per source, only while the overview's All filter is shown (`setShowingAll(_:)`).
    public private(set) var allHosts: [UUID: AllHostsState] = [:]
    public private(set) var showingAll = false

    public enum RecheckState: Equatable, Sendable {
        /// The request is on its way.
        case sending
        /// The monitoring system accepted it; the source is refreshed once the check had time to run.
        case accepted
    }

    /// Rechecks in progress, by `ProblemEntry.id`.
    public private(set) var rechecks: [String: RecheckState] = [:]
    /// A server whose edit form the server list should open ("Edit server…" on the Unreachable screen).
    /// The server list clears it once the form is open.
    public var editRequest: UUID?

    /// What an opened "Add to Polly" link asks for; the settings (macOS) or the Sources tab (iOS) shows it and clears it.
    public enum LinkRequest: Equatable, Sendable {
        /// Open the add form, filled in from the link.
        case add(AddSourceLink)
        /// The link is for a source the user already has.
        case existing(UUID)
        /// The link can't be used; the message says why.
        case invalid(String)
    }

    public var linkRequest: LinkRequest?

    @ObservationIgnored public let store: ServerStore
    /// `polly-debug.log` next to polly.yaml; nil for an in-memory store. Only passed to backends while
    /// `debugLog` is on.
    @ObservationIgnored public let wireLog: WireLog?
    /// Called after a successful refresh of a server with `notifications == true`, when something changed.
    @ObservationIgnored public var onProblemChanges: ((NagiosServer, ProblemChanges) -> Void)?
    @ObservationIgnored private let session: URLSession
    /// The first round after polling starts; the per-source loops start once it is done.
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// A loop per active source while polling runs, with the interval it was started for.
    @ObservationIgnored private var pollLoops: [UUID: (interval: PollInterval, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var pollLoopsRunning = false
    /// Waits between checks; tests make it faster.
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Problems of the last successful fetch per server. A failed fetch keeps it, so an outage of the
    /// monitoring server itself doesn't report every problem as new once it is back.
    @ObservationIgnored private var baselines: [UUID: [ServiceProblem]] = [:]
    /// Number of the refresh started last per server. The poll and a manual refresh can overlap, and the
    /// answer that arrives last is not necessarily the newest.
    @ObservationIgnored private var lastRefresh: [UUID: Int] = [:]
    /// Where the source list is shared with the user's other devices; nil until the app connects it.
    @ObservationIgnored private var cloud: CloudKeyValueStore?
    @ObservationIgnored private var cloudKey = SourceSync.defaultKey
    /// Applying a merge reloads, which must not start another sync.
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var cloudObserver: NSObjectProtocol?

    public init(store: ServerStore, session: URLSession = .shared) {
        self.store = store
        self.session = session
        wireLog = store.fileURL.map { WireLog(fileURL: $0.deletingLastPathComponent().appending(path: "polly-debug.log")) }
        reload()
    }

    /// Worst severity over all servers; a server that can't be reached counts as unknown.
    public var overallSeverity: Severity {
        states.values.map { state -> Severity in
            switch state {
            case .ok(let status): status.severity
            case .failed: .unknown
            case .loading: .ok
            }
        }.max() ?? .ok
    }

    public var problemCount: Int {
        states.values.reduce(0) { total, state in
            if case .ok(let status) = state { return total + status.problems.count }
            if case .failed = state { return total + 1 }
            return total
        }
    }

    // MARK: - Links

    /// Handles an "Add to Polly" link. Never adds anything itself: it asks for the add form, or points at the
    /// source the user already has (same type, URL and username).
    public func open(_ url: URL) {
        do {
            let link = try AddSourceLink.parse(url)
            let address = ServerURLParser.parse(link.url, keepPath: !link.kind.urlIsMonitoringSystem)?.baseURL
            let username = link.headerName == nil ? (link.username ?? "") : ""
            if let existing = servers.first(where: {
                $0.kind == link.kind && $0.baseURL == address && $0.username == username
            }) {
                linkRequest = .existing(existing.id)
            } else {
                linkRequest = .add(link)
            }
        } catch {
            linkRequest = .invalid(error.localizedDescription)
        }
    }

    // MARK: - Server management

    public func reload() {
        servers = store.allServers()
        passwordStorage = store.passwordStorage
        showDockIcon = store.showDockIcon
        debugLog = store.debugLog
        problemFilter = store.problemFilter
        syncWithICloud = store.syncWithICloud
        mcpEnabled = store.mcpEnabled
        mcpPort = store.mcpPort
        // Drop status of removed, disabled and paused servers so they don't count towards the overall state.
        // A paused server keeps the time of its last answer, which its detail still shows.
        let active = Set(servers.filter(\.isActive).map(\.id))
        let shown = Set(servers.filter(\.enabled).map(\.id))
        reportedStates = reportedStates.filter { active.contains($0.key) }
        baselines = baselines.filter { active.contains($0.key) }
        lastAttempts = lastAttempts.filter { shown.contains($0.key) }
        lastSuccesses = lastSuccesses.filter { shown.contains($0.key) }
        notificationRequests = notificationRequests.filter { active.contains($0.key) }
        allHosts = allHosts.filter { active.contains($0.key) }
        updatePollLoops()
        // Every change to the sources goes through here; share it.
        syncWithCloud()
    }

    // MARK: - iCloud

    /// Shares the source list through `cloud` under `key`, and merges what is there now.
    public func connectCloud(_ cloud: CloudKeyValueStore, key: String = SourceSync.defaultKey) {
        self.cloud = cloud
        cloudKey = key
        syncWithCloud()
    }

    /// Another device changed the list in iCloud.
    public func cloudDidChange() {
        syncWithCloud()
    }

    public func setSyncWithICloud(_ sync: Bool) throws {
        defer { reload() }
        try store.setSyncWithICloud(sync)
        // Turning it on again later joins like a new device, matching sources by type, URL and username.
        if !sync { try store.setSyncBase(nil) }
        syncError = nil
    }

    private func syncWithCloud() {
        guard let cloud, store.syncWithICloud, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let remote = try cloud.string(forKey: cloudKey).map(SyncedSource.parse)
            let before = servers
            let merge = SourceSync.merge(local: before, base: store.syncBase(), remote: remote)
            if merge.servers != before {
                try store.applySync(merge)
                reload()
                checkChangedSources(before: before, merge: merge)
            }
            if let upload = merge.upload {
                cloud.set(SyncedSource.render(upload), forKey: cloudKey)
            }
            try store.setSyncBase(merge.base)
            syncError = nil
        } catch {
            syncError = error.localizedDescription
        }
    }

    /// Sources that arrived from iCloud, or that point at another system now, are checked from scratch.
    private func checkChangedSources(before: [NagiosServer], merge: SourceSync.Merge) {
        let oldByID = Dictionary(before.map { (merge.renamed[$0.id] ?? $0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for server in servers {
            let old = oldByID[server.id]
            guard old?.baseURL != server.baseURL || old?.kind != server.kind || merge.renamed.values.contains(server.id)
            else { continue }
            reportedStates[server.id] = nil
            baselines[server.id] = nil
            lastAttempts[server.id] = nil
            lastSuccesses[server.id] = nil
            notificationRequests[server.id] = nil
            lastRefresh[server.id, default: 0] += 1
            if server.isActive {
                Task { await refresh(server) }
            }
        }
    }

    #if canImport(Darwin)
    /// Shares the source list through iCloud key-value storage and follows changes from other devices.
    public func connectICloud(key: String = SourceSync.defaultKey) {
        let store = NSUbiquitousKeyValueStore.default
        cloudObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cloudDidChange() }
        }
        store.synchronize()
        connectCloud(store, key: key)
    }
    #endif

    public func setShowDockIcon(_ show: Bool) throws {
        defer { reload() }
        try store.setShowDockIcon(show)
    }

    public func setDebugLog(_ enabled: Bool) throws {
        defer { reload() }
        try store.setDebugLog(enabled)
    }

    public func setMCPEnabled(_ enabled: Bool) throws {
        defer { reload() }
        try store.setMCPEnabled(enabled)
    }

    public func setProblemFilter(_ filter: ProblemFilter) throws {
        defer { reload() }
        let old = problemFilter
        if filter.hideServicesOnDownHosts != old.hideServicesOnDownHosts {
            try store.setHideServicesOnDownHosts(filter.hideServicesOnDownHosts)
        }
        if filter.hideInDowntime != old.hideInDowntime { try store.setHideInDowntime(filter.hideInDowntime) }
        if filter.hideAcknowledged != old.hideAcknowledged { try store.setHideAcknowledged(filter.hideAcknowledged) }
        if filter.hideSoftStates != old.hideSoftStates { try store.setHideSoftStates(filter.hideSoftStates) }
    }

    /// What the overview shows, with the user's filters applied.
    public var summary: MonitorSummary {
        MonitorSummary(servers: servers, states: states, filter: problemFilter)
    }

    public func summary(for sourceID: UUID) -> MonitorSummary {
        MonitorSummary(servers: servers.filter { $0.id == sourceID }, states: states,
                       filter: problemFilter)
    }

    public func setNotifications(_ enabled: Bool, for server: NagiosServer) throws {
        defer { reload() }
        try store.setNotifications(enabled, for: server.id)
    }

    /// What the source detail shows for a server.
    public func sourceDetail(for server: NagiosServer, now: Date = .now) -> SourceDetail {
        SourceDetail(server: servers.first { $0.id == server.id } ?? server, state: states[server.id],
                     lastSuccess: lastSuccesses[server.id], lastAttempt: lastAttempts[server.id],
                     notificationRequest: notificationRequests[server.id], now: now)
    }

    /// Turns the notifications of the monitoring system itself on or off, for all its contacts. Sent once; the
    /// source detail shows the change as pending until the server reports it.
    public func setMonitorNotifications(_ enabled: Bool, for server: NagiosServer) async throws {
        try await backend(for: server).setNotificationsEnabled(enabled)
        notificationRequests[server.id] = NotificationRequest(enabled: enabled, at: .now)
        await refresh(server)
    }

    /// Turns on or off fetching every check of every source, for the All filter. On fetches them right away, and again
    /// with every refresh until it is turned off; off forgets them.
    public func setShowingAll(_ show: Bool) async {
        guard show != showingAll else { return }
        showingAll = show
        allHosts = [:]
        guard show else { return }
        await withTaskGroup(of: Void.self) { group in
            for server in servers where server.isActive {
                group.addTask { await self.loadAllHosts(server) }
            }
        }
    }

    private func loadAllHosts(_ server: NagiosServer) async {
        guard showingAll else { return }
        let backend: any MonitorBackend
        do {
            backend = try self.backend(for: server)
        } catch {
            allHosts[server.id] = .failed(error.localizedDescription)
            return
        }
        guard backend.capabilities.contains(.allChecks) else {
            allHosts[server.id] = .problemsOnly
            return
        }
        // A source whose answer already lists every check (a feed) needs no request of its own.
        if case .ok(let status)? = reportedStates[server.id], let hosts = status.allHosts {
            allHosts[server.id] = .ok(hosts)
            return
        }
        if allHosts[server.id] == nil { allHosts[server.id] = .loading }
        let result: AllHostsState
        do {
            result = .ok(try await backend.fetchAllHosts())
        } catch {
            result = .failed(error.localizedDescription)
        }
        // All may have been closed, or the source paused or removed, while the request was in flight.
        guard showingAll, !Task.isCancelled, activeServer(server.id) != nil else { return }
        allHosts[server.id] = result
    }

    /// Asks the monitoring system to run a check now. Sent once; the source is refreshed a few seconds later, when the
    /// check has had time to run.
    public func recheck(_ entry: ProblemEntry) async throws {
        rechecks[entry.id] = .sending
        do {
            try await backend(for: entry.server).recheck(entry.problem)
        } catch {
            rechecks[entry.id] = nil
            throw error
        }
        rechecks[entry.id] = .accepted
        refreshAfterRecheck([entry])
    }

    /// One form for acknowledging or scheduling downtime for several rows, fetched per source. Reads the passwords of
    /// their sources. A downtime takes times in the server's own notation and time zone, so it is for one source only.
    public func prepareCommand(_ kind: CommandKind, for entries: [ProblemEntry]) async throws -> any PreparedCommand {
        let sources = entries.map(\.server).uniqued(by: \.id)
        guard !sources.isEmpty else { throw BackendError("There is nothing to send the command for.") }
        if kind == .downtime, sources.count > 1 {
            throw BackendError("Schedule downtime for one source at a time: each server has its own time zone and date notation.")
        }
        var parts: [CombinedCommand.Part] = []
        for server in sources {
            let problems = entries.filter { $0.server.id == server.id }.map(\.problem)
            parts.append(.init(source: server.name, command: try await backend(for: server).prepareCommand(kind, for: problems)))
        }
        return parts.count == 1 ? parts[0].command : CombinedCommand(kind: kind, parts: parts)
    }

    /// Whether a check can be rechecked now: its source supports it and no recheck of it is on its way.
    public func canRecheck(_ entry: ProblemEntry) -> Bool {
        entry.server.kind.capabilities.contains(.recheck) && rechecks[entry.id] == nil
    }

    public struct RecheckFailure: Sendable {
        public var entry: ProblemEntry
        public var message: String

        /// "web1/HTTP: Not allowed." per failed check, the first five of them, for an alert.
        public static func describe(_ failures: [RecheckFailure]) -> String {
            let shown = 5
            var lines = failures.prefix(shown).map {
                let problem = $0.entry.problem
                return "\(problem.service.isEmpty ? problem.host : "\(problem.host)/\(problem.service)"): \($0.message)"
            }
            if failures.count > shown { lines.append("And \(failures.count - shown) more.") }
            return lines.joined(separator: "\n")
        }
    }

    /// Rechecks several checks (or hosts) one after the other, each sent once. Checks that can't be rechecked now
    /// (`canRecheck(_:)`) are skipped. Each source is refreshed once, a few seconds after its last accepted recheck.
    /// Returns the checks that failed, with why.
    public func recheck(_ entries: [ProblemEntry]) async -> [RecheckFailure] {
        var seen: Set<String> = []
        let targets = entries.filter { canRecheck($0) && seen.insert($0.id).inserted }
        guard !targets.isEmpty else { return [] }
        for target in targets { rechecks[target.id] = .sending }
        // One backend per source, so the password is read once.
        var backends: [UUID: Result<any MonitorBackend, any Error>] = [:]
        var accepted: [ProblemEntry] = []
        var failures: [RecheckFailure] = []
        for target in targets {
            do {
                let backend = try backends[target.server.id, default: Result { try backend(for: target.server) }].get()
                backends[target.server.id] = .success(backend)
                try await backend.recheck(target.problem)
                rechecks[target.id] = .accepted
                accepted.append(target)
            } catch {
                rechecks[target.id] = nil
                failures.append(RecheckFailure(entry: target, message: error.localizedDescription))
            }
        }
        refreshAfterRecheck(accepted)
        return failures
    }

    /// Refreshes the sources of accepted rechecks once the checks have had time to run, then clears their state.
    private func refreshAfterRecheck(_ entries: [ProblemEntry]) {
        guard !entries.isEmpty else { return }
        var sources: [UUID] = []
        for entry in entries where !sources.contains(entry.server.id) { sources.append(entry.server.id) }
        Task { [weak self] in
            try? await self?.sleep(.seconds(5))
            guard let self else { return }
            for id in sources {
                if let current = self.activeServer(id) { await self.refresh(current) }
            }
            for entry in entries where self.rechecks[entry.id] == .accepted { self.rechecks[entry.id] = nil }
        }
    }

    /// The backend for a server, with its password. Used by the UI for links and commands.
    public func backend(for server: NagiosServer) throws -> any MonitorBackend {
        try server.makeBackend(password: store.password(for: server.id), session: session,
                           wireLog: debugLog ? wireLog : nil)
    }

    public func add(_ server: NagiosServer, password: String?) throws {
        try store.add(server, password: password)
        reload()
        Task { await refresh(server) }
    }

    /// Saves an edited server in place. A changed URL or type is a different system: its old status and
    /// notification baseline are dropped. An answer still in flight for the old settings is discarded.
    public func update(_ server: NagiosServer, password: String?) throws {
        let old = servers.first { $0.id == server.id }
        try store.update(server, password: password)
        lastRefresh[server.id, default: 0] += 1
        if old?.baseURL != server.baseURL || old?.kind != server.kind {
            reportedStates[server.id] = nil
            baselines[server.id] = nil
            lastAttempts[server.id] = nil
            lastSuccesses[server.id] = nil
            notificationRequests[server.id] = nil
        }
        reload()
        if let updated = activeServer(server.id) {
            Task { await refresh(updated) }
        }
    }

    /// The form for editing a server, prefilled with its settings and password.
    public func editForm(for server: NagiosServer) throws -> ServerFormModel {
        let form = ServerFormModel(editing: server, password: try store.password(for: server.id), session: session)
        form.wireLog = debugLog ? wireLog : nil
        return form
    }

    /// The add form, prefilled with a copy of a server's settings and password.
    public func duplicateForm(for server: NagiosServer) throws -> ServerFormModel {
        let form = ServerFormModel(duplicating: server, password: try store.password(for: server.id), session: session)
        form.wireLog = debugLog ? wireLog : nil
        return form
    }

    /// The servers the overview lists: all but the disabled ones.
    public var enabledServers: [NagiosServer] { servers.filter(\.enabled) }

    /// Pauses a server from now, or resumes it and checks it right away. Saved, so it survives a restart.
    public func setPaused(_ paused: Bool, for server: NagiosServer) throws {
        try store.setPaused(since: paused ? .now : nil, for: server.id)
        reload()
        if !paused, let updated = activeServer(server.id) {
            Task { await refresh(updated) }
        }
    }

    /// Turns a server on or off in the settings; off leaves it out everywhere else.
    public func setEnabled(_ enabled: Bool, for server: NagiosServer) throws {
        try store.setEnabled(enabled, for: server.id)
        reload()
        if enabled, let updated = activeServer(server.id) {
            Task { await refresh(updated) }
        }
    }

    public func delete(_ server: NagiosServer) throws {
        try store.delete(server.id)
        reload()
    }

    /// Moves all passwords to the chosen storage. See `ServerStore.setPasswordStorage(_:)`.
    public func setPasswordStorage(_ storage: PasswordStorage) throws {
        defer { reload() }
        try store.setPasswordStorage(storage)
    }

    // MARK: - Polling

    public func setPollingActive(_ active: Bool) {
        if active {
            startPolling()
        } else {
            stopPolling()
        }
    }

    /// Checks every source right away, then each at its own interval.
    public func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshAll()
            // Stopping during a request must not restore the canceled schedule.
            guard !Task.isCancelled else { return }
            self.pollLoopsRunning = true
            self.updatePollLoops()
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollLoopsRunning = false
        updatePollLoops()
    }

    public func nextPollAt(for id: UUID) -> Date? { nextPolls[id] }

    /// Starts a loop for each active source without one, and stops the loops of sources that are no longer
    /// active or whose interval changed (that one starts again with the new interval).
    private func updatePollLoops() {
        let wanted = pollLoopsRunning ? Dictionary(servers.filter(\.isActive).map { ($0.id, $0.pollInterval) },
                                                   uniquingKeysWith: { first, _ in first }) : [:]
        for (id, loop) in pollLoops where wanted[id] != loop.interval {
            loop.task.cancel()
            pollLoops[id] = nil
            nextPolls[id] = nil
        }
        for (id, interval) in wanted where pollLoops[id] == nil {
            pollLoops[id] = (interval, Task { [weak self] in await self?.pollLoop(id) })
        }
    }

    /// Checks one source every interval, counted from its last answer, so a manual refresh postpones the
    /// next check.
    private func pollLoop(_ id: UUID) async {
        // When this loop last checked the source. Counts too when that answer was discarded, or when the
        // source has no answer yet (whoever started the loop is checking it), so a source is never checked
        // again right away.
        var since = Date.now
        func lastCheck() -> Date { max(lastAttempts[id] ?? .distantPast, since) }
        while !Task.isCancelled, let server = activeServer(id) {
            let base = lastCheck()
            let due = base + server.pollInterval.seconds
            nextPolls[id] = due
            let wait = due.timeIntervalSinceNow
            if wait > 0 {
                do { try await sleep(.milliseconds(Int64(wait * 1000))) } catch { return }
            }
            guard !Task.isCancelled else { return }
            // Refreshed in the meantime: plan the next check from that answer.
            if lastCheck() != base { continue }
            nextPolls[id] = nil
            if let current = activeServer(id) { await refresh(current) }
            since = .now
            if !Task.isCancelled { lastPollCompletedAt = .now }
        }
    }

    public func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for server in servers where server.isActive {
                group.addTask { await self.refresh(server) }
            }
        }
        if !Task.isCancelled { lastPollCompletedAt = .now }
    }

    /// Server shutdown waits until the canceled poll has unwound its network requests.
    public func stopPollingAndWait() async {
        let tasks = [pollTask].compactMap { $0 } + pollLoops.values.map(\.task)
        stopPolling()
        for task in tasks { await task.value }
    }

    public func webSnapshot(now: Date = .now, redactions: [String] = []) -> WebSnapshot {
        WebSnapshot(servers: servers, states: states, lastAttempts: lastAttempts, lastSuccesses: lastSuccesses,
                    nextPollAt: nextPollAt, now: now, redactions: redactions, filter: problemFilter)
    }

    /// Refreshes the source of each of these rows once, e.g. after a command for all of them.
    public func refreshSources(of entries: [ProblemEntry]) async {
        for server in entries.map(\.server).uniqued(by: \.id) { await refresh(server) }
    }

    public func refresh(_ server: NagiosServer) async {
        guard activeServer(server.id) != nil else { return }
        if reportedStates[server.id] == nil { reportedStates[server.id] = .loading }
        let number = (lastRefresh[server.id] ?? 0) + 1
        lastRefresh[server.id] = number
        let result: ServerState
        do {
            result = .ok(try await backend(for: server).fetchStatus())
        } catch {
            result = .failed(error.localizedDescription)
        }
        // The server may have been paused, disabled or deleted while the request was in flight, or a refresh
        // that started later has taken over: its answer is the newer one, whichever arrives first.
        guard !Task.isCancelled, let current = activeServer(server.id), lastRefresh[server.id] == number else { return }
        reportedStates[server.id] = result
        lastAttempts[server.id] = .now
        guard case .ok(let status) = result else { return }
        lastSuccesses[server.id] = status.fetchedAt
        if let request = notificationRequests[server.id], request.enabled == status.notificationsEnabled {
            notificationRequests[server.id] = nil
        }
        // Apply today's rules to both snapshots so changing a rule never announces a recovery.
        let visible: (ServiceProblem) -> Bool = { !current.ignoredHosts.contains($0.host) }
        let changes = NotificationPolicy.changes(previous: baselines[server.id]?.filter(visible),
                                                 current: status.problems.filter(visible),
                                                 filter: problemFilter)
        baselines[server.id] = status.problems
        if current.notifications, !changes.isEmpty { onProblemChanges?(current, changes) }
        if showingAll { await loadAllHosts(current) }
    }

    private func activeServer(_ id: UUID) -> NagiosServer? {
        servers.first { $0.id == id && $0.isActive }
    }
}

extension MonitorModel: MCPStatusSource {
    /// Every source password and the MCP token, to keep them out of what an assistant receives.
    public func mcpSecrets() -> [String] {
        servers.compactMap { try? store.password(for: $0.id) } + [try? store.mcpToken()].compactMap { $0 }
    }
}
