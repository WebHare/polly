import Foundation
import Yams

/// The "Did you know?" tips: short sentences about what Polly can do, read from `didyouknow.yaml` in the app. The
/// "Polly is quiet" screen shows them one at a time; About Polly lists them all.
public enum DidYouKnow {
    public enum Platform: String, Sendable, Hashable, Codable {
        case macos, ios
    }

    public struct Tip: Hashable, Sendable {
        /// The sentence shown after "Did you know?".
        public var title: String
        /// The explanation, in inline Markdown: bold, italic, code and links.
        public var description: String
        /// Where the tip applies; nil for every platform.
        public var platforms: Set<Platform>?

        public init(title: String, description: String, platforms: Set<Platform>? = nil) {
            self.title = title
            self.description = description
            self.platforms = platforms
        }

        public func isShown(on platform: Platform) -> Bool { platforms?.contains(platform) ?? true }
    }

    public struct ParseError: Error, CustomStringConvertible {
        public var description: String
    }

    public static func parse(_ yaml: String) throws -> [Tip] {
        struct Raw: Decodable {
            struct RawTip: Decodable {
                var title: String?
                var description: String?
                var platforms: [String]?
            }
            var tips: [RawTip]
        }
        let raw: Raw
        do {
            raw = try YAMLDecoder().decode(Raw.self, from: yaml)
        } catch {
            throw ParseError(description: "didyouknow.yaml isn't a list of tips: \(error)")
        }
        return try raw.tips.enumerated().map { number, tip in
            let title = tip.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let description = tip.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty, !description.isEmpty else {
                throw ParseError(description: "Tip \(number + 1) needs a title and a description")
            }
            let platforms = try tip.platforms.map { names in
                try Set(names.map { name in
                    guard let platform = Platform(rawValue: name) else {
                        throw ParseError(description: "\(title): unknown platform \"\(name)\" (use macos or ios)")
                    }
                    return platform
                })
            }
            return Tip(title: title, description: description, platforms: platforms)
        }
    }

    /// The tips the app ships with for this platform. A missing or broken file shows no tips rather than stopping
    /// the app; `theShippedTipsAreValid` keeps the file correct.
    public static func bundled(for platform: Platform, bundle: Bundle = .main) -> [Tip] {
        guard let url = bundle.url(forResource: "didyouknow", withExtension: "yaml"),
              let yaml = try? String(contentsOf: url, encoding: .utf8),
              let all = try? parse(yaml) else { return [] }
        return tips(all, for: platform)
    }

    /// The tips for one platform, in the file's order.
    public static func tips(_ tips: [Tip], for platform: Platform) -> [Tip] {
        tips.filter { $0.isShown(on: platform) }
    }

    /// The tip on the "Polly is quiet" screen. The tips are shuffled once per start and begin at a random one; every
    /// tick shows the next and loops around, except while the explanation is open or the pointer rests on the tip.
    public struct Rotation: Sendable {
        public private(set) var order: [Tip]
        public private(set) var index: Int
        public var explanationOpen = false
        public var hovering = false

        public init(order: [Tip], index: Int) {
            self.order = order
            self.index = order.isEmpty ? 0 : min(max(index, 0), order.count - 1)
        }

        public init(tips: [Tip], using generator: inout some RandomNumberGenerator) {
            let order = tips.shuffled(using: &generator)
            self.init(order: order, index: order.isEmpty ? 0 : Int.random(in: 0..<order.count, using: &generator))
        }

        public init(tips: [Tip]) {
            var generator = SystemRandomNumberGenerator()
            self.init(tips: tips, using: &generator)
        }

        public var current: Tip? { order.isEmpty ? nil : order[index] }
        /// 1-based, for "Tip 3 of 15".
        public var position: Int { index + 1 }
        public var count: Int { order.count }
        /// Someone is reading the tip, so it must not move away.
        public var isHeld: Bool { explanationOpen || hovering }

        /// Shows the next tip unless the current one is held. Returns whether it moved.
        @discardableResult public mutating func tick() -> Bool {
            guard !isHeld, order.count > 1 else { return false }
            step(1)
            return true
        }

        /// Moves by `offset` tips, looping around; the explanation's arrows use this.
        public mutating func step(_ offset: Int) {
            guard !order.isEmpty else { return }
            index = ((index + offset) % order.count + order.count) % order.count
        }
    }
}
