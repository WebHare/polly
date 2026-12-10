import Foundation

/// The rows selected in a list, as on macOS: a click selects one row, Command-click adds or removes one, Shift-click
/// adds the range from the last row clicked without Shift.
public struct ListSelection: Equatable, Sendable {
    public enum Click: Sendable {
        /// A click without modifier keys.
        case plain
        /// Command-click.
        case toggle
        /// Shift-click.
        case extend

        /// The click the held modifier keys make.
        public init(command: Bool, shift: Bool) {
            self = shift ? .extend : command ? .toggle : .plain
        }
    }

    public private(set) var ids: Set<String> = []
    /// Where a Shift-click range starts: the last row clicked without Shift.
    private var anchor: String?

    public init() {}

    public var isEmpty: Bool { ids.isEmpty }

    public mutating func click(_ id: String, _ click: Click, in order: [String]) {
        switch click {
        case .plain:
            // Clicking the only selected row again clears it: the panel has no empty space to click instead.
            ids = ids == [id] ? [] : [id]
            anchor = id
        case .toggle:
            if ids.remove(id) == nil { ids.insert(id) }
            anchor = id
        case .extend:
            guard let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id) else {
                ids = [id]
                self.anchor = id
                return
            }
            ids.formUnion(order[min(from, to)...max(from, to)])
        }
    }

    public mutating func clear() {
        ids = []
        anchor = nil
    }

    /// Forgets the rows that are no longer listed.
    public mutating func keep(only order: [String]) {
        let listed = Set(order)
        ids.formIntersection(listed)
        if let anchor, !listed.contains(anchor) { self.anchor = nil }
    }

    /// The selected rows in list order.
    public func ordered(in order: [String]) -> [String] {
        order.filter(ids.contains)
    }
}

/// Which row's details a hover popover shows. The pointer has to rest on a row a moment before it opens, and the
/// popover stays while the pointer moves from the row onto it, so its buttons can be used.
///
/// The view reports where the pointer is, waits `pending` and then calls `settle()`; a new report restarts the wait.
public struct HoverIntent<ID: Hashable & Sendable>: Sendable {
    /// Resting on a row this long opens its popover; shorter, and passing over the list doesn't open anything.
    public static var openDelay: Duration { .milliseconds(150) }
    /// With a popover open, another row takes over right away.
    public static var switchDelay: Duration { .zero }
    /// Leaving the row and the popover closes it after this long, the time to get from one to the other.
    public static var closeDelay: Duration { .milliseconds(150) }

    /// The row whose popover is open.
    public private(set) var shown: ID?
    /// The row under the pointer.
    private var row: ID?
    private var inPopover = false

    public init() {}

    /// The row whose popover should be open by now.
    private var wanted: ID? { inPopover ? shown : row }

    /// How long to wait before calling `settle()`; nil when the popover already shows what it should.
    public var pending: Duration? {
        let wanted = wanted
        if wanted == shown { return nil }
        if wanted == nil { return Self.closeDelay }
        return shown == nil ? Self.openDelay : Self.switchDelay
    }

    public mutating func pointer(onRow id: ID, _ inside: Bool) {
        if inside {
            row = id
        } else if row == id {
            // The next row's enter can come before this row's exit.
            row = nil
        }
    }

    public mutating func pointer(inPopover inside: Bool) {
        inPopover = inside
    }

    public mutating func settle() {
        shown = wanted
    }

    /// Closes the popover, for instance when it is clicked away; it opens again once the pointer enters a row.
    public mutating func dismiss() {
        shown = nil
        row = nil
        inPopover = false
    }
}

/// What **Ignore host** in a context menu works on: the host of the row, or the hosts of all selected rows, each once
/// per source. Ignoring is confirmed first, with the texts below.
public struct IgnoreHostsRequest: Sendable {
    public struct Host: Equatable, Sendable {
        public var sourceID: UUID
        public var sourceName: String
        public var host: String
    }

    /// In list order, each host once per source: the same name on another source is another host.
    public private(set) var hosts: [Host] = []

    public init(entries: [ProblemEntry]) {
        for entry in entries {
            let host = Host(sourceID: entry.server.id, sourceName: entry.server.name, host: entry.problem.host)
            if !hosts.contains(host) { hosts.append(host) }
        }
    }

    public var menuTitle: String {
        hosts.count == 1 ? "Ignore host \(hosts[0].host)" : "Ignore \(hosts.count) hosts"
    }

    public var title: String {
        hosts.count == 1 ? "Ignore \(hosts[0].host)?" : "Ignore \(hosts.count) hosts?"
    }

    public var message: String {
        if hosts.count == 1 {
            return "Polly hides the problems of \(hosts[0].host) on \(hosts[0].sourceName) and stops notifying about them. "
                + "You can restore it in Settings → Ignored Hosts."
        }
        let shown = 5
        let names = hosts.prefix(shown).map(\.host)
        let list = hosts.count > shown
            ? "\(names.joined(separator: ", ")) and \(hosts.count - shown) more hosts"
            : "\(names.dropLast().joined(separator: ", ")) and \(names.last ?? "")"
        return "Polly hides the problems of \(list) and stops notifying about them. "
            + "You can restore them in Settings → Ignored Hosts."
    }
}
