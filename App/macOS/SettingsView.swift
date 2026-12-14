import PollyKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings window: a sidebar with panes, following "04 Settings" of the design export.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case servers = "Sources"
        case ignoredHosts = "Ignored Hosts"
        case alerts = "Alerts"
        case mcp = "MCP"
        case about = "About Polly"

        var id: Self { self }

        var color: Color {
            switch self {
            case .servers: Color(hex: 0x2B6FE6)
            case .ignoredHosts: Color(hex: 0x58728C)
            case .alerts: Color(hex: 0xFF9F1C)
            case .mcp: Color(hex: 0xD9577A)
            case .about: Color(hex: 0x7D869B)
            }
        }
    }

    @Environment(MonitorModel.self) private var monitor
    @State private var pane = Pane.servers

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $pane)
            ScrollView {
                Group {
                    switch pane {
                    case .servers: ServersPane()
                    case .ignoredHosts: IgnoredHostsView()
                    case .alerts: AlertsPane()
                    case .mcp: MCPPane()
                    case .about: AboutPane()
                    }
                }
                .padding(.top, 22)
                .padding(.horizontal, 26)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 800, minHeight: 560)
        .modifier(WindowBackground())
        .pollyThemed()
        .onChange(of: monitor.editRequest, initial: true) {
            if monitor.editRequest != nil { pane = .servers }
        }
        .onChange(of: monitor.linkRequest, initial: true) {
            if monitor.linkRequest != nil { pane = .servers }
        }
    }
}

private struct WindowBackground: ViewModifier {
    @Environment(\.pollyTheme) private var theme
    func body(content: Content) -> some View { content.background(theme.window) }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    @Binding var selection: SettingsView.Pane
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsView.Pane.allCases) { item in
                let selected = item == selection
                Button {
                    selection = item
                } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 5).fill(item.color).frame(width: 18, height: 18)
                        Text(item.rawValue)
                    }
                    .fontWeight(selected ? .semibold : .regular)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected ? theme.sidebarSelection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        // The real traffic lights of the hidden title bar sit in the top 44 pt.
        .padding(.top, 44)
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .frame(width: 200)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.sidebar)
    }
}

// MARK: - Shared pieces

struct PaneHeader: View {
    let title: String
    let subtitle: String
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 20, weight: .bold))
            Text(subtitle).foregroundStyle(theme.muted)
        }
    }
}

private struct CardModifier: ViewModifier {
    var filled: Bool
    @Environment(\.pollyTheme) private var theme

    func body(content: Content) -> some View {
        content
            // The light design draws the server list on the window background, only bordered.
            .background(filled || theme.dark ? theme.card : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.cardBorder, lineWidth: 1))
    }
}

extension View {
    func settingsCard(filled: Bool = true) -> some View { modifier(CardModifier(filled: filled)) }
}

struct RowDivider: View {
    @Environment(\.pollyTheme) private var theme
    var body: some View { Rectangle().fill(theme.rowDivider).frame(height: 1) }
}

/// Title, 12 pt subtitle and a switch: the filter row of the design.
struct SwitchRow<Accessory: View>: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    @ViewBuilder var accessory: Accessory
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(theme.faint)
                accessory
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(PollyToggleStyle())
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
    }
}

extension SwitchRow where Accessory == EmptyView {
    init(title: String, subtitle: String, isOn: Binding<Bool>) {
        self.init(title: title, subtitle: subtitle, isOn: isOn) { EmptyView() }
    }
}

// MARK: - Servers

