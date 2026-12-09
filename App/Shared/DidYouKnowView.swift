import PollyKit
import SwiftUI

extension DidYouKnow.Platform {
    #if os(macOS)
    static let current = DidYouKnow.Platform.macos
    #else
    static let current = DidYouKnow.Platform.ios
    #endif
}

/// The tips of this platform and the one rotation for the whole run: shuffled once at startup, not every time the
/// "Polly is quiet" screen appears.
@MainActor @Observable final class DidYouKnowState {
    static let shared = DidYouKnowState()

    let tips = DidYouKnow.bundled(for: .current)
    var rotation: DidYouKnow.Rotation

    private init() { rotation = DidYouKnow.Rotation(tips: tips) }
}

/// "Did you know?" with one tip below it, on the "Polly is quiet" screen only. Every 5 seconds the next tip scrolls
/// up into view, except while its explanation is open or the pointer rests on it. Clicking it opens the explanation.
struct DidYouKnowTicker: View {
    var large = false
    @State private var state = DidYouKnowState.shared
    @Environment(\.pollyTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let tip = state.rotation.current {
            Button { state.rotation.explanationOpen = true } label: {
                VStack(spacing: 1) {
                    Text("Did you know?")
                        .font(.system(size: large ? 12 : 10.5, weight: .bold))
                        .tracking(0.6)
                        .textCase(.uppercase)
                        .foregroundStyle(theme.faint)
                    Text(tip.title)
                        .font(.system(size: large ? 14 : 12.5))
                        .foregroundStyle(theme.link)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(state.rotation.index)
                        .transition(reduceMotion ? .opacity : .push(from: .bottom))
                        .frame(maxWidth: .infinity)
                        .clipped()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Did you know? \(tip.title)")
            .accessibilityHint("Shows the explanation")
            .onHover { state.rotation.hovering = $0 }
            .popover(isPresented: $state.rotation.explanationOpen, arrowEdge: .bottom) {
                DidYouKnowExplanation(rotation: $state.rotation)
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(theme.panel)
            }
            // Restarts whenever the tip is held or let go, so the next one waits a full 5 seconds.
            .task(id: state.rotation.isHeld) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.45)) { _ = state.rotation.tick() }
                }
            }
        }
    }
}

/// The explanation of the current tip, with ← and → to step through the others.
private struct DidYouKnowExplanation: View {
    @Binding var rotation: DidYouKnow.Rotation
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        if let tip = rotation.current {
            VStack(alignment: .leading, spacing: 6) {
                Text("Did you know?")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.66)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.faint)
                Text(tip.title).font(.system(size: 14, weight: .bold))
                DidYouKnowText(markdown: tip.description)
                    .foregroundStyle(theme.muted)
                HStack(spacing: 6) {
                    Button { rotation.step(-1) } label: { Image(systemName: "arrow.left") }
                        .help("Previous tip")
                        .accessibilityLabel("Previous tip")
                    Text("Tip \(rotation.position) of \(rotation.count)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(theme.faint)
                        .frame(minWidth: 70)
                    Button { rotation.step(1) } label: { Image(systemName: "arrow.right") }
                        .help("Next tip")
                        .accessibilityLabel("Next tip")
                    Spacer()
                    Button("OK") { rotation.explanationOpen = false }
                        .buttonStyle(PollyButtonStyle(kind: .primary, radius: 6))
                        .keyboardShortcut(.defaultAction)
                }
                .buttonStyle(PollyButtonStyle(horizontal: 8, vertical: 3, radius: 6))
                .padding(.top, 8)
            }
            .multilineTextAlignment(.leading)
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
            .frame(width: 300, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { rotation.step(-1); return .handled }
            .onKeyPress(.rightArrow) { rotation.step(1); return .handled }
            .pollyThemed()
        }
    }
}

/// A tip's explanation: inline Markdown (bold, italic, code and links), or the plain text if it doesn't parse.
struct DidYouKnowText: View {
    let markdown: String
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        Text((try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
             ?? AttributedString(markdown))
            .lineSpacing(2)
            .tint(theme.link)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Every tip of this platform with its explanation, in the file's order: About Polly on the Mac, and its own screen
/// in Settings on iPhone and iPad.
struct DidYouKnowList: View {
    var divider: Color
    @Environment(\.pollyTheme) private var theme

    var body: some View {
        let tips = DidYouKnowState.shared.tips
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(tips.enumerated()), id: \.element) { number, tip in
                if number > 0 { divider.frame(height: 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(tip.title).fontWeight(.semibold)
                    DidYouKnowText(markdown: tip.description)
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
