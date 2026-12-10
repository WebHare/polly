import AppKit
import PollyKit
import SwiftUI

/// The one popover beside the panel that shows the details of the row under the pointer. Rows report the pointer and
/// register where they are and what they show; `HoverIntent` decides which row is shown, and this waits out its delays.
///
/// One AppKit popover for all rows, rather than a SwiftUI popover per row: moving to another row then moves the open
/// popover and swaps its content without animation, instead of closing one popover and opening the next.
@MainActor final class HoverPopovers: NSObject, NSPopoverDelegate {
    private struct Anchor {
        weak var view: NSView?
        var content: () -> AnyView
    }

    private var intent = HoverIntent<String>()
    private var wait: Task<Void, Never>?
    private var anchors: [String: Anchor] = [:]
    private let host = NSHostingController(rootView: AnyView(EmptyView()))
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = host
        popover.delegate = self
        return popover
    }()

    override init() {
        super.init()
        // The popover follows the size SwiftUI asks for, so a taller or shorter detail resizes it.
        host.sizingOptions = [.preferredContentSize]
    }

    func pointer(onRow id: String, _ inside: Bool) {
        intent.pointer(onRow: id, inside)
        schedule()
    }

    func pointer(inPopover inside: Bool) {
        intent.pointer(inPopover: inside)
        schedule()
    }

    func dismiss() {
        wait?.cancel()
        intent.dismiss()
        apply()
    }

    /// A row's place and details; called again whenever the row is updated, so an open popover shows fresh data.
    func register(_ id: String, view: NSView, content: @escaping () -> AnyView) {
        anchors[id] = Anchor(view: view, content: content)
        if intent.shown == id, popover.isShown {
            // Not during the SwiftUI update that registered it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.intent.shown == id else { return }
                self.host.rootView = self.body(id, content)
            }
        }
    }

    private func schedule() {
        wait?.cancel()
        guard let delay = intent.pending else { return }
        if delay == .zero {
            intent.settle()
            return apply()
        }
        wait = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.intent.settle()
            self.apply()
        }
    }

    /// Shows, moves or closes the popover to match `intent.shown`. Only opening and closing animate.
    private func apply() {
        guard let id = intent.shown, let anchor = anchors[id], let view = anchor.view, view.window != nil else {
            if popover.isShown {
                popover.animates = true
                popover.close()
            }
            return
        }
        let moving = popover.isShown
        popover.animates = !moving
        host.rootView = body(id, anchor.content)
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minX)
    }

    private func body(_ id: String, _ content: () -> AnyView) -> AnyView {
        AnyView(PopoverBody(content: content())
            // A fresh state per row: a message or a running action of one row must not show on the next.
            .id(id)
            .pollyThemed()
            .onHover { [weak self] in self?.pointer(inPopover: $0) })
    }

    /// Clicked away (the popover is transient): forget it until the pointer enters a row again.
    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            wait?.cancel()
            intent.dismiss()
        }
    }
}

extension View {
    /// Shows `details` in the popover beside the panel while the pointer rests on this row or on the popover.
    func hoverPopover(id: String, hover: HoverPopovers, @ViewBuilder details: @escaping () -> some View) -> some View {
        modifier(HoverPopoverModifier(id: id, hover: hover, details: details))
    }
}

private struct HoverPopoverModifier<Details: View>: ViewModifier {
    let id: String
    let hover: HoverPopovers
    let details: () -> Details
    @Environment(MonitorModel.self) private var monitor

    func body(content: Content) -> some View {
        content
            .onHover { hover.pointer(onRow: id, $0) }
            .background(HoverAnchor(id: id, hover: hover) { [details, monitor] in
                AnyView(details().environment(monitor))
            })
    }
}

/// An empty view behind the row: where the popover points to.
private struct HoverAnchor: NSViewRepresentable {
    let id: String
    let hover: HoverPopovers
    let content: () -> AnyView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        hover.register(id, view: view, content: content)
    }
}

/// The popover's content in the panel's colors.
private struct PopoverBody: View {
    let content: AnyView
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        content
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme.panel)
    }
}