private struct ServersPane: View {
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    /// The open add/edit form, if any; it says what it is for.
    @State private var form: ServerFormModel?
    @State private var selectedSource: NagiosServer?
    /// The type last used in the add form, so the next one starts with it.
    @State private var lastKind = BackendKind.nagios
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(title: "Sources",
                       subtitle: "Polly polls these straight from this Mac. Nothing goes through our servers.")
            HStack {
                Spacer()
                Button("Add", systemImage: "plus") { openForm(ServerFormModel(kind: lastKind)) }
                    .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 12, vertical: 4, radius: 6))
            }
            serverList
            advanced
        }
        .sheet(item: $form) { form in
            ServerFormSheet(model: form) {
                if !form.isEditing { lastKind = form.kind }
                self.form = nil
            }
        }
        .sheet(item: $selectedSource) { server in
            SourceStatusView(server: server)
        }
        .onChange(of: monitor.editRequest, initial: true) { openRequestedEdit() }
        .onChange(of: monitor.linkRequest, initial: true) { openRequestedLink() }
        .alert("Error", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
            Button("OK") { errorMessage = nil }
        } message: { Text($0) }
    }

    // MARK: Server list

    private var serverList: some View {
        VStack(spacing: 0) {
            if monitor.servers.isEmpty {
                Text("No sources yet. Click Add to get started.")
                    .foregroundStyle(theme.faint)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(monitor.servers.enumerated()), id: \.element.id) { index, server in
                if index > 0 { RowDivider() }
                serverRow(server)
            }
        }
        .settingsCard(filled: false)
    }

    private func serverRow(_ server: NagiosServer) -> some View {
        HStack(spacing: 10) {
            Button {
                selectedSource = server
            } label: {
                HStack(spacing: 10) {
                    ServerStateIcon(server: server, state: monitor.states[server.id], size: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(server.name).fontWeight(.semibold)
                            + Text(" · \(server.kind.displayName)").foregroundStyle(theme.faint)
                        ServerLineText(server: server, state: monitor.states[server.id], filter: monitor.problemFilter)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").foregroundStyle(theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Show status and problems for this source")
            .accessibilityIdentifier("source-status-\(server.id)")
            Text("every \(server.pollInterval.shortLabel)").font(.system(size: 12)).foregroundStyle(theme.faint)
            Button("Edit source", systemImage: "pencil") { edit(server) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(theme.faint)
                .help("Edit this source")
            Button(server.notifications ? "Turn off notifications" : "Turn on notifications",
                   systemImage: server.notifications ? "bell.fill" : "bell.slash") {
                setNotifications(!server.notifications, for: server)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(theme.faint)
            .help(server.notifications ? "Notifications are on for this source" : "Notifications are off for this source")
            Toggle("Enable \(server.name)", isOn: enabledBinding(for: server))
                .labelsHidden()
                .toggleStyle(PollyToggleStyle())
                .help(server.enabled ? "Disable this source: Polly leaves it out of the menu bar panel" : "Enable this source")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Show status…") { selectedSource = server }
            Button("Edit…") { edit(server) }
            Button("Duplicate…") { duplicate(server) }
            Divider()
            Button("Refresh") { Task { await monitor.refresh(server) } }
            if server.enabled {
                Button(server.isPaused ? "Resume" : "Pause") { setPaused(!server.isPaused, for: server) }
            }
            Button("Delete", role: .destructive) { delete(server) }
        }
    }

    // MARK: Advanced

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Advanced").font(.system(size: 15, weight: .bold))
                .padding(.top, 16)
                .padding(.horizontal, 18)
                .padding(.bottom, 4)
            SwitchRow(title: "Store passwords in Keychain",
                      subtitle: monitor.passwordStorage == .keychain
                          ? "Passwords are stored in the system keychain."
                          : "Passwords are stored unencrypted in polly.yaml; the keychain is not used.",
                      isOn: keychainBinding)
            RowDivider()
            SwitchRow(title: "Sync sources with iCloud",
                      subtitle: SourceSync.settingText(on: monitor.syncWithICloud, passwordStorage: monitor.passwordStorage,
                                                       error: monitor.syncError),
                      isOn: syncBinding)
            RowDivider()
            SwitchRow(title: "Show Dock icon", subtitle: "Show Polly in the Dock and the app switcher.",
                      isOn: dockIconBinding)
            RowDivider()
            SwitchRow(title: "Log server traffic",
                      subtitle: "For debugging: writes every request and response, without credentials, to polly-debug.log next to polly.yaml.",
                      isOn: debugLogBinding) {
                if let wireLog = monitor.wireLog, monitor.debugLog {
                    Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([wireLog.fileURL]) }
                        .buttonStyle(PollyLinkStyle())
                        .font(.system(size: 12))
                        .padding(.top, 3)
                }
            }
        }
        .settingsCard()
    }

    // MARK: Actions

    private func openForm(_ form: ServerFormModel) {
        form.wireLog = monitor.debugLog ? monitor.wireLog : nil
        self.form = form
    }

    private func edit(_ server: NagiosServer) {
        do { openForm(try monitor.editForm(for: server)) } catch { errorMessage = error.localizedDescription }
    }

    private func duplicate(_ server: NagiosServer) {
        do { openForm(try monitor.duplicateForm(for: server)) } catch { errorMessage = error.localizedDescription }
    }

    private func openRequestedEdit() {
        guard let id = monitor.editRequest else { return }
        monitor.editRequest = nil
        guard form == nil, let server = monitor.servers.first(where: { $0.id == id }) else { return }
        edit(server)
    }

    /// An "Add to Polly" link: the filled-in add form, the source the user already has, or why it can't be used.
    private func openRequestedLink() {
        guard let request = monitor.linkRequest, form == nil else { return }
        monitor.linkRequest = nil
        switch request {
        case .add(let link): openForm(ServerFormModel(link: link))
        case .existing(let id): selectedSource = monitor.servers.first { $0.id == id }
        case .invalid(let message): errorMessage = message
        }
    }

    private var keychainBinding: Binding<Bool> {
        Binding {
            monitor.passwordStorage == .keychain
        } set: { useKeychain in
            do {
                try monitor.setPasswordStorage(useKeychain ? .keychain : .file)
            } catch {
                errorMessage = "Could not move passwords: \(error.localizedDescription)"
            }
        }
    }

    private var dockIconBinding: Binding<Bool> {
        Binding {
            monitor.showDockIcon
        } set: { show in
            do {
                try monitor.setShowDockIcon(show)
                DockIcon.apply(show)
            } catch {
                errorMessage = "Could not save setting: \(error.localizedDescription)"
            }
        }
    }

    private var syncBinding: Binding<Bool> {
        Binding {
            monitor.syncWithICloud
        } set: { sync in
            do { try monitor.setSyncWithICloud(sync) } catch { errorMessage = "Could not save setting: \(error.localizedDescription)" }
        }
    }

    private var debugLogBinding: Binding<Bool> {
        Binding {
            monitor.debugLog
        } set: { enabled in
            do { try monitor.setDebugLog(enabled) } catch { errorMessage = "Could not save setting: \(error.localizedDescription)" }
        }
    }

    private func setNotifications(_ enabled: Bool, for server: NagiosServer) {
        Task {
            if enabled, await !Notifier.shared.requestAuthorization() {
                errorMessage = "Notifications are not allowed for Polly. Allow them in the system settings first."
                return
            }
            do { try monitor.setNotifications(enabled, for: server) } catch { errorMessage = error.localizedDescription }
        }
    }

    private func setPaused(_ paused: Bool, for server: NagiosServer) {
        do { try monitor.setPaused(paused, for: server) } catch { errorMessage = error.localizedDescription }
    }

    private func enabledBinding(for server: NagiosServer) -> Binding<Bool> {
        Binding {
            server.enabled
        } set: { enabled in
            do { try monitor.setEnabled(enabled, for: server) } catch { errorMessage = error.localizedDescription }
        }
    }

    private func delete(_ server: NagiosServer) {
        do { try monitor.delete(server) } catch { errorMessage = error.localizedDescription }
    }
}

