import Foundation
import SkyKiteCore

/// Resolves a spoken target ("search field", "Search button", "second result")
/// to frame-pixel coordinates using the target app's AX tree first, then an
/// optional vision grounding model.
public struct ResolvedTarget: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var label: String
    public var via: String
    public var score: Double
    public var role: String

    public init(x: Int, y: Int, label: String, via: String, score: Double = 1.0, role: String = "") {
        self.x = x
        self.y = y
        self.label = label
        self.via = via
        self.score = score
        self.role = role
    }
}

public enum AXResolver {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    static let buttonRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTab", "AXMenuItem",
    ]
    static let interactiveRoles: Set<String> = textRoles.union(buttonRoles).union([
        "AXCell", "AXRow", "AXMenuBarItem", "AXDisclosureTriangle", "AXImage", "AXStaticText",
    ])
    static let roleWords: [String: Set<String>] = [
        "field": textRoles,
        "box": textRoles,
        "input": textRoles,
        "textbox": textRoles,
        "searchbox": textRoles,
        "bar": textRoles,
        "button": buttonRoles,
        "link": ["AXLink"],
        "checkbox": ["AXCheckBox"],
        "tab": ["AXTab", "AXRadioButton"],
        "menu": ["AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem"],
    ]
    static let ordinals: [String: Int] = [
        "first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3,
        "fourth": 4, "4th": 4, "fifth": 5, "5th": 5, "sixth": 6, "6th": 6,
        "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10, "last": -1,
    ]
    static let stopWords: Set<String> = [
        "the", "a", "an", "on", "in", "of", "to", "at", "for", "please", "that", "this", "it",
        "one", "item", "element", "named", "called", "labeled", "with", "list", "page", "screen",
        "window", "click", "open", "press", "tap",
    ]

    public static func words(_ text: String) -> [String] {
        let lower = text.lowercased()
        let pattern = #"[a-z0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = lower as NSString
        return regex.matches(in: lower, range: NSRange(location: 0, length: ns.length)).map { m in
            let w = ns.substring(with: m.range)
            if w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") {
                return String(w.dropLast())
            }
            return w
        }
    }

    static func candidateText(_ c: AXElementInfo) -> String {
        [c.title, c.label, c.placeholder, c.id, c.value].compactMap { $0 }.joined(separator: " ")
    }

    public static func describe(_ c: AXElementInfo) -> String {
        let name = [c.title, c.label, c.placeholder, c.id].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        return name.isEmpty ? c.role : "\(c.role) '\(name)'"
    }

    static func score(_ targetWords: [String], roles: Set<String>?, candidate c: AXElementInfo) -> Double {
        guard c.w > 0 && c.h > 0 else { return 0 }
        let cw = Set(words(candidateText(c)))
        var s: Double
        if targetWords.isEmpty {
            s = roles == nil ? 0 : 0.6
        } else {
            let hit = targetWords.filter { w in
                cw.contains(w) || cw.contains(where: { $0.count > 2 && ($0.hasPrefix(w) || w.hasPrefix($0)) })
            }.count
            s = Double(hit) / Double(targetWords.count)
        }
        if let roles {
            s = roles.contains(c.role) ? s + 0.3 : s * 0.5
        }
        if c.role == "AXStaticText" {
            s *= 0.8
        } else if !interactiveRoles.contains(c.role) {
            s *= 0.6
        }
        return min(s, 1.0)
    }

    /// Best AX element match for a natural-language description, including ordinals ("second result").
    public static func match(_ target: String, in candidates: [AXElementInfo], threshold: Double = 0.5) -> ResolvedTarget? {
        let toks = words(target)
        let ordinal = toks.compactMap { ordinals[$0] }.first
        var roles: Set<String>?
        for t in toks {
            if let r = roleWords[t] {
                roles = (roles ?? []).union(r)
            }
        }
        let content = toks.filter { !stopWords.contains($0) && ordinals[$0] == nil && roleWords[$0] == nil }
        let scored = candidates.map { (score: score(content, roles: roles, candidate: $0), el: $0) }.filter { $0.score > 0 }
        guard let best = scored.map(\.score).max(), best >= threshold else { return nil }

        let chosen: (score: Double, el: AXElementInfo)
        if let ordinal {
            let near = scored.filter { $0.score >= best - 0.15 }
            var counts: [String: Int] = [:]
            for item in near { counts[item.el.role, default: 0] += 1 }
            guard let dominantRole = counts.max(by: { a, b in
                if a.value != b.value { return a.value < b.value }
                let aGood = interactiveRoles.contains(a.key) && a.key != "AXStaticText"
                let bGood = interactiveRoles.contains(b.key) && b.key != "AXStaticText"
                return !aGood && bGood
            })?.key else { return nil }
            let ordered = near.map(\.el)
                .filter { $0.role == dominantRole }
                .sorted { a, b in
                    let ay = Int((Double(a.y) / 8.0).rounded())
                    let by = Int((Double(b.y) / 8.0).rounded())
                    return ay != by ? ay < by : a.x < b.x
                }
            guard !ordered.isEmpty else { return nil }
            let index = ordinal == -1 ? ordered.count - 1 : ordinal - 1
            guard index >= 0 && index < ordered.count else { return nil }
            chosen = (best, ordered[index])
        } else {
            guard let top = scored.max(by: { a, b in
                a.score != b.score ? a.score < b.score : a.el.y > b.el.y
            }) else { return nil }
            chosen = top
        }
        let c = chosen.el
        return ResolvedTarget(
            x: c.x + c.w / 2,
            y: c.y + c.h / 2,
            label: describe(c),
            via: "ax",
            score: chosen.score,
            role: c.role
        )
    }
}
