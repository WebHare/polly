import PollyKit
import SwiftUI

/// A host of the All list in the hover popover: its state, its checks worst first and what can be done with it.
struct HostPopover: View {
    let host: HostChecks

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.openURL) private var openURL
    @Environment(\.pollyTheme) private var theme
    @State private var message: String?

    /// More than this and the popover would outgrow the screen; the rest is a line saying how many.
    private let shownChecks = 12

    private var capabilities: BackendCapabilities { host.server.kind.capabilities }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                StatusIcon(severity: host.worst, size: 18)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.name).font(.system(size: 17, weight: .bold))
                    Text("\(host.server.name) (\(host.server.kind.displayName))").foregroundStyle(theme.muted)
                    Text(host.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(host.worst == .ok ? theme.muted : theme.severityText(host.worst))
                }
            }
            if !host.rows.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(host.rows.prefix(shownChecks)) { row in
                        HStack(spacing: 7) {
                            StatusIcon(severity: row.state.severity, size: 12)
                            Text(row.entry.problem.service).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(row.entry.problem.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(theme.faint)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 150, alignment: .trailing)
                        }
                    }
                    if host.rows.count > shownChecks {
                        Text("And \(host.rows.count - shownChecks) more").foregroundStyle(theme.faint)
                    }
                }
                .font(.system(size: 12))
            }
            actions
        }
        .padding(14)
    }

    @ViewBuilder private var actions: some View {
        let entry = host.entry
        if capabilities.contains(.recheck) {
            Button {
                act { try await monitor.recheck(entry) }
            } label: {
                Label(monitor.rechecks[entry.id] == .sending ? "Rechecking…" : "Recheck host now", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PollyButtonStyle(vertical: 6, expands: true))
            .disabled(monitor.rechecks[entry.id] != nil)
            .help("Ask the server to run the host check now")
            if monitor.rechecks[entry.id] == .accepted {
                Text("Recheck accepted. Polly refreshes in a few seconds.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.severityText(.ok))
            }
        }
        if capabilities.contains(.links) {
            Button("\(host.server.kind.openLabel) ↗") {
                act { openURL(try monitor.backend(for: host.server).checkURL(for: entry.problem)) }
            }
            .buttonStyle(PollyLinkStyle())
            .help("Open this host on the server")
        }
        if let message {
            Text(message).foregroundStyle(theme.severityText(.critical)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func act(_ action: @escaping @MainActor () async throws -> Void) {
        message = nil
        Task {
            do { try await action() } catch { message = error.localizedDescription }
        }
    }
}
