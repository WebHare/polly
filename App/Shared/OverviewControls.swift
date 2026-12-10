import PollyKit
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The context menu of a problem or check row: Recheck now (when the source can), the Copy items and Ignore host.
struct ProblemContextMenu: ViewModifier {
    let entry: ProblemEntry
    @Environment(MonitorModel.self) private var monitor
    @State private var failure: (title: String, message: String)?

    func body(content: Content) -> some View {
        content.contextMenu {
            if entry.server.kind.capabilities.contains(.recheck) {
                Button(entry.problem.service.isEmpty ? "Recheck host now" : "Recheck now", systemImage: "arrow.clockwise") {
                    Task {
                        do { try await monitor.recheck(entry) }
                        catch { failure = ("Could not recheck", error.localizedDescription) }
                    }
                }
                .disabled(monitor.rechecks[entry.id] != nil)
                Divider()
            }
            Button("Copy name", systemImage: "doc.on.doc") { copy(entry.copyName) }
            Button("Copy error message", systemImage: "text.quote") { copy(entry.copyMessage) }
                .disabled(entry.copyMessage.isEmpty)
            Button("Copy full details", systemImage: "doc.plaintext") { copy(entry.copyDetails) }
            Divider()
            Button("Ignore host \(entry.problem.host)", systemImage: "eye.slash") {
                do { try monitor.setIgnored(true, host: entry.problem.host, for: entry.server.id) }
                catch { failure = ("Could not ignore host", error.localizedDescription) }
            }
        }
        .alert(failure?.title ?? "", isPresented: .constant(failure != nil)) {
            Button("OK") { failure = nil }
        } message: { Text(failure?.message ?? "") }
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
