import Foundation

/// What Acknowledge or Schedule downtime in a context menu applies to: the row, or the selected rows it is one of.
public struct CommandTargets: Sendable {
    public let kind: CommandKind
    /// The rows the command is sent for, in list order: those whose source takes commands and, for an
    /// acknowledgement, that have a problem to acknowledge.
    public let entries: [ProblemEntry]
    /// How many rows the menu is for.
    public let selected: Int
    /// Whether the menu has the item at all: some selected row's source takes commands.
    public let isOffered: Bool

    public init(_ kind: CommandKind, selection: [ProblemEntry]) {
        self.kind = kind
        selected = selection.count
        isOffered = selection.contains { $0.server.kind.capabilities.contains(.commands) }
        entries = selection.filter {
            $0.server.kind.capabilities.contains(.commands) && (kind == .downtime || $0.problem.canAcknowledge)
        }
    }

    /// Downtime times are in each server's own notation and time zone, so one form can't cover several sources.
    public var spansSources: Bool { Set(entries.map(\.server.id)).count > 1 }

    public var isEnabled: Bool { !entries.isEmpty && !(kind == .downtime && spansSources) }

    public var menuTitle: String {
        switch kind {
        case .acknowledge:
            return selected > 1 && !entries.isEmpty ? "Acknowledge \(entries.count)…" : "Acknowledge…"
        case .downtime:
            if spansSources { return "Schedule downtime… (one source at a time)" }
            return selected > 1 && !entries.isEmpty ? "Schedule downtime for \(entries.count)…" : "Schedule downtime…"
        }
    }
}

/// A command for rows of several sources: each source's own prepared command, submitted one source after the other.
/// Only for commands without times (an acknowledgement), as those are in each server's own notation.
struct CombinedCommand: PreparedCommand {
    struct Part: Sendable {
        var source: String
        var command: any PreparedCommand
    }

    let kind: CommandKind
    let parts: [Part]

    var problems: [ServiceProblem] { parts.flatMap(\.command.problems) }
    var options: CommandOptions { parts.dropFirst().reduce(parts[0].command.options) { $0.intersection($1.command.options) } }

    var defaults: CommandInput {
        var defaults = parts[0].command.defaults
        defaults.alsoAcknowledge = defaults.alsoAcknowledge && options.contains(.alsoAcknowledge)
        return defaults
    }

    func validate(_ input: CommandInput) throws {
        for part in parts { try part.command.validate(input) }
    }

    /// Stops at the first source that doesn't confirm, and says which sources went through.
    func submit(_ input: CommandInput) async throws {
        try validate(input)
        let what = kind == .acknowledge ? "the acknowledgements" : "the downtimes"
        for (index, part) in parts.enumerated() {
            do {
                try await part.command.submit(input)
            } catch {
                let earlier = parts[..<index].map { "\(what) on \($0.source)" }
                let later = parts[(index + 1)...].map { "\(what) on \($0.source)" }
                if let sequence = error as? CommandSequenceError {
                    throw CommandSequenceError(accepted: earlier + sequence.accepted, failed: sequence.failed,
                                               notSent: sequence.notSent + later, reason: sequence.reason)
                }
                if index == 0 { throw error }
                throw CommandSequenceError(accepted: earlier, failed: "\(what) on \(part.source)", notSent: later,
                                           reason: error.localizedDescription)
            }
        }
    }
}
