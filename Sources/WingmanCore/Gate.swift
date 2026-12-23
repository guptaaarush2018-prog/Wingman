import Foundation

public enum Verdict: Equatable, Sendable {
    case allow
    case confirm(String)
    case deny(String)
}

/// What is true on the Mac right before one action runs. Read live, never from the older snapshot.
public struct GateContext: Sendable {
    public var app: String
    public var bundleID: String
    public var window: String
    public var target: Element?          // the element a click or type points at
    public var focused: Element?         // where keys would land
    public var defaultButton: Element?   // what Return presses in this window
    public var openPath: String?         // resolved app for .open
    public var openBundleID: String?
    public var typed: String             // typed in this run since the last Return
    public var guarded: Protected        // what this Mac's owner has fenced off
    public var blocking: Bool            // its blocked apps are off limits right now

    public init(app: String = "", bundleID: String = "", window: String = "", target: Element? = nil,
                focused: Element? = nil, defaultButton: Element? = nil, openPath: String? = nil,
                openBundleID: String? = nil, typed: String = "", guarded: Protected = Protected(), blocking: Bool = false) {
        self.app = app; self.bundleID = bundleID; self.window = window; self.target = target
        self.focused = focused; self.defaultButton = defaultButton; self.openPath = openPath
        self.openBundleID = openBundleID; self.typed = typed
        self.guarded = guarded; self.blocking = blocking
    }
}

