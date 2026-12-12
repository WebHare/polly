import AppKit
import PollyKit
import SwiftUI

/// Icon shown in the macOS menu bar; see `MenuBarIcon` for how each state looks.
struct MenuBarLabel: View {
    let monitor: MonitorModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    /// The menu bar's own appearance, which follows the wallpaper rather than the app.
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let summary = monitor.summary
        Image(nsImage: MenuBarIcon.image(mood: summary.mood, badge: summary.badge, paused: summary.paused,
                                         darkMenuBar: colorScheme == .dark))
            .accessibilityLabel(summary.paused == 0 ? summary.headline
                                : "\(summary.headline), \(summary.paused) paused")
            .onAppear {
                // Apply the saved Dock icon setting at launch (the label appears once, when the app starts).
                DockIcon.apply(monitor.showDockIcon, activate: false)
                // The label lives as long as the app, so it's a convenient place to hand `openWindow` to the delegate.
                appDelegate.openServersWindow = { [openWindow] in
                    openWindow(id: WindowID.servers)
                    NSApplication.shared.activate()
                }
                // The settings show what the link asks for: the add form, the existing source or the problem.
                appDelegate.openLink = { [openWindow, monitor] url in
                    monitor.open(url)
                    openWindow(id: WindowID.servers)
                    NSApplication.shared.activate()
                }
            }
    }
}

/// The popover that opens from the menu bar icon: the problem overview, sliding to one problem's detail.
struct MenuBarContentView: View {
    /// Panel size chosen by the user by dragging the panel edges. A height of 0 means "fit the content".
    @AppStorage("menuPanelWidth") private var panelWidth: Double = 360
    @AppStorage("menuPanelHeight") private var panelHeight: Double = 0
    @State private var currentHeight: CGFloat = 0

    var body: some View {
        PopoverContent(userSized: panelHeight > 0)
            .frame(width: panelWidth, height: panelHeight > 0 ? panelHeight : nil)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { currentHeight = $0 }
            // The panel is resized at its bottom only: the edge changes the height, the bottom-right corner both. Not
            // the window's own resizing, which also moves the top edge away from the menu bar. A double-click on
            // either fits the panel to its content again.
            .overlay(alignment: .bottom) {
                PanelResizer(mode: .height, size: size, resize: resize, fit: fit).frame(height: 8).frame(maxWidth: .infinity)
            }
            .overlay(alignment: .bottomTrailing) {
                PanelResizer(mode: .corner, size: size, resize: resize, fit: fit).frame(width: 14, height: 14)
            }
            .pollyThemed()
    }

    private func fit() { panelHeight = 0 }

    private func size() -> CGSize { CGSize(width: panelWidth, height: currentHeight) }

    private func resize(to size: CGSize) {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        panelWidth = min(max(280, size.width), screen.width / 2)
        panelHeight = min(max(120, size.height), screen.height - 20)
    }
}

private struct PopoverContent: View {
    let userSized: Bool

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @Environment(\.pollyTheme) private var theme
    @State private var listContentHeight: CGFloat = 0
    @State private var selectedID: String?
    /// What the selected problem's server supports, resolved before the detail appears so its buttons are part
    /// of the slide-in instead of popping in after it.
    @State private var selectedCapabilities: Result<BackendCapabilities, any Error> = .success([])
    @State private var selectedSourceID: UUID?
    /// What the overview lists; Problems whenever the panel is created.
    @State private var filter: OverviewFilter = .problems
    /// The All list's search text.
    @State private var query = ""
    /// Hosts opened in the All list.
    @State private var expandedHosts: Set<HostChecks.ID> = []
    /// The rows selected in the list, to recheck them together.
    @State private var selection = ListSelection()
    /// Which row shows its details in the popover beside the panel.
    @State private var hover = HoverPopovers()
    /// The form to open with the detail, when the popover's Acknowledge or downtime button opened it.
    @State private var selectedCommand: CommandKind?
    /// Acknowledge or downtime for several selected rows, opened from the context menu.
    @State private var batch: (kind: CommandKind, entries: [ProblemEntry])?
    @State private var recheckFailure: String?

