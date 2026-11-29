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
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IgnoredSourceHosts: View {
    let server: NagiosServer
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    @State private var host = ""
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
            HStack {
                TextField("Host name", text: $host).pollyField()
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { save(host, ignored: true) }
                Button("Ignore") { save(host, ignored: true) }
                    .buttonStyle(PollyButtonStyle(kind: .primary))
                    .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            if ignored { host = "" }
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