/// Decides, without asking Claude, whether an action runs, needs a yes, or is refused.
/// When it can't tell what something does, it asks.
public enum Gate {
    static let ownBundle = "com.aarushgupta.wingman"
    static let terminals: Set<String> = ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                                         "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty"]
    static let scripting: Set<String> = ["com.apple.scripteditor2", "com.apple.shortcuts", "com.apple.automator"]
    static let editors: Set<String> = ["com.microsoft.vscode", "com.todesktop.230313mzl4w4u92"]
    /// Apps where Return only makes a new line, opens an item or works out a sum.
    static let safeReturn: Set<String> = [
        "com.apple.textedit", "com.apple.notes", "com.apple.calculator", "com.apple.finder", "com.apple.iwork.pages",
        "com.apple.iwork.numbers", "com.apple.iwork.keynote", "com.apple.reminders", "com.apple.ical",
        "com.apple.preview", "com.apple.stickies", "com.apple.maps", "com.apple.music", "com.apple.dictionary",
        "com.apple.freeform", "com.apple.weather", "com.apple.clock"]

    static let risky = try! NSRegularExpression(pattern: #"\b(send|resend|post|publish|submit|turn in|hand in|unsubmit|unsend|tweet|"# +
        #"delete|remove|erase|discard|trash|bin|don.?t save|revert|replace|overwrite|clear|reset|uninstall|wipe|destroy|"# +
        #"buy|purchase|pay|place order|order now|check ?out|subscribe|unsubscribe|donate|transfer|withdraw|book now|bid|"# +
        #"confirm|allow|authorize|authorise|approve|accept|agree|grant|install|sign out|log out|deactivate|close account|"# +
        #"merge|push|deploy|force quit|shut down|restart|call|facetime|join|block|report|leave|unfriend|unfollow)\b"#,
        options: .caseInsensitive)

    public static func isRisky(_ label: String) -> Bool {
        risky.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
    }

    /// Ignores case, spaces, quotes and dashes, so splitting a word up doesn't get it through.
    private static func squash(_ text: String) -> String {
        String(text.lowercased().filter { !" -'\"\\\n\t".contains($0) })
    }

    static func touches(_ text: String, _ p: Protected) -> Bool {
        guard !p.terms.isEmpty || !p.bundles.isEmpty else { return false }
        let t = squash(text)
        // The list itself is always off limits, so Wingman can't be talked into changing it.
        return (p.terms + ["protected.json"]).contains { !squash($0).isEmpty && t.contains(squash($0)) }
    }

    static func fenced(_ bundle: String, _ p: Protected) -> Bool {
        let b = bundle.lowercased()
        return p.bundles.contains { !$0.isEmpty && b.hasPrefix($0.lowercased()) }
    }

    public static func judge(_ action: Action, _ c: GateContext) -> Verdict {
        guard action.changesMac else { return .allow }
        let p = c.guarded
        if p.unreadable { return .deny("I can't read protected.json, so I won't change anything.") }
        let reason = "That would touch \(p.name)."
        let bundle = c.bundleID.lowercased()
        func blocked(_ id: String) -> Bool { c.blocking && p.blockedApps.contains { $0.bundle.lowercased() == id } }

        // 1. Refusals.
        switch action {
        case .open(let app):
            if touches(app, p) || touches(c.openPath ?? "", p) || fenced(c.openBundleID ?? "", p) { return .deny(reason) }
            let id = c.openBundleID?.lowercased(), path = c.openPath ?? ""
            if c.blocking, p.blockedApps.contains(where: { $0.bundle.lowercased() == id && path.hasSuffix($0.pathSuffix) }) {
                return .deny("\(app) is blocked right now.")
            }
            return .allow
        case .url(let u):
            return judgeURL(u, p, reason)
        case .volume: return .allow
        default: break
        }
        if bundle == ownBundle { return .deny("I can't control my own window.") }
        if fenced(bundle, p) { return .deny(reason) }
        if touches(c.window, p), !browser(bundle) { return .deny(reason) }
        if blocked(bundle) { return .deny("\(c.app) is blocked right now.") }
        let settings = bundle == "com.apple.systempreferences"
        if settings, p.windows.contains(where: { c.window.lowercased().contains($0.lowercased()) }), !isScroll(action) { return .deny(reason) }

        // 2. Things that need a yes.
        switch action {
        case .click(_, let kind):
            guard let t = c.target else { return .deny("That item isn't there any more.") }
            if touches(t.label, p) || touches(t.value ?? "", p) { return .deny(reason) }
            return judgePress(t, kind, bundle, settings, c.app)
        case .clickAt(_, _, let kind):
            guard let t = c.target, !t.label.isEmpty else { return .confirm("Click something I can't read in \(c.app)?") }
            if touches(t.label, p) { return .deny(reason) }
            return judgePress(t, kind, bundle, settings, c.app)
        case .menu(let path):
            let label = path.joined(separator: " > ")
            if touches(label, p) { return .deny(reason) }
            return isRisky(label) || path[0].lowercased() == "shell" ? .confirm("Choose \(label) in \(c.app)?") : .allow
        case .type(let text, _, let clear):
            let into = c.target ?? c.focused
            if into?.secure == true { return .deny("I don't type into password fields.") }
            if touches(c.typed + text, p) { return .deny(reason) }
            if text.contains(where: \.isNewline) {
                return judgeReturn(c, bundle, typed: c.typed + text)
            }
            if clear, let v = into?.value, v.count > 200 { return .confirm("Replace all the text in \(name(into, c.app))?") }
            return .allow
        case .key(let combo):
            return judgeKey(combo, c, bundle, settings)
        case .scroll: return .allow
        default: return .allow
        }
    }

    private static func isScroll(_ a: Action) -> Bool { if case .scroll = a { return true }; return false }
    private static func name(_ e: Element?, _ app: String) -> String {
        guard let e, !e.label.isEmpty else { return app }
        return "“\(Snapshot.clean(e.label, 60))”"
    }

    static func browser(_ b: String) -> Bool {
        ["com.nimbus.browser", "com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "company.thebrowser.browser",
         "com.microsoft.edgemac", "com.brave.browser", "com.openai.atlas"].contains(b)
    }

    static func judgeURL(_ raw: String, _ p: Protected, _ reason: String) -> Verdict {
        let text = raw.contains("://") || raw.hasPrefix("mailto:") ? raw : "https://" + raw
        guard let u = URL(string: text), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = u.host?.lowercased() else { return .deny("I only open http and https links.") }
        if touches(text.removingPercentEncoding ?? text, p) { return .deny(reason) }
        if ["localhost", "0.0.0.0", "::1", "[::1]"].contains(host) || host.hasPrefix("127.") {
            return .confirm("Open \(Snapshot.clean(text, 80)), a page run by this Mac?")
        }
        if text.count > 300 { return .confirm("Open a very long link to \(host)? It may carry data with it.") }
        return .allow
    }

    static func judgePress(_ t: Element, _ kind: ClickKind, _ bundle: String, _ settings: Bool, _ app: String) -> Verdict {
        if kind == .right { return .allow }           // only opens a menu; its items are judged when clicked
        let ask = Verdict.confirm("Click \(name(t, "an unnamed \(t.role)")) in \(app)?")
        if t.isTextInput { return .allow }
        if bundle == "com.apple.calculator" { return .allow }   // "All Clear" only resets a sum
        if scripting.contains(bundle) || terminals.contains(bundle) { return ask }
        if settings, ["button", "checkbox", "switch", "radio", "popup", "menuitem"].contains(t.role) { return ask }
        let words = t.label.split(separator: " ").count
        // Long link and row names are headlines or message previews, not commands.
        let content = ["link", "row", "cell", "text", "image", "group"].contains(t.role)
        if content && words > 6 { return .allow }
        if t.label.isEmpty { return ["button", "link", "menuitem", "image"].contains(t.role) ? ask : .allow }
        return isRisky(t.label) ? ask : .allow
    }

    /// Return presses the focused button, the window's default button, or sends whatever was typed.
    static func judgeReturn(_ c: GateContext, _ bundle: String, typed: String) -> Verdict {
        if terminals.contains(bundle) || editors.contains(bundle) || scripting.contains(bundle) {
            return .confirm("Press Return in \(c.app)? Typed: \(typed.isEmpty ? "(nothing by me)" : Snapshot.clean(typed, 160))")
        }
        if let b = c.defaultButton, isRisky(b.label) { return .confirm("Press Return? It chooses \(name(b, c.app)).") }
        if let f = c.focused {
            if f.secure { return .confirm("Press Return in a password field?") }
            if ["button", "link", "menuitem", "checkbox", "switch"].contains(f.role) {
                return f.label.isEmpty || isRisky(f.label) ? .confirm("Press Return on \(name(f, "an unnamed \(f.role)"))?") : .allow
            }
            if f.role == "search" { return .allow }
            let l = f.label.lowercased()
            if f.role != "textarea" || l.contains("search"),
               ["search", "address", "url", "find", "filter", "location"].contains(where: l.contains) { return .allow }
        }
        if safeReturn.contains(bundle) { return .allow }
        return .confirm("Press Return in \(c.app)? It may send\(typed.isEmpty ? " something" : ": " + Snapshot.clean(typed, 160))")
    }

    static func judgeKey(_ combo: String, _ c: GateContext, _ bundle: String, _ settings: Bool) -> Verdict {
        guard let k = KeyCombo(combo) else { return .deny("I don't know the key “\(combo)”.") }
        let m = k.modifiers
        if m == ["cmd", "option"], k.key == "escape" { return .deny("I don't force apps to quit.") }
        if m.contains("cmd"), ["space", "tab"].contains(k.key) { return .deny("Use open to switch apps.") }
        if c.focused?.secure == true, m.isEmpty, !["tab", "escape"].contains(k.key) { return .deny("I don't type into password fields.") }
        let ask = Verdict.confirm("Press \(k.pretty) in \(c.app)?")
        switch k.key {
        case "return":
            if !m.isEmpty && m != ["shift"] { return .confirm("Press \(k.pretty) in \(c.app)? It often sends.") }
            return judgeReturn(c, bundle, typed: c.typed)
        case "space":
            guard m.isEmpty, let f = c.focused, !f.isTextInput else { return .allow }
            if settings { return ask }
            return ["button", "checkbox", "switch", "link"].contains(f.role) && (f.label.isEmpty || isRisky(f.label)) ? ask : .allow
        case "delete", "forwarddelete":
            // In text it edits; anywhere else it removes a file, message or photo.
            guard c.focused?.isTextInput == true else { return ask }
            return m.contains("cmd") && (m.contains("shift") || m.contains("option")) ? ask : .allow
        case "q" where m.contains("cmd") && (m.contains("shift") || m.contains("control")): return ask
        case "d" where m == ["cmd", "shift"] && bundle == "com.apple.mail": return ask
        case "c", "d", "z" where m == ["control"] && terminals.contains(bundle): return ask
        default: break
        }
        // A plain letter can be a shortcut on a web page or in Mail, so treat it as typing only in text.
        if m.isEmpty, k.key.count == 1, c.focused?.isTextInput != true, !safeReturn.contains(bundle) { return ask }
        return .allow
    }
}

