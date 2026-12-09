import PollyKit
import SwiftUI

/// Opens a host of the All list on the navigation stack.
struct HostRoute: Hashable {
    let id: HostChecks.ID
}

/// One host from the All list with all its checks, worst first. Tapping a check opens its detail.
struct PhoneHostScreen: View {
    let route: HostRoute

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        let list = AllChecksList(servers: monitor.servers, states: monitor.states, allHosts: monitor.allHosts)
        let host = list.sections.lazy.flatMap(\.hosts).first { $0.id == route.id }
        Group {
            if let host {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(host.server.name) · \(host.summary)")
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(0.52)
                            .textCase(.uppercase)
                            .foregroundStyle(host.worst == .ok ? theme.faint : theme.severityText(host.worst))
                            .padding(EdgeInsets(top: 12, leading: 32, bottom: 6, trailing: 32))
                        VStack(spacing: 0) {
                            ForEach(Array(host.rows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { theme.surfaceDivider.frame(height: 1) }
                                NavigationLink(value: row.entry.id) { PhoneCheckRow(row: row) }
                                    .buttonStyle(.plain)
                                    .modifier(ProblemContextMenu(entry: row.entry))
                            }
                        }
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 16)
                    }
                    .padding(.bottom, 24)
                }
                .refreshable { await monitor.refresh(host.server) }
                .navigationTitle(host.name)
            } else {
                ContentUnavailableView("Host not found", systemImage: "questionmark.circle",
                                       description: Text("The source no longer lists this host."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.screen)
        .navigationBarTitleDisplayMode(.large)
        .tint(theme.link)
    }
}

/// A host in the All list: its worst state and what its checks add up to.
struct PhoneHostRow: View {
    let host: HostChecks
    var chevron = true
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            StatusIcon(severity: host.worst, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(host.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(host.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(host.worst == .ok ? theme.faint : theme.severityText(host.worst))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if chevron { Text("›").font(.system(size: 14)).foregroundStyle(theme.muted) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A check of a host: its name, the first line of its output and how long it has been in this state.
struct PhoneCheckRow: View {
    let row: HostChecks.Row

    var body: some View {
        let problem = row.entry.problem
        TimelineView(.everyMinute) { context in
            PhoneRow(severity: row.state.severity, title: problem.service,
                     trailing: problem.since.map { "\(DurationFormatting.short(context.date.timeIntervalSince($0)))  ›" } ?? "›",
                     subtitle: problem.output + problem.stateNote)
        }
        .opacity(problem.acknowledged ? 0.55 : 1)
    }
}