/// The add/edit server form, shown as a sheet. It gets the form model directly, so the fields and the
/// buttons always work on the same model and this view updates as it changes.
private struct ServerFormSheet: View {
    @Bindable var model: ServerFormModel
    let close: () -> Void
    @Environment(MonitorModel.self) private var monitor
    @Environment(\.pollyTheme) private var theme
    @State private var errorMessage: String?

    var body: some View {
        serverFormCard
            .frame(width: 720)
            .interactiveDismissDisabled(model.checkState == .checking)
            .alert("Error", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
                Button("OK") { errorMessage = nil }
            } message: { Text($0) }
    }

    private var serverFormCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.isEditing ? "Edit source" : "Add a source").font(.system(size: 15, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    label("Type")
                    TypePicker(selection: $model.typeChoice, choices: BackendKind.typeChoices, title: \.displayName)
                }
                if !model.kind.connectionChoices.isEmpty {
                    GridRow {
                        label("Connect as")
                        TypePicker(selection: $model.kind, choices: model.kind.connectionChoices, title: \.connectionLabel)
                    }
                }
                GridRow {
                    label("URL")
                    HStack(spacing: 8) {
                        TextField("URL", text: $model.urlFieldText, prompt: Text(verbatim: model.kind.urlPlaceholder))
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .pollyField()
                        if model.kind == .feed {
                            Button("Browse…", action: chooseFeedFile)
                                .buttonStyle(PollyButtonStyle(radius: 6))
                                .help("Read the feed from a JSON file on this Mac")
                        }
                    }
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Group {
                        switch model.kind {
                        case .url: Text("Polly checks DNS, the HTTP answer and, for https, the certificate itself.")
                        case .feed where model.isFile:
                            Text("A JSON file in Polly's feed format on this Mac, read every \(model.pollInterval.shortLabel). Only on this Mac: it isn't shared with your other devices.")
                        case .feed: Text("A JSON feed in Polly's format, listing what needs attention. The URL is used as entered, or choose a file.")
                        case .nagios:
                            Text("Polly reads ")
                                + Text("cgi-bin/statusjson.cgi").font(.system(size: 12, design: .monospaced))
                                + Text(" (Nagios 4.4 or newer).")
                        case .icinga:
                            Text("Polly reads Icinga Web with your own login, so it shows what Icinga Web shows you.")
                        case .icingaAPI:
                            Text("Polly reads the Icinga 2 REST API, usually on port 5665, as an API user that may query hosts, services and status.")
                        }
                    }
                        .font(.system(size: 12))
                        .foregroundStyle(theme.faint)
                        .padding(.top, -4)
                }
                GridRow {
                    label("Name")
                    TextField("Name", text: $model.name, prompt: Text(model.parsedURL.map { $0.isFileURL ? $0.lastPathComponent : ($0.host() ?? "Optional") } ?? "Optional"))
                        .pollyField()
                }
                if model.isFile {
                    GridRow {
                        label("Stale after")
                        HStack(spacing: 8) {
                            TextField("Minutes", value: $model.staleAfterMinutes, format: .number)
                                .frame(width: 60)
                                .pollyField()
                            Text("minutes without a change, as whatever writes the file may have stopped")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.faint)
                        }
                    }
                } else {
                    GridRow {
                        label("Sign in with")
                        Picker("Sign in with", selection: $model.authentication) {
                            ForEach(ServerFormModel.Authentication.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    if model.authentication == .header {
                        GridRow {
                            label("Header")
                            TextField("Header", text: $model.headerName, prompt: Text(verbatim: "X-API-Key or Authorization"))
                                .autocorrectionDisabled()
                                .pollyField()
                        }
                        if let problem = model.headerNameProblem, !model.headerName.isEmpty {
                            GridRow {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                Text(problem)
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.severityText(.critical))
                                    .padding(.top, -4)
                            }
                        }
                        GridRow {
                            label("Value")
                            HStack(spacing: 10) {
                                SecureField("Value", text: $model.password, prompt: Text(verbatim: "Bearer … or the API key"))
                                    .pollyField()
                                storageNote
                            }
                        }
                    } else {
                        GridRow {
                            label("Username")
                            TextField("Username", text: $model.username)
                                .textContentType(.username)
                                .autocorrectionDisabled()
                                .pollyField()
                        }
                        GridRow {
                            label("Password")
                            HStack(spacing: 10) {
                                SecureField("Password", text: $model.password)
                                    .textContentType(.password)
                                    .pollyField()
                                storageNote
                            }
                        }
                    }
                }
                GridRow {
                    label("Poll every")
                    HStack(spacing: 14) {
                        Picker("Poll every", selection: $model.pollInterval) {
                            ForEach(PollInterval.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("poll-interval")
                        if !model.isFile {
                            Toggle("Verify TLS certificate", isOn: $model.verifyTLS)
                                .toggleStyle(PollyCheckboxStyle())
                                .help("Off: trust whatever certificate this source presents, such as a self-signed one")
                        }
                    }
                }
            }
            .disabled(model.checkState == .checking)
            banner
            HStack(spacing: 8) {
                Button(model.checkState == .idle ? "Test connection" : "Test again") {
                    Task { await test() }
                }
                .disabled(!model.canSubmit)
                if case .failed = model.checkState {
                    Button(model.isEditing ? "Save anyway" : "Add anyway") { save() }
                }
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.checkState == .checking)
                Button(model.isEditing ? "Save" : "Add source") { Task { await testAndSave() } }
                    .buttonStyle(PollyButtonStyle(kind: .primary, horizontal: 12, vertical: 4, radius: 6))
                    .disabled(!model.canSubmit)
            }
            .buttonStyle(PollyButtonStyle(kind: .outlined, horizontal: 12, vertical: 4, radius: 6))
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 18)
        .settingsCard()
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(theme.muted).frame(width: 110, alignment: .trailing)
    }

    /// Lets the user pick a feed file, which also gives the sandboxed app the permission to keep reading it.
    private func chooseFeedFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a JSON file in Polly's feed format."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.chooseFile(url, bookmark: try? FeedFile.bookmark(for: url))
    }

    private var storageNote: some View {
        Text(monitor.passwordStorage == .keychain ? "Stored in your Keychain" : "Stored in polly.yaml")
            .font(.system(size: 12))
            .foregroundStyle(theme.faint)
    }

    @ViewBuilder private var banner: some View {
        switch model.checkState {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Testing connection…").foregroundStyle(theme.muted)
            }
        case .succeeded:
            bannerRow(severity: .ok, background: theme.successBackground,
                      text: Text("Connected.").bold() + Text(" Polly likes this one."))
        case .failed(let message):
            bannerRow(severity: .critical, background: theme.failureBackground, text: Text(message))
        }
    }

    private func bannerRow(severity: Severity, background: Color, text: Text) -> some View {
        HStack(spacing: 8) {
            StatusIcon(severity: severity, size: 16)
            text.frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(theme.severityText(severity))
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Actions

    private func test() async {
        await model.testConnection()
    }

    private func testAndSave() async {
        if model.checkState == .succeeded || !model.needsConnectionTest {
            save()
        } else if await model.testConnection() {
            save()
        }
        // On failure the banner shows the error and "Add anyway" / "Save anyway" appears.
    }

    private func save() {
        guard let server = model.makeServer() else { return }
        let password = model.password.isEmpty ? nil : model.password
        do {
            if model.isEditing {
                try monitor.update(server, password: password)
            } else {
                try monitor.add(server, password: password)
            }
            close()
        } catch {
            errorMessage = "Could not save source: \(error.localizedDescription)"
        }
    }
}


/// A segmented control of kinds: the type (Nagios, Icinga, URL or Feed), or how to connect to Icinga.
private struct TypePicker: View {
    @Binding var selection: BackendKind
    let choices: [BackendKind]
    let title: KeyPath<BackendKind, String>
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices) { kind in
                Button { selection = kind } label: {
                    Text(kind[keyPath: title])
                        .fontWeight(kind == selection ? .semibold : .regular)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 14)
                        .background {
                            if kind == selection {
                                RoundedRectangle(cornerRadius: 5).fill(theme.dark ? theme.card : Color.white)
                                    .shadow(color: Color.pollyNavy.opacity(0.18), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind[keyPath: title])
                .accessibilityAddTraits(kind == selection ? .isSelected : [])
            }
        }
        .padding(2)
        .background(theme.button, in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

// MARK: - Alerts

private struct AlertsPane: View {
    @Environment(\.pollyTheme) private var theme
    @Environment(MonitorModel.self) private var monitor
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PaneHeader(title: "Alerts", subtitle: "Which problems Polly shows and counts. All still lists everything.")
            VStack(alignment: .leading, spacing: 6) {
                Text("Filters").pollySectionLabel(theme.faint)
                VStack(spacing: 0) {
                    SwitchRow(title: "Hide services on hosts that are down", subtitle: "One dead host, one line.",
                              isOn: binding(\.hideServicesOnDownHosts))
                    RowDivider()
                    SwitchRow(title: "Hide hosts and services in downtime", subtitle: "Scheduled maintenance is not news.",
                              isOn: binding(\.hideInDowntime))
                    RowDivider()
                    SwitchRow(title: "Hide acknowledged problems", subtitle: "Someone is already on them.",
                              isOn: binding(\.hideAcknowledged))
                    RowDivider()
                    SwitchRow(title: "Hide soft states",
                              subtitle: "Wait until the last retry confirms a problem, also before notifying.",
                              isOn: binding(\.hideSoftStates))
                }
                .settingsCard()
            }
        }
        .alert("Error", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
            Button("OK") { errorMessage = nil }
        } message: { Text($0) }
    }

    private func binding(_ keyPath: WritableKeyPath<ProblemFilter, Bool>) -> Binding<Bool> {
        Binding {
            monitor.problemFilter[keyPath: keyPath]
        } set: { hide in
            var filter = monitor.problemFilter
            filter[keyPath: keyPath] = hide
            do { try monitor.setProblemFilter(filter) } catch { errorMessage = "Could not save setting: \(error.localizedDescription)" }
        }
    }
}

// MARK: - About

private struct AboutPane: View {
    @Environment(\.pollyTheme) private var theme

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 10) {
            PollyMascot(mood: .ok, size: 96)
            Text("Polly").font(.system(size: 20, weight: .bold))
            Text(AppRelease.versionLabel(info: Bundle.main.infoDictionary ?? [:]))
                .foregroundStyle(theme.muted).textSelection(.enabled)
            Button("What's New") { openWindow(id: WindowID.whatsNew) }
                .buttonStyle(PollyButtonStyle())
            VStack(alignment: .leading, spacing: 4) {
                Text("Did you know?").font(.system(size: 15, weight: .bold))
                Text("Tips about what Polly can do.").foregroundStyle(theme.muted)
                DidYouKnowList(divider: theme.rowDivider)
                    .settingsCard()
                    .padding(.top, 6)
            }
            .padding(.top, 26)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
    }
}
