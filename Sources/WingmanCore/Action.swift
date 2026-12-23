import Foundation

public enum ClickKind: String, Equatable, Sendable { case left, right, double }
public enum Direction: String, Equatable, Sendable { case up, down, left, right, top, bottom }

/// Everything Claude (or an instant command) may ask the Mac to do.
public enum Action: Equatable, Sendable {
    case click(id: Int, kind: ClickKind)
    /// Pixel position in the last screenshot, for things Accessibility can't name.
    case clickAt(x: Double, y: Double, kind: ClickKind)
    case type(text: String, id: Int?, clear: Bool)
    case key(String)
    case scroll(Direction, pages: Double, id: Int?)
    case open(app: String)
    case url(String)
    case menu([String])
    case volume(String)
    case wait(ms: Int)
    case look(image: Bool)
    case say(String)
    case ask(String)
    /// What Claude wants to remember when a fresh Claude takes over partway through.
    case note(String)
    case escalate
    case done(String?)

    public var changesMac: Bool {
        switch self {
        case .wait, .look, .say, .ask, .note, .escalate, .done: return false
        default: return true
        }
    }
}

public enum ActionError: Error, Equatable { case malformed(String) }

extension Action {
    /// One JSON object can stand for two steps: typing with "enter" is a type and then a Return,
    /// so the Return goes through the safety gate on its own.
    public static func parse(_ json: String) throws -> [Action] {
        guard let data = json.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let a = o["a"] as? String else { throw ActionError.malformed(json) }
        func str(_ k: String) -> String? { o[k] as? String }
        func int(_ k: String) -> Int? { (o[k] as? NSNumber)?.intValue ?? str(k).flatMap(Int.init) }
        func num(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        func bool(_ k: String) -> Bool { (o[k] as? NSNumber)?.boolValue ?? false }
        func need<T>(_ v: T?) throws -> T { guard let v else { throw ActionError.malformed(json) }; return v }

        switch a {
        case "click":
            let kind = ClickKind(rawValue: str("kind") ?? "left") ?? .left
            if let id = int("id") { return [.click(id: id, kind: kind)] }
            return [.clickAt(x: try need(num("x")), y: try need(num("y")), kind: kind)]
        case "type":
            let t = Action.type(text: try need(str("text")), id: int("id"), clear: bool("clear"))
            return bool("enter") ? [t, .key("return")] : [t]
        case "key": return [.key(try need(str("k")).lowercased())]
        case "scroll":
            let dir = try need(Direction(rawValue: str("dir") ?? "down"))
            return [.scroll(dir, pages: min(max(num("pages") ?? 1, 0.1), 20), id: int("id"))]
        case "open": return [.open(app: try need(str("app")))]
        case "url": return [.url(try need(str("url")))]
        case "menu":
            let path = (o["path"] as? [String]) ?? (str("path")?.components(separatedBy: ">") ?? [])
            let clean = path.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard clean.count > 1 else { throw ActionError.malformed(json) }
            return [.menu(clean)]
        case "volume": return [.volume(try need(str("to")))]
        case "wait": return [.wait(ms: min(max(int("ms") ?? 300, 0), 5000))]
        case "look": return [.look(image: bool("image"))]
        case "say": return [.say(try need(str("text")))]
        case "ask": return [.ask(try need(str("text")))]
        case "note": return [.note(try need(str("text")))]
        case "escalate": return [.escalate]
        case "done": return [.done(str("text"))]
        default: throw ActionError.malformed(json)
        }
    }
}

/// Pulls complete JSON objects out of streamed text as soon as each one closes.
/// Tolerates arrays, commas, code fences and stray words around them.
public struct ActionStream {
    private var buffer = ""
    private var depth = 0
    private var inString = false
    private var escaped = false

    public init() {}

    public mutating func feed(_ chunk: String) -> [String] {
        var out: [String] = []
        for ch in chunk {
            if depth == 0 {
                if ch == "{" { depth = 1; buffer = "{"; inString = false; escaped = false }
                continue
            }
            buffer.append(ch)
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { out.append(buffer); buffer = "" }
            default: break
            }
        }
        return out
    }
}
