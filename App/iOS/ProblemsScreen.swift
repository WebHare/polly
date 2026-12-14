import PollyKit
import SwiftUI

/// The main iPhone screen: Polly's summary, the problems of all servers grouped by severity, or one of the
/// empty states (no servers, all quiet, server unreachable).
struct ProblemsScreen: View {
    /// Switches to the Sources tab.
    let showServers: () -> Void

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    /// What the list shows; Problems by default.
    @State private var filter: OverviewFilter = .problems
    /// The All list's search text.
    @State private var query = ""
    /// What the add form is open for; nil while it is closed.
    @State private var adding: BackendKind?

    var body: some View {
        let summary = monitor.summary
        let showsBar = !isWaitingForFirstAnswer && filter.showsFilterBar(on: summary.screen)
        let listing = showsBar && (filter == .all || summary.screen == .problems)
        // No title or toolbar: the filter chips are the first line, the tab bar says where you are.
        VStack(spacing: 0) {
            if showsBar {
                OverviewFilterBar(summary: summary, filter: $filter)
                    .padding(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            }
            ScrollView {
                if isWaitingForFirstAnswer {
                    ProgressView().padding(.top, 160)
                } else if showsBar && filter == .all {
                    allChecks
                } else {
                    switch summary.screen {
                    case .problems: problems(summary)
                    case .ok, .empty, .unreachable, .waiting: emptyState(summary)
                    }
                }
            }
            .refreshable { await monitor.refreshAll() }
        }
        // Polly's mood, faintly in the corner and not scrolling; the screens without a list show Polly in full.
        .overlay(alignment: .bottomTrailing) {
            if listing { PollyWatermark(mood: summary.mood, size: 220, overContent: true) }
        }
        .background(theme.screen)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: ProblemEntry.ID.self) { id in
            PhoneProblemDetail(entryID: id)
        }
        .navigationDestination(for: HostRoute.self) { route in
            PhoneHostScreen(route: route)
        }
        .sheet(item: $adding) { kind in ServerFormView(model: ServerFormModel(kind: kind)) }
        .onChange(of: summary.groups.map(\.severity)) { filter = filter.keeping(in: monitor.summary) }
        // Every check is only fetched while All is chosen.
        .onChange(of: filter) { Task { await monitor.setShowingAll(filter == .all) } }
    }

    /// Every enabled server is still loading for the first time, so there is nothing to say yet.
    private var isWaitingForFirstAnswer: Bool {
        let enabled = monitor.servers.filter(\.isActive)
        return !enabled.isEmpty && enabled.allSatisfy { server in
            switch monitor.states[server.id] {
            case .loading, nil: true
            default: false
            }
        }
    }

    // MARK: Problems

