import PollyKit
import SwiftUI

/// Acknowledge or downtime from a row's context menu, in the panel: for the row, or for all the selected rows. Fetches
/// the forms of every row, then shows one form for all of them.
struct BatchCommandView: View {
    let kind: CommandKind
    let entries: [ProblemEntry]
    /// The list "‹" goes back to: "Problems" or "All".
    let backTitle: String
    let back: () -> Void

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    @State private var command: (any PreparedCommand)?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Button("‹ \(backTitle)", action: back).keyboardShortcut(.cancelAction)
                }
                .buttonStyle(PollyLinkStyle())
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                theme.divider.frame(height: 1)
            }
            if let command {
                CommandFormView(command: command, onClose: back) {
                    Task { await monitor.refreshSources(of: entries) }
                }
            } else if let message {
                Text(message)
                    .foregroundStyle(theme.severityText(.critical))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(entries.count == 1 ? "Fetching the form…" : "Fetching the forms for \(entries.count) checks…").foregroundStyle(theme.muted)
                }
                .padding(14)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            do { command = try await monitor.prepareCommand(kind, for: entries) }
            catch { message = error.localizedDescription }
        }
    }
}
