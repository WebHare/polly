import PollyKit
import SwiftUI

struct IgnoredHostsView: View {
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ignored Hosts").font(.system(size: 20, weight: .bold))
            Text("Hide problems and notifications for these hosts on this device.")
                .foregroundStyle(theme.muted)
            if monitor.servers.isEmpty {
                Text("Add a source to ignore hosts.").foregroundStyle(theme.muted)
            }
            ForEach(monitor.servers) { server in
                IgnoredSourceHosts(server: server)
                    .id(server.baseURL)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IgnoredSourceHosts: View {
    let server: NagiosServer
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    @State private var inventory: Set<String>?
    @State private var loadError: String?
    @State private var retry = 0
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(server.name).font(.headline)
            if server.ignoredHosts.isEmpty {
                Text("No ignored hosts.").foregroundStyle(theme.muted)
            }
            ForEach(server.ignoredHosts.sorted(), id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Button("Restore") { save(name, ignored: false) }
                        .accessibilityLabel("Restore \(name)")
                }
            }
            if !server.isActive {
                Text("Enable monitoring for this source to choose a host.").foregroundStyle(theme.muted)
            } else if let loadError {
                Text(loadError).foregroundStyle(theme.muted)
                Button("Retry") { retry += 1 }
            } else if let inventory {
                let choices = server.availableHosts(in: inventory)
                if choices.isEmpty {
                    Text("No more hosts to ignore.").foregroundStyle(theme.muted)
                } else {
                    Menu("Choose host to ignore…") {
                        ForEach(choices, id: \.self) { name in
                            Button(name) { save(name, ignored: true) }
                        }
                    }
                }
            } else {
                ProgressView("Loading hosts…").controlSize(.small)
            }
        }
        .onChange(of: server.isActive) { retry += 1 }
        .task(id: retry) {
            guard server.isActive else { return }
            inventory = nil
            loadError = nil
            do {
                let names = try await monitor.backend(for: server).fetchHostNames()
                if !Task.isCancelled { inventory = names }
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
        .padding(14)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10))
        .alert("Could not save ignored hosts", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func save(_ name: String, ignored: Bool) {
        do {
            try monitor.setIgnored(ignored, host: name, for: server.id)
        } catch { errorMessage = error.localizedDescription }
    }
}

struct IgnoreHostMenu: ViewModifier {
    let entry: ProblemEntry
    @Environment(MonitorModel.self) private var monitor
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content.contextMenu {
            Button("Ignore host \(entry.problem.host)") {
                do { try monitor.setIgnored(true, host: entry.problem.host, for: entry.server.id) }
                catch { errorMessage = error.localizedDescription }
            }
        }
        .alert("Could not ignore host", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
