import AppKit
import PollyKit
import SwiftUI

/// Settings › MCP: lets AI assistants such as Claude Code read Polly's status on this Mac.
struct MCPPane: View {
    @Environment(MonitorModel.self) private var monitor
    @Environment(MCPService.self) private var mcp
    @Environment(\.pollyTheme) private var theme
    @State private var revealed = false
    @State private var copied: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(title: "MCP",
                       subtitle: "Let AI assistants such as Claude Code read what Polly sees, on this Mac only.")
            server
            claudeCode
            Text("Assistants can only read: sources, problems, the checks of a host and their output. They can't acknowledge, schedule downtime or change settings.")
                .font(.system(size: 12)).foregroundStyle(theme.faint)
        }
        .alert("Error", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
            Button("OK") { errorMessage = nil }
        } message: { Text($0) }
    }

    // MARK: Server

    private var server: some View {
        VStack(alignment: .leading, spacing: 0) {
            SwitchRow(title: "Enable MCP server", subtitle: failed ? "" : mcp.statusText, isOn: enabledBinding) {
                if failed {
                    Text(mcp.statusText).font(.system(size: 12)).foregroundStyle(theme.severityText(.critical))
                }
            }
            RowDivider()
            row("Token") {
                if let token = mcp.token {
                    Text(revealed ? token : String(repeating: "•", count: 24))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pollyField()
                    iconButton(revealed ? "eye.slash" : "eye", help: revealed ? "Hide token" : "Show token") {
                        revealed.toggle()
                    }
                    iconButton("doc.on.doc", help: "Copy token") { copySecret(token, note: "Token copied.") }
                    Button("New Token") { renewToken() }
                        .buttonStyle(PollyButtonStyle(kind: .outlined, horizontal: 10, vertical: 4, radius: 6))
                } else {
                    Text("Created when you enable the server.").foregroundStyle(theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            RowDivider()
            row("URL") {
                let url = MCPSetup.url(port: monitor.mcpPort)
                Text(url)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pollyField()
                iconButton("doc.on.doc", help: "Copy URL") { copy(url, note: "URL copied.") }
            }
        }
        .settingsCard()
    }

    // MARK: Claude Code

    private var claudeCode: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude Code").font(.system(size: 15, weight: .bold))
            Text("Adds Polly to Claude Code for all your projects. Replace $TOKEN with the token, or use Run in Terminal, which copies the command with the token filled in.")
                .font(.system(size: 12)).foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(MCPSetup.claudeCommand(port: monitor.mcpPort))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pollyField(horizontal: 10, vertical: 8)
            HStack(spacing: 8) {
                Button("Copy") { copy(MCPSetup.claudeCommand(port: monitor.mcpPort), note: "Command copied.") }
                    .buttonStyle(PollyButtonStyle(kind: .outlined, horizontal: 12, vertical: 4, radius: 6))
                Button("Run in Terminal") { runInTerminal() }
                    .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 12, vertical: 4, radius: 6))
                    .disabled(mcp.token == nil)
                if let copied {
                    Text(copied).font(.system(size: 12)).foregroundStyle(theme.muted)
                }
            }
            if mcp.token == nil {
                Text("Enable the server first.").font(.system(size: 12)).foregroundStyle(theme.faint)
            }
        }
        .padding(14)
        .settingsCard()
    }

    // MARK: Pieces

    private var failed: Bool {
        if case .failed = mcp.state { return true }
        return false
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 56, alignment: .leading)
            content()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 16, height: 16)
        }
        .buttonStyle(PollyButtonStyle(kind: .outlined, horizontal: 7, vertical: 4, radius: 6))
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Actions

    private var enabledBinding: Binding<Bool> {
        Binding {
            monitor.mcpEnabled
        } set: { enabled in
            do { try mcp.setEnabled(enabled) } catch { errorMessage = "Could not save setting: \(error.localizedDescription)" }
        }
    }

    private func renewToken() {
        do {
            try mcp.newToken()
            copied = "New token created. Update it in your assistants."
        } catch {
            errorMessage = "Could not create a token: \(error.localizedDescription)"
        }
    }

    private func copy(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = note
    }

    /// Copies text with a secret in it, marked so clipboard managers don't keep it.
    private func copySecret(_ text: String, note: String) {
        copy(text, note: note)
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }

    /// The sandbox keeps Polly from running the command itself: copy it with the token and open Terminal.
    private func runInTerminal() {
        guard let token = mcp.token else { return }
        copySecret(MCPSetup.claudeCommand(port: monitor.mcpPort, token: token),
                   note: "Copied with the token. Paste it in Terminal and press Return.")
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            errorMessage = "Terminal was not found. Paste the command in your terminal instead."
            return
        }
        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}
