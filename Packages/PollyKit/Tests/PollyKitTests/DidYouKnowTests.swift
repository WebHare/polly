/* swift test --package-path Packages/PollyKit --filter DidYouKnowTests */
import Foundation
import Testing
@testable import PollyKit

/// A predictable random number generator, so a shuffle can be tested.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct DidYouKnowTests {
    private func tips(_ count: Int) -> [DidYouKnow.Tip] {
        (1...count).map { DidYouKnow.Tip(title: "Tip \($0).", description: "About tip \($0).") }
    }

    @Test func readsTitlesDescriptionsAndPlatforms() throws {
        let tips = try DidYouKnow.parse("""
        tips:
          - title: Polly has an MCP server.
            platforms: [macos]
            description: >-
              Turn it on in **Settings → MCP**.
              See [the docs](https://example.com).
          - title: You can pause a source.
            description: Pause it.
        """)
        #expect(tips.map(\.title) == ["Polly has an MCP server.", "You can pause a source."])
        #expect(tips[0].description == "Turn it on in **Settings → MCP**. See [the docs](https://example.com).")
        #expect(tips[0].platforms == [.macos])
        #expect(tips[1].platforms == nil)
    }

    @Test func refusesTipsWithoutTitleOrDescriptionOrWithAnUnknownPlatform() {
        #expect(throws: DidYouKnow.ParseError.self) { try DidYouKnow.parse("tips:\n  - description: No title.") }
        #expect(throws: DidYouKnow.ParseError.self) { try DidYouKnow.parse("tips:\n  - title: No description.") }
        #expect(throws: DidYouKnow.ParseError.self) {
            try DidYouKnow.parse("tips:\n  - title: \" \"\n    description: Blank title.")
        }
        #expect(throws: DidYouKnow.ParseError.self) {
            try DidYouKnow.parse("tips:\n  - title: A.\n    description: B.\n    platforms: [watchos]")
        }
        #expect(throws: DidYouKnow.ParseError.self) { try DidYouKnow.parse("not: a tip list") }
    }

    @Test func aPlatformShowsItsOwnTipsAndTheSharedOnes() {
        let all = [
            DidYouKnow.Tip(title: "Mac.", description: "-", platforms: [.macos]),
            DidYouKnow.Tip(title: "Both.", description: "-"),
            DidYouKnow.Tip(title: "Phone.", description: "-", platforms: [.ios]),
        ]
        #expect(DidYouKnow.tips(all, for: .macos).map(\.title) == ["Mac.", "Both."])
        #expect(DidYouKnow.tips(all, for: .ios).map(\.title) == ["Both.", "Phone."])
    }

    @Test func theRotationShufflesAllTipsAndStartsAtARandomOne() {
        var first = SeededGenerator(state: 1)
        var second = SeededGenerator(state: 2)
        let a = DidYouKnow.Rotation(tips: tips(12), using: &first)
        let b = DidYouKnow.Rotation(tips: tips(12), using: &second)
        #expect(Set(a.order) == Set(tips(12)))
        #expect(a.order.count == 12)
        #expect(a.order != tips(12) || b.order != tips(12))
        #expect(a.order != b.order)
        #expect((0..<12).contains(a.index))
        #expect(a.current == a.order[a.index])
        #expect(a.position == a.index + 1)
        #expect(a.count == 12)
    }

    @Test func tickingShowsTheNextTipAndLoopsAround() {
        var rotation = DidYouKnow.Rotation(order: tips(3), index: 1)
        do { let moved = rotation.tick(); #expect(moved) }
        #expect(rotation.current?.title == "Tip 3.")
        do { let moved = rotation.tick(); #expect(moved) }
        #expect(rotation.current?.title == "Tip 1.")
    }

    @Test func theTipStaysWhileItsExplanationIsOpenOrThePointerIsOnIt() {
        var rotation = DidYouKnow.Rotation(order: tips(3), index: 0)
        rotation.explanationOpen = true
        #expect(rotation.isHeld)
        do { let moved = rotation.tick(); #expect(!moved) }
        rotation.explanationOpen = false
        rotation.hovering = true
        do { let moved = rotation.tick(); #expect(!moved) }
        #expect(rotation.current?.title == "Tip 1.")
        rotation.hovering = false
        #expect(!rotation.isHeld)
        do { let moved = rotation.tick(); #expect(moved) }
        #expect(rotation.current?.title == "Tip 2.")
    }

    @Test func steppingInTheExplanationGoesBothWaysAndLoopsAround() {
        var rotation = DidYouKnow.Rotation(order: tips(3), index: 0)
        rotation.explanationOpen = true
        rotation.step(-1)
        #expect(rotation.current?.title == "Tip 3.")
        #expect(rotation.position == 3)
        rotation.step(1)
        rotation.step(1)
        #expect(rotation.current?.title == "Tip 2.")
    }

    @Test func noTipsOrOneTipNeverMoves() {
        var none = DidYouKnow.Rotation(order: [], index: 0)
        #expect(none.current == nil)
        do { let moved = none.tick(); #expect(!moved) }
        none.step(1)
        #expect(none.current == nil)
        var one = DidYouKnow.Rotation(order: tips(1), index: 0)
        do { let moved = one.tick(); #expect(!moved) }
        #expect(one.current?.title == "Tip 1.")
    }

    /// The file the app ships with, so a mistake in it fails here rather than leaving the screen empty.
    @Test func theShippedTipsAreValid() throws {
        let file = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Shared/didyouknow.yaml")
        let tips = try DidYouKnow.parse(String(contentsOf: file, encoding: .utf8))
        #expect(DidYouKnow.tips(tips, for: .macos).count >= 10)
        #expect(DidYouKnow.tips(tips, for: .ios).count >= 10)
        #expect(Set(tips.map(\.title)).count == tips.count, "Every title is shown once")
        for tip in tips {
            // A sentence after "Did you know?" that fits on one line of the iPhone screen.
            #expect(tip.title.last == ".", "\(tip.title)")
            #expect(tip.title.count <= 48, "Too long for one line: \(tip.title)")
            #expect(!tip.description.contains("\n"), "\(tip.title): only inline Markdown is shown")
        }
    }
}
