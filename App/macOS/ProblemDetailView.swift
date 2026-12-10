import PollyKit
import SwiftUI

/// One problem: status, check output, timing and the actions its server supports. In the panel, with a bar to go back
/// and step through the list; or in the hover popover beside it, where Acknowledge and downtime open in the panel.
struct ProblemDetailView: View {
    let entry: ProblemEntry
    /// 1-based place in the problem list, for "2 of 6".
    let position: Int
    let total: Int
    /// The list "‹" goes back to: "Problems" or "All".
    let backTitle: String
    let back: () -> Void
    /// Moves to the previous (-1) or next (+1) problem without going back to the list.
    let step: (Int) -> Void
    /// Known before the view appears, so the action buttons slide in with the rest of the detail.
    private let capabilities: BackendCapabilities
    /// The form to open right away, when the detail was opened for it from the popover.
    private let initialCommand: CommandKind?
    /// In the hover popover: no bar, and the forms open in the panel through this.
    private let openInPanel: ((CommandKind) -> Void)?

    @Environment(MonitorModel.self) private var monitor
    @Environment(\.openURL) private var openURL
    @Environment(\.pollyTheme) private var theme
    @State private var command: (any PreparedCommand)?
    @State private var working = false
    @State private var message: String?
    /// In the popover: the output's own height and the height of everything else, to fit the popover in half the
    /// screen by scrolling the output.
    @State private var outputHeight: CGFloat = 0
    @State private var restHeight: CGFloat = 0

    init(entry: ProblemEntry, position: Int, total: Int, backTitle: String = "Problems",
         capabilities: Result<BackendCapabilities, any Error>, initialCommand: CommandKind? = nil,
         back: @escaping () -> Void, step: @escaping (Int) -> Void) {
        self.entry = entry
        self.position = position
        self.total = total
        self.backTitle = backTitle
        self.back = back
        self.step = step
        self.initialCommand = initialCommand
        self.openInPanel = nil
        switch capabilities {
        case .success(let capabilities):
            self.capabilities = capabilities
        case .failure(let error):
            // Without this a password that can't be read looks like a server without any actions.
            self.capabilities = []
            _message = State(initialValue: error.localizedDescription)
        }
    }

    /// For the hover popover. What the source type supports is known without reading the password, so hovering
    /// never reads it; an action that needs it reads it when used.
    init(popoverFor entry: ProblemEntry, openInPanel: @escaping (CommandKind) -> Void) {
        self.entry = entry
        self.position = 0
        self.total = 0
        self.backTitle = ""
        self.back = {}
        self.step = { _ in }
        self.capabilities = entry.server.kind.capabilities
        self.initialCommand = nil
        self.openInPanel = openInPanel
    }