    /// Auto-sized list grows with its content up to about a quarter of the screen.
    private var autoListHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return min(listContentHeight, max(200, screenHeight / 4))
    }

    var body: some View {
        let summary = monitor.summary
        let allChecks = filter == .all && filter.showsFilterBar(on: summary.screen) ? AllChecksList(servers: monitor.servers, states: monitor.states,
                                                       allHosts: monitor.allHosts, query: query) : nil
        // What the detail steps through: the checks in the All list, otherwise the problems the filter shows.
        let entries = allChecks?.entries ?? summary.groups(for: filter).flatMap(\.entries)
        // What can be selected, in list order: the problems, or the hosts of All with the checks of the open ones.
        let rows = allChecks?.visibleRows(open: isOpen) ?? entries
        ZStack {
            if let index = entries.firstIndex(where: { $0.id == selectedID }) {
                ProblemDetailView(entry: entries[index], position: index + 1, total: entries.count,
                                  backTitle: filter == .all ? "All" : "Problems", capabilities: selectedCapabilities,
                                  initialCommand: selectedCommand) {
                    select(nil)
                } step: { offset in
                    select(entries[(index + offset + entries.count) % entries.count])
                }
                // A new identity per problem, so stepping resets the form and the fetched capabilities.
                .id(entries[index].id)
                .transition(.move(edge: .trailing))
            } else if let batch {
                BatchCommandView(kind: batch.kind, entries: batch.entries, backTitle: filter == .all ? "All" : "Problems") {
                    self.batch = nil
                }
                .transition(.move(edge: .trailing))
            } else if let server = monitor.servers.first(where: { $0.id == selectedSourceID }) {
                SourceDetailView(server: server, capabilities: selectedCapabilities) { selectSource(nil) }
                    .id(server.id)
                    .transition(.move(edge: .trailing))
            } else {
                overview(summary, allChecks: allChecks, rows: rows)
                    .environment(\.openCommand) { kind, entries in openCommand(kind, for: entries) }
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: selectedID == nil && selectedSourceID == nil && batch == nil)
        .background(theme.panel)
        .clipped()
        .onChange(of: summary.groups.map(\.severity)) { filter = filter.keeping(in: monitor.summary) }
        // Rows that are no longer listed (fixed, filtered out, a host closed) leave the selection.
        .onChange(of: rows.map(\.id)) { selection.keep(only: $1) }
        .onChange(of: filter) { selection.clear() }
        .alert("Could not recheck", isPresented: Binding(get: { recheckFailure != nil }, set: { if !$0 { recheckFailure = nil } })) {
            Button("OK") { recheckFailure = nil }
        } message: { Text(recheckFailure ?? "") }
        // Every check is only fetched while the All list is open.
        .onChange(of: filter) { Task { await monitor.setShowingAll(filter == .all) } }
        .onAppear { Task { await monitor.setShowingAll(filter == .all) } }
        .onDisappear {
            hover.dismiss()
            Task { await monitor.setShowingAll(false) }
        }
    }

    /// Creating a backend reads the password, so only do that for a problem that is actually opened.
    private func select(_ entry: ProblemEntry?) {
        if let entry {
            selectedCapabilities = Result { try monitor.backend(for: entry.server).capabilities }
            hover.dismiss()
        }
        selectedCommand = nil
        selectedID = entry?.id
    }

    /// The popover's Acknowledge and downtime buttons: the form needs the keyboard, so it opens in the panel.
    private func open(_ entry: ProblemEntry, command: CommandKind) {
        select(entry)
        selectedCommand = command
    }

    /// The context menu's Acknowledge and downtime: the form for the row, or for all the selected rows, in the panel.
    /// Also for one row, as a host in All has no detail to open it in.
    private func openCommand(_ kind: CommandKind, for entries: [ProblemEntry]) {
        hover.dismiss()
        batch = (kind, entries)
    }

    private func selectSource(_ server: NagiosServer?) {
        if let server {
            selectedCapabilities = Result { try monitor.backend(for: server).capabilities }
            hover.dismiss()
        }
        selectedSourceID = server?.id
    }

    private func isOpen(_ host: HostChecks) -> Bool { !query.isEmpty || expandedHosts.contains(host.id) }

    private func toggle(_ host: HostChecks) {
        if expandedHosts.contains(host.id) { expandedHosts.remove(host.id) } else { expandedHosts.insert(host.id) }
    }

    /// A click selects the row, Command-click adds or removes it, Shift-click adds a range; a double-click opens it.
    private func click(_ entry: ProblemEntry, in rows: [ProblemEntry], open: () -> Void) {
        let ids = rows.map(\.id)
        if (NSApp.currentEvent?.clickCount ?? 1) > 1 {
            selection.clear()
            selection.click(entry.id, .plain, in: ids)
            open()
            return
        }
        let keys = NSEvent.modifierFlags
        selection.click(entry.id, ListSelection.Click(command: keys.contains(.command), shift: keys.contains(.shift)), in: ids)
    }

    /// The selected rows, for the context menu of a row that is one of them.
    private func menuSelection(_ entry: ProblemEntry, in rows: [ProblemEntry]) -> [ProblemEntry] {
        selection.ids.contains(entry.id) ? rows.filter { selection.ids.contains($0.id) } : []
    }

    private func recheck(_ targets: [ProblemEntry]) {
        Task {
            let failures = await monitor.recheck(targets)
            if !failures.isEmpty { recheckFailure = MonitorModel.RecheckFailure.describe(failures) }
        }
    }

    private func overview(_ summary: MonitorSummary, allChecks: AllChecksList?, rows: [ProblemEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if filter.showsFilterBar(on: summary.screen) {
                OverviewFilterBar(summary: summary, filter: $filter, compact: true)
                    .padding(EdgeInsets(top: 9, leading: 10, bottom: 7, trailing: 10))
                if allChecks != nil { searchField }
                theme.divider.frame(height: 1)
            }
            if let allChecks {
                list(mood: summary.mood) { allList(allChecks, rows: rows) }
            } else if summary.screen == .problems {
                list(mood: summary.mood) { problemGroups(summary.groups(for: filter), rows: rows) }
            } else {
                hero(summary)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: userSized ? .infinity : nil, alignment: .top)
            }
            if !selection.isEmpty {
                selectionBar(rows.filter { selection.ids.contains($0.id) })
            }
            if !monitor.enabledServers.isEmpty {
                theme.divider.frame(height: 1)
                servers
            }
            footer(summary)
        }
    }

    /// A scrolling list that grows with its content up to `autoListHeight`, with Polly faintly in the corner: the mood
    /// without a header taking room. Polly stays put while the list scrolls.
    private func list(mood: MonitorSummary.Mood, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            content()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listContentHeight = $0 }
        }
        .frame(height: userSized ? nil : autoListHeight)
        .frame(maxHeight: userSized ? .infinity : nil)
        .background(alignment: .bottomTrailing) { PollyWatermark(mood: mood) }
        .clipped()
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.faint)
            TextField("Search hosts and checks", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.faint)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(theme.field, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.fieldBorder, lineWidth: 1))
        .padding(EdgeInsets(top: 0, leading: 10, bottom: 7, trailing: 10))
    }

    /// Every check per source and host; a host opens with its arrow or a double-click, and all of them while searching.
    private func allList(_ list: AllChecksList, rows: [ProblemEntry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(list.sections) { section in
                Text(section.server.name)
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.66)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.faint)
                    .padding(EdgeInsets(top: 8, leading: 8, bottom: 4, trailing: 8))
                if section.isLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Fetching every check…").foregroundStyle(theme.muted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                if let error = section.error {
                    Text(error)
                        .foregroundStyle(theme.severityText(.critical))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                ForEach(section.hosts) { host in
                    let hostOpen = isOpen(host)
                    HostRow(host: host, open: hostOpen, selected: selection.ids.contains(host.entry.id),
                            selection: menuSelection(host.entry, in: rows)) {
                        click(host.entry, in: rows) { toggle(host) }
                    } toggle: {
                        toggle(host)
                    }
                    .hoverPopover(id: host.entry.id, hover: hover) { HostPopover(host: host) }
                    if hostOpen {
                        ForEach(host.rows) { row in
                            CheckRow(row: row, selected: selection.ids.contains(row.id),
                                     selection: menuSelection(row.entry, in: rows)) {
                                click(row.entry, in: rows) { select(row.entry) }
                            }
                            .hoverPopover(id: row.id, hover: hover) {
                                ProblemDetailView(popoverFor: row.entry) { open(row.entry, command: $0) }
                            }
                        }
                    }
                }
            }
            if list.sections.isEmpty {
                Text(query.isEmpty ? "Nothing to list." : "No host or check matches “\(query)”.")
                    .foregroundStyle(theme.muted)
                    .padding(8)
            }
        }
        .padding(EdgeInsets(top: 0, leading: 6, bottom: 6, trailing: 6))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func problemGroups(_ groups: [MonitorSummary.Group], rows: [ProblemEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                HStack(spacing: 6) {
                    Text(group.severity.label).foregroundStyle(theme.severityText(group.severity))
                    Text("\(group.entries.count)").fontWeight(.semibold).foregroundStyle(theme.faint)
                }
                .font(.system(size: 11, weight: .bold))
                .tracking(0.66)
                .textCase(.uppercase)
                .padding(EdgeInsets(top: 8, leading: 8, bottom: 4, trailing: 8))
                ForEach(group.entries) { entry in
                    ProblemRow(entry: entry, selected: selection.ids.contains(entry.id),
                               selection: menuSelection(entry, in: rows)) {
                        click(entry, in: rows) { select(entry) }
                    }
                    .hoverPopover(id: entry.id, hover: hover) {
                        ProblemDetailView(popoverFor: entry) { open(entry, command: $0) }
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 4, leading: 6, bottom: 6, trailing: 6))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hero(_ summary: MonitorSummary) -> some View {
        VStack(spacing: 8) {
            PollyMascot(mood: summary.mood, size: 96)
            Text(summary.headline)
                .font(.system(size: 15, weight: .bold))
                .padding(.top, 6)
            heroDetail(summary)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            // Nothing to retry while every source is paused; resuming is in each source's detail.
            if summary.screen != .ok && !summary.isPaused {
                HStack(spacing: 8) {
                    if summary.allDisabled {
                        Button("Settings…") { showSettings() }
                            .buttonStyle(PollyButtonStyle(kind: .primary, radius: 6))
                    } else if summary.screen == .empty {
                        Button("Add source…") { showSettings() }
                            .buttonStyle(PollyButtonStyle(kind: .primary, radius: 6))
                    } else {
                        Button("Retry now") { Task { await monitor.refreshAll() } }
                            .buttonStyle(PollyButtonStyle(kind: .primary, radius: 6))
                        Button("Edit source…") {
                            monitor.editRequest = summary.unreachable?.server.id
                            showSettings()
                        }
                            .buttonStyle(PollyButtonStyle(radius: 6))
                    }
                }
                .padding(.top, 6)
            }
            // Only when all is quiet; centered in the room the panel has left below the text.
            if summary.screen == .ok {
                DidYouKnowTicker()
                    .padding(.top, 14)
                    .frame(maxHeight: .infinity)
            }
        }
        .multilineTextAlignment(.center)
        .padding(EdgeInsets(top: 22, leading: 28, bottom: summary.screen == .ok ? 22 : 18, trailing: 28))
    }

    @ViewBuilder private func heroDetail(_ summary: MonitorSummary) -> some View {
        switch summary.screen {
        case .empty:
            Text(summary.allDisabled ? "Turn a source on in Settings and Polly starts checking it."
                                     : "Add a Nagios server, a URL or a feed and Polly starts polling right away.")
        case .unreachable:
            Text("\(summary.unreachable?.message ?? "") Polly keeps trying every \((summary.unreachable?.server.pollInterval ?? .default).shortLabel).")
        case .waiting:
            Text(summary.isPaused ? "Open a source below and switch on Check in Polly to start checking again."
                                  : "Waiting for the first answer.")
        case .ok, .problems:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                // The earliest next check of any source; a source's next check is only planned once its
                // running one has finished.
                let wait = monitor.nextPollAt?.timeIntervalSince(context.date) ?? 0
                Text("\(summary.hosts) hosts and \(summary.services) services are fine. "
                     + (wait >= 1 ? "Polly checks again \(DurationFormatting.until(wait))." : "Polly is checking now."))
            }
        }
    }

    private var servers: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sources")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.66)
                .textCase(.uppercase)
                .foregroundStyle(theme.faint)
                .padding(EdgeInsets(top: 6, leading: 8, bottom: 4, trailing: 8))
            // Disabled sources are left out; paused ones say so in their line.
            ForEach(monitor.enabledServers) { server in
                SourceRow(server: server, state: monitor.states[server.id], filter: monitor.problemFilter) { selectSource(server) }
                    .hoverPopover(id: "source/\(server.id)", hover: hover) {
                        SourceDetailView(server: server, capabilities: .success(server.kind.capabilities), back: nil)
                    }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What can be done with the selected rows: recheck those whose source can, now.
    private func selectionBar(_ selected: [ProblemEntry]) -> some View {
        let targets = selected.filter(monitor.canRecheck)
        return VStack(spacing: 0) {
            theme.divider.frame(height: 1)
            HStack(spacing: 6) {
                Text("\(selected.count) selected")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(theme.muted)
                Spacer()
                Button("Clear") { selection.clear() }
                    .buttonStyle(PollyButtonStyle(horizontal: 10, vertical: 3, radius: 6))
                Button { recheck(targets) } label: {
                    Label("Recheck \(targets.count)", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 10, vertical: 3, radius: 6))
                .disabled(targets.isEmpty)
                .help(targets.isEmpty ? "None of these can be rechecked now" : "Ask the monitoring system to run these checks now")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func footer(_ summary: MonitorSummary) -> some View {
        VStack(spacing: 0) {
            theme.divider.frame(height: 1)
            HStack(spacing: 6) {
                Group {
                    Button("Refresh") { Task { await monitor.refreshAll() } }
                    Button("Settings…") { showSettings() }
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                }
                .buttonStyle(PollyButtonStyle(horizontal: 10, vertical: 3, radius: 6))
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(footNote(summary, now: context.date))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(theme.faint)
                }
                // The name, as a quiet link to where Polly comes from. Kept clear of the resize corner.
                Button { openURL(PollyLinks.repository) } label: {
                    Text("Polly").fontWeight(.bold)
                        + Text(BuildInfo.current.version.map { " \($0)" } ?? "").monospacedDigit()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.faint)
                .help("Polly on GitHub")
                    .padding(.trailing, 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if let line = BuildInfo.current.localBuildLine() {
                Text(line)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(theme.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
        .background(theme.footer)
    }

    private func footNote(_ summary: MonitorSummary, now: Date) -> String {
        switch summary.screen {
        case .empty:
            return summary.allDisabled ? "All sources disabled" : "No sources"
        case .waiting:
            return summary.isPaused ? "Paused" : "Checking…"
        case .unreachable:
            guard let id = summary.unreachable?.server.id, let next = monitor.nextPollAt(for: id) else { return "" }
            return "Retrying \(DurationFormatting.until(next.timeIntervalSince(now)))"
        case .ok, .problems:
            // When each source was last refreshed is in its detail.
            return ""
        }
    }

    private func showSettings() {
        openWindow(id: WindowID.servers)
        // We're an LSUIElement (agent) app, so explicitly bring the window to the front.
        NSApplication.shared.activate()
    }
}

enum PollyLinks {
    /// Where Polly is developed.
    static let repository = URL(string: "https://github.com/WebHare/polly")!
}

/// A source in the panel's list; clicking it opens its detail.
private struct SourceRow: View {
    let server: NagiosServer
    let state: MonitorModel.ServerState?
    let filter: ProblemFilter
    let open: () -> Void
    @Environment(\.pollyTheme) private var theme
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                ServerStateIcon(server: server, state: state, size: 15)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).fontWeight(.semibold) + Text("  \(server.kind.displayName)").foregroundStyle(theme.faint)
                    ServerLineText(server: server, state: state, filter: filter)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovered ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct ProblemRow: View {
    let entry: ProblemEntry
    var selected = false
    /// The selected rows, when this row is one of them, for the context menu.
    var selection: [ProblemEntry] = []
    let open: () -> Void
    @Environment(\.pollyTheme) private var theme
    @State private var hovered = false

    var body: some View {
        let problem = entry.problem
        Button(action: open) {
            HStack(spacing: 8) {
                StatusIcon(severity: problem.severity, size: 15)
                (Text(problem.host).fontWeight(.semibold) + Text("  \(problem.title)").foregroundStyle(theme.muted))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RecheckIndicator(entryID: entry.id)
                if problem.acknowledged {
                    tag("ACK")
                }
                if problem.downtimeDepth > 0 {
                    Image(systemName: "moon.zzz").font(.system(size: 11)).foregroundStyle(theme.muted)
                        .help("In scheduled downtime").accessibilityLabel("In scheduled downtime")
                }
                if let since = problem.since {
                    ProblemAge(since: since)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .opacity(problem.acknowledged ? 0.55 : 1)
            .background(selected ? theme.rowSelected : hovered ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("problem-\(entry.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(ProblemContextMenu(entry: entry, selection: selection))
        .onHover { hovered = $0 }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(theme.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(theme.border, lineWidth: 1))
    }
}

/// A host in the All list: its worst state and what its checks add up to. Its arrow opens or closes it.
private struct HostRow: View {
    let host: HostChecks
    let open: Bool
    var selected = false
    var selection: [ProblemEntry] = []
    let click: () -> Void
    let toggle: () -> Void
    @Environment(\.pollyTheme) private var theme
    @State private var hovered = false

    var body: some View {
        Button(action: click) {
            HStack(spacing: 7) {
                Button(open ? "Close \(host.name)" : "Open \(host.name)", systemImage: "chevron.right", action: toggle)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.faint)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 14, height: 16)
                    .contentShape(Rectangle())
                    .padding(.horizontal, -2)
                StatusIcon(severity: host.worst, size: 15)
                Text(host.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(host.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(host.worst == .ok ? theme.muted : theme.severityText(host.worst))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? theme.rowSelected : hovered ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(host.name), \(host.summary)")
        .accessibilityValue(open ? "Open" : "Closed")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(ProblemContextMenu(entry: host.entry, selection: selection))
        .onHover { hovered = $0 }
    }
}

/// A check under its host in the All list; a double-click opens it in the detail.
private struct CheckRow: View {
    let row: HostChecks.Row
    var selected = false
    var selection: [ProblemEntry] = []
    let open: () -> Void
    @Environment(\.pollyTheme) private var theme
    @State private var hovered = false

    var body: some View {
        let problem = row.entry.problem
        Button(action: open) {
            HStack(spacing: 8) {
                StatusIcon(severity: row.state.severity, size: 12)
                Text(problem.service).lineLimit(1)
                Spacer(minLength: 8)
                Text(problem.output)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 130, alignment: .trailing)
                RecheckIndicator(entryID: row.entry.id)
                if problem.acknowledged {
                    Text("ACK").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.muted)
                }
                if let since = problem.since {
                    ProblemAge(since: since)
                }
            }
            .padding(EdgeInsets(top: 3, leading: 33, bottom: 3, trailing: 8))
            .opacity(problem.acknowledged ? 0.55 : 1)
            .background(selected ? theme.rowSelected : hovered ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(ProblemContextMenu(entry: row.entry, selection: selection))
        .onHover { hovered = $0 }
    }
}

/// "3m" / "2h" / "3d" since the issue started; hover for the exact duration and local start time.
private struct ProblemAge: View {
    let since: Date
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        TimelineView(.everyMinute) { context in
            let age = context.date.timeIntervalSince(since)
            Text(DurationFormatting.short(age))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(theme.muted)
                .frame(minWidth: 26, alignment: .trailing)
                .help("\(DurationFormatting.long(age))\nSince \(since.formatted(date: .abbreviated, time: .standard))")
        }
    }
}

/// A resize handle at the bottom of the panel. Done in AppKit: a cursor-update tracking area gets the resize pointer
/// right also when the pointer comes in from outside the panel, where a SwiftUI hover loses against the window
/// resetting the pointer.
private struct PanelResizer: NSViewRepresentable {
    enum Mode { case height, corner }

    var mode: Mode
    /// The panel's size now.
    var size: () -> CGSize
    var resize: (CGSize) -> Void
    /// Sizes the panel to its content again (double-click).
    var fit: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.mode = mode
        view.size = size
        view.resize = resize
        view.fit = fit
    }

    final class HandleView: NSView {
        var mode = Mode.height
        var size: () -> CGSize = { .zero }
        var resize: (CGSize) -> Void = { _ in }
        var fit: () -> Void = {}
        /// The pointer on screen and the panel's size when the drag started.
        private var start: (mouse: NSPoint, size: CGSize)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func cursorUpdate(with event: NSEvent) {
            cursor.set()
        }

        private var cursor: NSCursor {
            switch mode {
            case .height: return .resizeUpDown
            case .corner:
                if #available(macOS 15, *) { return .frameResize(position: .bottomRight, directions: .all) }
                return .crosshair
            }
        }

        // The panel isn't key while the pointer is elsewhere; the first click must already grab the edge.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                start = nil
                fit()
                return
            }
            start = (NSEvent.mouseLocation, size())
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            cursor.set()
            let mouse = NSEvent.mouseLocation
            // Screen coordinates run upwards, so moving down makes the panel taller.
            let height = start.size.height + start.mouse.y - mouse.y
            let width = mode == .corner ? start.size.width + mouse.x - start.mouse.x : start.size.width
            resize(CGSize(width: width, height: height))
        }

        override func mouseUp(with event: NSEvent) {
            start = nil
        }
    }
}