    private func problems(_ summary: MonitorSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(summary.groups(for: filter)) { group in
                Text(group.severity.label)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(0.52)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.severityText(group.severity))
                    .padding(EdgeInsets(top: 16, leading: 32, bottom: 6, trailing: 32))
                card {
                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { theme.surfaceDivider.frame(height: 1) }
                        NavigationLink(value: entry.id) { PhoneProblemRow(problem: entry.problem) }
                            .buttonStyle(.plain)
                            .modifier(ProblemContextMenu(entry: entry))
                    }
                }
            }
            if filter == .problems, let unreachable = summary.unreachable {
                Text("Unreachable")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(0.52)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.severityText(.unknown))
                    .padding(EdgeInsets(top: 16, leading: 32, bottom: 6, trailing: 32))
                card {
                    Button(action: showServers) {
                        PhoneRow(severity: .unknown, title: unreachable.server.name, trailing: "›",
                                 subtitle: "Can't reach \(unreachable.server.baseURL.host() ?? unreachable.server.name)",
                                 output: unreachable.message)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.bottom, 24)
    }

    // MARK: All

    private var allChecks: some View {
        let list = AllChecksList(servers: monitor.servers, states: monitor.states, allHosts: monitor.allHosts, query: query)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.faint)
                TextField("Search hosts and checks", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(theme.faint)
                }
            }
            .font(.system(size: 16))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
            ForEach(list.sections) { section in
                sectionHeader(section.server.name, color: theme.faint)
                if section.isLoading {
                    HStack(spacing: 8) { ProgressView(); Text("Fetching every check…").foregroundStyle(theme.muted) }
                        .font(.system(size: 14))
                        .padding(.horizontal, 32)
                }
                if let error = section.error {
                    Text(error)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.severityText(.critical))
                        .padding(.horizontal, 32)
                }
                if !section.hosts.isEmpty {
                    card {
                        ForEach(Array(section.hosts.enumerated()), id: \.element.id) { index, host in
                            if index > 0 { theme.surfaceDivider.frame(height: 1) }
                            // While searching, the matching checks are listed under their host straight away.
                            if query.isEmpty {
                                NavigationLink(value: HostRoute(id: host.id)) { PhoneHostRow(host: host) }
                                    .buttonStyle(.plain)
                            } else {
                                PhoneHostRow(host: host, chevron: false)
                                ForEach(host.rows) { row in
                                    NavigationLink(value: row.entry.id) { PhoneCheckRow(row: row) }
                                        .buttonStyle(.plain)
                                        .modifier(ProblemContextMenu(entry: row.entry))
                                }
                            }
                        }
                    }
                }
            }
            if list.sections.isEmpty {
                Text(query.isEmpty ? "Nothing to list." : "No host or check matches “\(query)”.")
                    .font(.system(size: 15))
                    .foregroundStyle(theme.muted)
                    .padding(32)
            }
        }
        .padding(.bottom, 24)
    }

    private func sectionHeader(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .tracking(0.52)
            .textCase(.uppercase)
            .foregroundStyle(color)
            .padding(EdgeInsets(top: 16, leading: 32, bottom: 6, trailing: 32))
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
    }

    // MARK: Empty states

    private func emptyState(_ summary: MonitorSummary) -> some View {
        VStack(spacing: 10) {
            PollyMascot(mood: summary.screen == .empty ? .ok : summary.mood, size: 168)
            switch summary.screen {
            case .empty:
                Text(summary.headline).font(.system(size: 26, weight: .bold)).padding(.top, 14)
                Text(summary.allDisabled ? "Turn a source on in Sources, or add one, and Polly starts polling right away."
                                         : "Add a Nagios server, a URL or a feed and Polly starts polling right away.")
                    .font(.system(size: 14)).foregroundStyle(theme.faint).lineSpacing(6).padding(.top, 8)
                Menu("Add source…") {
                    Button("Nagios Server…", systemImage: "server.rack") { adding = .nagios }
                    Button("Icinga Server…", systemImage: "server.rack") { adding = .icingaAPI }
                    Button("URL…", systemImage: "globe") { adding = .url }
                }
                .menuStyle(.button)
                .font(.system(size: 17, weight: .semibold))
                .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 22, vertical: 14, radius: 14))
                .padding(.top, 10)
            case .waiting:
                Text(summary.headline).font(.system(size: 26, weight: .bold)).padding(.top, 14)
                Text(summary.isPaused ? "Resume a source in Sources and Polly starts checking again." : "Waiting for the first answer.")
                    .font(.system(size: 14)).foregroundStyle(theme.faint).lineSpacing(6).padding(.top, 8)
            case .unreachable:
                Text(summary.headline).font(.system(size: 26, weight: .bold)).padding(.top, 14)
                Text("\(summary.unreachable?.message ?? "") Polly keeps trying every \((summary.unreachable?.server.pollInterval ?? .default).shortLabel).")
                    .font(.system(size: 14)).foregroundStyle(theme.faint).lineSpacing(6).padding(.top, 8)
                HStack(spacing: 8) {
                    Button("Retry now") { Task { await monitor.refreshAll() } }
                        .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 16, vertical: 9, radius: 10))
                    Button("Edit source…") {
                        monitor.editRequest = summary.unreachable?.server.id
                        showServers()
                    }
                        .buttonStyle(PollyButtonStyle(horizontal: 16, vertical: 9, radius: 10))
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.top, 10)
            case .ok, .problems:
                Text("Polly is quiet.").font(.system(size: 26, weight: .bold)).padding(.top, 14)
                Text("Go back to sleep.").font(.system(size: 20)).foregroundStyle(theme.muted)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(summary.quietDetail(now: context.date))
                }
                .font(.system(size: 14))
                .foregroundStyle(theme.faint)
                .lineSpacing(6)
                .padding(.top, 8)
                if summary.screen == .ok {
                    // Centered in the room between the text and the tab bar.
                    DidYouKnowTicker(large: true)
                        // A little wider than the text above, so the longer tips fit on one line.
                        .padding(.horizontal, -24)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(EdgeInsets(top: 70, leading: 40, bottom: 24, trailing: 40))
        .frame(maxWidth: .infinity)
        .modifier(FillsVisibleHeight(active: summary.screen == .ok))
    }
}

/// The quiet screen fills the visible height, so the tip below its text has room to be centered in.
private struct FillsVisibleHeight: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.containerRelativeFrame(.vertical, alignment: .top)
        } else {
            content
        }
    }
}

/// One problem in the list: host, age, service and the first line of the check output.
struct PhoneProblemRow: View {
    let problem: ServiceProblem

    var body: some View {
        TimelineView(.everyMinute) { context in
            PhoneRow(severity: problem.severity, title: problem.host,
                     trailing: problem.since.map { "\(DurationFormatting.short(context.date.timeIntervalSince($0)))  ›" } ?? "›",
                     subtitle: problem.title + problem.stateNote, output: problem.output)
        }
        .opacity(problem.acknowledged ? 0.55 : 1)
    }
}

/// The row layout of the iPhone list: status icon, then title with a trailing note, a second line and
/// monospaced output.
struct PhoneRow: View {
    let severity: Severity
    let title: String
    let trailing: String
    let subtitle: String
    var output = ""
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StatusIcon(severity: severity, size: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(trailing).font(.system(size: 14)).foregroundStyle(theme.muted).lineLimit(1).fixedSize()
                }
                Text(subtitle).font(.system(size: 14)).foregroundStyle(theme.secondary)
                if !output.isEmpty {
                    Text(output)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(theme.faint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