    private var problem: ServiceProblem { entry.problem }
    private var server: NagiosServer { entry.server }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let command {
                bar { Button("‹ \(problem.title)") { self.command = nil }.keyboardShortcut(.cancelAction) }
                CommandFormView(command: command) {
                    self.command = nil
                } onSent: {
                    Task { await monitor.refresh(server) }
                }
            } else {
                if openInPanel == nil {
                    bar {
                        Button("‹ \(backTitle)", action: back).keyboardShortcut(.cancelAction)
                        Spacer()
                        stepper
                    }
                }
                summary
                actions
            }
        }
        .frame(maxHeight: openInPanel == nil ? .infinity : nil, alignment: .top)
        // Everything but the output, measured as the whole minus the output as shown.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { total in
            guard openInPanel != nil else { return }
            restHeight = total - min(outputHeight, outputLimit)
        }
        .task {
            if let initialCommand { prepare(initialCommand) }
        }
    }

    private func bar(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) { content() }
                .buttonStyle(PollyLinkStyle())
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            theme.divider.frame(height: 1)
        }
    }

    private var stepper: some View {
        HStack(spacing: 8) {
            Text("\(position) of \(total)").font(.system(size: 12)).monospacedDigit().foregroundStyle(theme.faint)
            HStack(spacing: 2) {
                Button("Previous problem", systemImage: "arrow.up") { step(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Next problem", systemImage: "arrow.down") { step(1) }.keyboardShortcut(.downArrow, modifiers: [])
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 10, weight: .semibold))
            .buttonStyle(PollyButtonStyle(horizontal: 6, vertical: 3, radius: 5))
            .disabled(total < 2)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    StatusIcon(severity: problem.severity, size: 13, dark: true)
                    Text(problem.stateLabel ?? problem.severity.label.uppercased())
                }
                .font(.system(size: 11, weight: .bold))
                .tracking(0.55)
                .foregroundStyle(problem.severity == .warning ? Color.pollyNavy : .white)
                .padding(EdgeInsets(top: 3, leading: 5, bottom: 3, trailing: 9))
                .background(problem.severity.pillColor, in: Capsule())
                if let attempt = problem.checkAttempt {
                    outlinedTag(attempt.label)
                }
                if problem.acknowledged { outlinedTag("ACK") }
                if problem.downtimeDepth > 0 { outlinedTag("DOWNTIME") }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(problem.title).font(.system(size: 17, weight: .bold))
                (Text(problem.host).fontWeight(.semibold).foregroundStyle(theme.text)
                    + Text(" · \(server.name) (\(server.kind.displayName))"))
                    .foregroundStyle(theme.muted)
            }
            if !problem.output.isEmpty || !problem.longOutput.isEmpty {
                if openInPanel == nil {
                    output
                } else {
                    // A long output scrolls, so the popover stays within half the screen.
                    ScrollView {
                        output.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { outputHeight = $0 }
                    }
                    .frame(height: min(outputHeight, outputLimit))
                    .background(Color.pollyNavy, in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        fact("Duration", problem.since.map { since in
                            "\(DurationFormatting.short(context.date.timeIntervalSince(since))) · since \(Self.clock(since))"
                        })
                        fact("Last check", problem.lastCheck.map { DurationFormatting.ago(context.date.timeIntervalSince($0)) })
                    }
                    GridRow {
                        fact("Next check", problem.nextCheck.map { DurationFormatting.until($0.timeIntervalSince(context.date)) })
                        // Polly keeps no record of what it notified about.
                        fact("Notified", "You · 09:21 push", placeholder: true)
                    }
                    let extras = extraFacts(now: context.date)
                    ForEach(Array(stride(from: 0, to: extras.count, by: 2)), id: \.self) { index in
                        GridRow {
                            fact(extras[index].label, extras[index].value)
                            if index + 1 < extras.count {
                                fact(extras[index + 1].label, extras[index + 1].value)
                            }
                        }
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 12, trailing: 14))
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !problem.output.isEmpty { Text(problem.output) }
            if !problem.longOutput.isEmpty { Text(problem.longOutput).foregroundStyle(Color(hex: 0x7683A3)) }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .lineSpacing(4)
        .textSelection(.enabled)
        .foregroundStyle(Color(hex: 0xE4EAF6))
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.pollyNavy, in: RoundedRectangle(cornerRadius: 8))
    }

    /// The output's height in the popover: what is left of half the screen after the rest of the detail, but always
    /// a few lines.
    private var outputLimit: CGFloat {
        let half = (NSScreen.main?.visibleFrame.height ?? 800) / 2
        return max(100, half - restHeight)
    }

    /// The deadline and the source's own facts about the problem, if it reports any.
    private func extraFacts(now: Date) -> [ProblemField] {
        let due = problem.due.map { ProblemField(label: "Due", value: "\(DurationFormatting.due($0, now: now)) · \(Self.clock($0))") }
        return (due.map { [$0] } ?? []) + problem.fields
    }

    private func fact(_ label: String, _ value: String?, placeholder: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 11.5)).foregroundStyle(theme.faint)
                if placeholder { PlaceholderTag() }
            }
            Text(value ?? "Unknown").fontWeight(.semibold).monospacedDigit().opacity(placeholder ? 0.5 : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func outlinedTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold))
            .tracking(0.5)
            .foregroundStyle(theme.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.dark ? theme.border : Color.pollyNavy.opacity(0.18), lineWidth: 1))
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if capabilities.contains(.commands) {
                Button("Acknowledge…") { prepare(.acknowledge) }
                    .buttonStyle(PollyButtonStyle(kind: .primary, vertical: 7, expands: true))
                    // Nothing to acknowledge on a check that is fine; Nagios would ignore it.
                    .disabled(problem.acknowledged || problem.severity == .ok)
            }
            HStack(spacing: 8) {
                if capabilities.contains(.commands) {
                    Button("Schedule downtime…") { prepare(.downtime) }
                        .buttonStyle(PollyButtonStyle(vertical: 6, expands: true))
                }
                if capabilities.contains(.recheck) {
                    Button {
                        run { try await monitor.recheck(entry) }
                    } label: {
                        Label(monitor.rechecks[entry.id] == .sending ? "Rechecking…" : "Recheck now", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PollyButtonStyle(vertical: 6, expands: true))
                    .disabled(monitor.rechecks[entry.id] != nil)
                    .help("Ask the server to run this check now")
                }
            }
            if monitor.rechecks[entry.id] == .accepted {
                Text("Recheck accepted. Polly refreshes in a few seconds.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.severityText(.ok))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if capabilities.contains(.links) {
                HStack(spacing: 14) {
                    Button("\(server.kind.openLabel) ↗") {
                        run { openURL(try monitor.backend(for: server).checkURL(for: problem)) }
                    }
                    .help("Open this check on the server")
                    if capabilities.contains(.relatedLinks) {
                        Button("Related link ↗") {
                            run { openURL(try await monitor.backend(for: server).relatedURL(for: problem)) }
                        }
                        .help("Open the action or notes link of this check")
                    }
                }
                .buttonStyle(PollyLinkStyle())
                .padding(.top, 2)
            }
            if working { ProgressView().controlSize(.small) }
            if let message {
                Text(message).foregroundStyle(theme.severityText(.critical)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(working)
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 14, trailing: 14))
    }

    private func prepare(_ kind: CommandKind) {
        if let openInPanel { return openInPanel(kind) }
        run { command = try await monitor.backend(for: server).prepareCommand(kind, for: problem) }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }

    /// "09:18" today, with the date in front for anything older.
    private static func clock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}
