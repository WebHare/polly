import PollyKit
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension EnvironmentValues {
    /// Opens the acknowledge or downtime form for one or more rows. The macOS panel sets it, to show the form in the
    /// panel; without it the context menu shows the form in a sheet.
    @Entry var openCommand: ((CommandKind, [ProblemEntry]) -> Void)?
}

/// The context menu of a problem or check row: Recheck now (when the source can), Acknowledge and Schedule downtime
/// (when the source takes commands), the Copy items and Ignore host. On a row that is one of several selected rows,
/// they work on the whole selection; Copy puts each row on a line of its own. Ignoring asks for confirmation first.
struct ProblemContextMenu: ViewModifier {
    let entry: ProblemEntry
    /// The selected rows, in list order, when this row is one of them.
    var selection: [ProblemEntry] = []
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.openCommand) private var openCommand
    @Environment(\.pollyTheme) private var theme
    @State private var failure: (title: String, message: String)?
    @State private var confirmingIgnore: IgnoreHostsRequest?
    /// The form shown in a sheet, where the panel doesn't show it.
    @State private var command: (any PreparedCommand)?
    @State private var commandEntries: [ProblemEntry] = []

    func body(content: Content) -> some View {
        content.contextMenu {
            if selection.count > 1 {
                let targets = selection.filter(monitor.canRecheck)
                Button("Recheck \(targets.count) selected", systemImage: "arrow.clockwise") {
                    Task {
                        let failures = await monitor.recheck(targets)
                        if !failures.isEmpty { failure = ("Could not recheck", MonitorModel.RecheckFailure.describe(failures)) }
                    }
                }
                .disabled(targets.isEmpty)
                Divider()
            } else if entry.server.kind.capabilities.contains(.recheck) {
                Button(entry.problem.service.isEmpty ? "Recheck host now" : "Recheck now", systemImage: "arrow.clockwise") {
                    Task {
                        do { try await monitor.recheck(entry) }
                        catch { failure = ("Could not recheck", error.localizedDescription) }
                    }
                }
                .disabled(monitor.rechecks[entry.id] != nil)
                Divider()
            }
            let rows = selection.count > 1 ? selection : [entry]
            let acknowledge = CommandTargets(.acknowledge, selection: rows)
            let downtime = CommandTargets(.downtime, selection: rows)
            if acknowledge.isOffered {
                Button(acknowledge.menuTitle, systemImage: "checkmark.circle") { open(acknowledge) }
                    .disabled(!acknowledge.isEnabled)
            }
            if downtime.isOffered {
                Button(downtime.menuTitle, systemImage: "moon.zzz") { open(downtime) }
                    .disabled(!downtime.isEnabled)
            }
            if acknowledge.isOffered || downtime.isOffered { Divider() }
            let several = rows.count > 1
            Button(several ? "Copy \(rows.count) names" : "Copy name", systemImage: "doc.on.doc") { copy(rows.copyName) }
            Button(several ? "Copy error messages" : "Copy error message", systemImage: "text.quote") { copy(rows.copyMessage) }
                .disabled(rows.copyMessage.isEmpty)
            Button(several ? "Copy full details of \(rows.count)" : "Copy full details", systemImage: "doc.plaintext") {
                copy(rows.copyDetails)
            }
            Divider()
            let ignore = IgnoreHostsRequest(entries: rows)
            Button("\(ignore.menuTitle)…", systemImage: "eye.slash") { confirmingIgnore = ignore }
        }
        .alert(confirmingIgnore?.title ?? "", isPresented: Binding(get: { confirmingIgnore != nil },
                                                                   set: { if !$0 { confirmingIgnore = nil } })) {
            Button("Cancel", role: .cancel) { confirmingIgnore = nil }
            Button("Ignore", role: .destructive) {
                guard let request = confirmingIgnore else { return }
                confirmingIgnore = nil
                do { try monitor.ignore(request) }
                catch { failure = ("Could not ignore host", error.localizedDescription) }
            }
        } message: { Text(confirmingIgnore?.message ?? "") }
        .alert(failure?.title ?? "", isPresented: .constant(failure != nil)) {
            Button("OK") { failure = nil }
        } message: { Text(failure?.message ?? "") }
        .sheet(isPresented: Binding { command != nil } set: { if !$0 { command = nil } }) {
            if let command {
                ScrollView {
                    CommandFormView(command: command) {
                        self.command = nil
                    } onSent: {
                        Task { await monitor.refreshSources(of: commandEntries) }
                    }
                }
                #if os(iOS)
                .font(.system(size: 15))
                .background(theme.panel)
                .presentationDetents([.medium, .large])
                .phoneThemed()
                #endif
            }
        }
    }

    private func open(_ targets: CommandTargets) {
        if let openCommand { return openCommand(targets.kind, targets.entries) }
        Task {
            do {
                command = try await monitor.prepareCommand(targets.kind, for: targets.entries)
                commandEntries = targets.entries
            }
            catch { failure = (targets.kind == .acknowledge ? "Could not acknowledge" : "Could not schedule downtime", error.localizedDescription) }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Shows that a recheck of this row is on its way or was accepted.
struct RecheckIndicator: View {
    let entryID: String
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        switch monitor.rechecks[entryID] {
        case .sending:
            ProgressView().controlSize(.mini).accessibilityLabel("Rechecking")
        case .accepted:
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.link)
                .help("Recheck accepted; Polly refreshes in a few seconds")
                .accessibilityLabel("Recheck accepted")
        case nil:
            EmptyView()
        }
    }
}

/// The overview's filter: Problems (the default), a chip per severity that has problems, and All at the far end.
struct OverviewFilterBar: View {
    let summary: MonitorSummary
    @Binding var filter: OverviewFilter
    /// The menu bar panel's small chips; the iPhone's larger ones otherwise.
    var compact = false
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        HStack(spacing: compact ? 5 : 8) {
            chip(.problems) {
                Text("Problems").fontWeight(.semibold)
                Text("\(summary.entries.count)").monospacedDigit()
            }
            ForEach(summary.groups) { group in
                chip(.severity(group.severity), toggles: true) {
                    StatusIcon(severity: group.severity, size: compact ? 12 : 14)
                    Text("\(group.entries.count)").monospacedDigit()
                }
                .accessibilityLabel("\(group.entries.count) \(group.severity.label)")
            }
            Spacer(minLength: 0)
            chip(.all) {
                Text("All").fontWeight(filter == .all ? .semibold : .regular)
                Text("\(summary.checkCount)").monospacedDigit()
            }
            .help("Every check, also the ones that are fine")
        }
    }

    /// A severity chip turns off again when tapped while selected.
    private func chip(_ value: OverviewFilter, toggles: Bool = false, @ViewBuilder label: () -> some View) -> some View {
        let selected = filter == value
        return Button {
            filter = toggles && selected ? .problems : value
        } label: {
            HStack(spacing: compact ? 4 : 5, content: label)
                .lineLimit(1)
                .fixedSize()
                .font(.system(size: compact ? 12 : 14))
                .foregroundStyle(selected ? theme.chipActiveText : theme.text)
                .padding(.horizontal, compact ? 8 : 12)
                .padding(.vertical, compact ? 2 : 6)
                .background(selected ? theme.chipActive : chipBackground, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var chipBackground: Color {
        #if os(iOS)
        theme.surface
        #else
        theme.button
        #endif
    }
}
