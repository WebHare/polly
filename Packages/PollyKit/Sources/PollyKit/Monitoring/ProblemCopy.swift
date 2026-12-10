import Foundation

/// The texts the Copy items in a problem's context menu put on the clipboard.
public extension ProblemEntry {
    /// "host/service", or just the host for a host problem.
    var copyName: String {
        [problem.host, problem.service].filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// The check's full output; "Host down" / "Host unreachable" for a host that reported none.
    var copyMessage: String {
        let output = [problem.output, problem.longOutput].filter { !$0.isEmpty }.joined(separator: "\n")
        return output.isEmpty && problem.isHost ? problem.title : output
    }

    /// The check's page in the monitoring system's web UI, when the source has one. Made without the password, so
    /// copying never reads the Keychain.
    var pageURL: URL? {
        guard server.kind.capabilities.contains(.links) else { return nil }
        return try? server.makeBackend(password: nil).checkURL(for: problem)
    }

    /// Everything known about the check, with its page in the monitoring system.
    var copyDetails: String { copyDetails(checkURL: pageURL) }

    /// Everything known about the check, to paste into a ticket or chat: name, state, source, times, fields and links,
    /// then the output. Lines with nothing to say are left out, and so are links carrying credentials.
    func copyDetails(checkURL: URL?, timeZone: TimeZone = .current) -> String {
        let state = [problem.stateLabel ?? problem.severity.word.uppercased(), problem.checkAttempt?.label]
            .compactMap { $0 }.joined(separator: " · ") + problem.stateNote
        var lines = [copyName, "State: \(state)", "Source: \(server.name)"]
        func time(_ label: String, _ date: Date?) {
            if let date { lines.append("\(label): \(Self.timestamp(date, timeZone: timeZone))") }
        }
        time("Since", problem.since)
        time("Last check", problem.lastCheck)
        time("Next check", problem.nextCheck)
        time("Due", problem.due)
        lines += problem.fields.map { "\($0.label): \($0.value)" }
        var links: [URL] = []
        for url in [checkURL, problem.link].compactMap({ $0 }) where Self.shareable(url) && !links.contains(url) {
            links.append(url)
        }
        lines += links.map { "Link: \($0.absoluteString)" }
        let message = copyMessage
        if !message.isEmpty { lines += ["", message] }
        return lines.joined(separator: "\n")
    }

    private static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        return formatter.string(from: date)
    }

    private static func shareable(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.user == nil && url.password == nil
    }
}

/// The Copy items for several selected rows: each row's text on a line of its own.
public extension Collection where Element == ProblemEntry {
    var copyName: String { map(\.copyName).joined(separator: "\n") }

    /// Rows without output are left out.
    var copyMessage: String { map(\.copyMessage).filter { !$0.isEmpty }.joined(separator: "\n") }

    /// Each row's details, an empty line between the rows.
    var copyDetails: String { copyDetails() }

    func copyDetails(timeZone: TimeZone = .current) -> String {
        map { $0.copyDetails(checkURL: $0.pageURL, timeZone: timeZone) }.joined(separator: "\n\n")
    }
}