public struct KeyCombo: Equatable, Sendable {
    public let modifiers: Set<String>
    public let key: String

    public init?(_ s: String) {
        var parts = s.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if s.hasSuffix("+") { parts = Array(parts.dropLast(2)) + ["+"] }   // "cmd++"
        guard let last = parts.popLast(), !last.isEmpty else { return nil }
        let names = ["cmd": "cmd", "command": "cmd", "meta": "cmd", "ctrl": "control", "control": "control",
                     "alt": "option", "option": "option", "opt": "option", "shift": "shift"]
        var mods = Set<String>()
        for p in parts { guard let m = names[p] else { return nil }; mods.insert(m) }
        let alias = ["enter": "return", "esc": "escape", "backspace": "delete", "del": "delete", "spacebar": "space",
                     "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
                     "page_up": "pageup", "page_down": "pagedown", "plus": "+", "minus": "-"]
        key = alias[last] ?? last
        modifiers = mods
        guard KeyCombo.codes[key] != nil else { return nil }
    }

    public var code: UInt16 { KeyCombo.codes[key]! }
    public var pretty: String {
        (["control", "option", "shift", "cmd"].filter(modifiers.contains).map { $0.capitalized } + [key.capitalized]).joined(separator: "-")
    }

    public static let codes: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "forwarddelete": 117, "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "+": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40,
        ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, "*": 67,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
}
