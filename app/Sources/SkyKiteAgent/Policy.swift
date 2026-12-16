import Foundation
import SkyKiteCore

public enum Policy {
    public enum Decision: Equatable, Sendable { case allow, assess, confirm, block }

    public static func isScripted(_ spec: String) -> Bool {
        spec.split(separator: ":", maxSplits: 1).first?.lowercased() == "fake"
    }

    public static func check(_ cmd: Command, held: Set<String>) -> Decision {
        if case .type(let text) = cmd {
            let deny = #"(?i)(rm\s+-[a-z]*r[a-z]*f|rm\s+-[a-z]*f[a-z]*r|\bsudo\b|\bmkfs\b|\bdd\s+if=|:\(\)\s*\{|curl[^|]*\|\s*(ba|z)?sh|wget[^|]*\|\s*(ba|z)?sh|\bdiskutil\s+erase|csrutil\s+disable)"#
            if text.range(of: deny, options: .regularExpression) != nil { return .block }
        }
        if !held.isEmpty && (cmd.isMutating || cmd.verb == "move") { return .confirm }
        switch cmd {
        case .drag, .hold, .holdMouse:
            return .confirm
        case .press(let keys):
            let combo = Set(keys.map { $0.hasPrefix("right") && $0 != "right" ? String($0.dropFirst(5)) : $0 })
            let must: [Set<String>] = [
                ["cmd", "v"], ["control", "v"], ["cmd", "delete"], ["cmd", "q"], ["cmd", "option", "escape"],
            ]
            if must.contains(where: { $0.isSubset(of: combo) }) { return .confirm }
            let navigation: Set<String> = [
                "up", "down", "left", "right", "tab", "escape", "pageup", "pagedown", "home", "end", "space",
            ]
            if combo.isSubset(of: navigation) { return .allow }
            return .assess
        case .type, .click, .double:
            return .assess
        default:
            return .allow
        }
    }

    public static func sensitive(_ text: String) -> Bool {
        text.range(
            of: #"(?i)\b(send|delete|remove|erase|trash|buy|purchase|pay|transfer|publish|post|submit|checkout|confirm|uninstall|format|sign out)\b|删除|付款|下单|发送|发布|提交|转账|清空"#,
            options: .regularExpression
        ) != nil
    }

    public static func pixels(_ line: ParsedLine, width: Int, height: Int) -> ParsedLine? {
        guard let cmd = line.command else { return line }
        func x(_ v: Int) -> Int { min(max(0, v), 999) * width / 1000 }
        func y(_ v: Int) -> Int { min(max(0, v), 999) * height / 1000 }
        let raw: String
        switch cmd {
        case .move(let a, let b), .double(let a, let b):
            raw = "\(cmd.verb) \(x(a)) \(y(b))"
        case .click(let a, let b, let button, let n):
            raw = "click \(x(a)) \(y(b)) \(button.rawValue) x\(n)"
        case .drag(let a, let b, let u, let v):
            raw = "drag \(x(a)) \(y(b)) \(x(u)) \(y(v))"
        case .scroll(let a, let b, let dx, let dy):
            raw = "scroll \(x(a)) \(y(b)) \(dx) \(dy)"
        case .inspect(let a, let b, let w, let h):
            guard (0...1000).contains(a), (0...1000).contains(b) else { return nil }
            raw = "inspect \(x(a)) \(y(b)) \(max(1, (min(w, 1000) * width + 500) / 1000)) \(max(1, (min(h, 1000) * height + 500) / 1000))"
        case .highlight(let a, let b, let w, let h, let label):
            guard (0...1000).contains(a), (0...1000).contains(b) else { return nil }
            let pw = max(20, (min(w, 1000) * width + 500) / 1000)
            let ph = max(20, (min(h, 1000) * height + 500) / 1000)
            if let label, !label.isEmpty {
                let escaped = label.replacingOccurrences(of: "\"", with: "\\\"")
                raw = "highlight \(x(a)) \(y(b)) \(pw) \(ph) \"\(escaped)\""
            } else {
                raw = "highlight \(x(a)) \(y(b)) \(pw) \(ph)"
            }
        default:
            return line
        }
        return CommandParser.parse(raw, width: width, height: height, index: line.index)
    }
}
