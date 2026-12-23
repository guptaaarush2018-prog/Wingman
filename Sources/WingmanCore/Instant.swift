import Foundation

/// Plain commands that need no thinking, so they skip Claude.
public enum Instant {
    /// Lowercase, without the polite words around it.
    static func plain(_ request: String) -> String {
        var s = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        // Speech adds commas: "Hey Claude, open Notes, please."
        for p in ["hey claude", "claude", "please", "can you", "could you", "now"] {
            for q in [p + " ", p + ", "] where s.hasPrefix(q) { s.removeFirst(q.count) }
        }
        for p in ["please", "for me", "now"] {
            for q in [", " + p, " " + p] where s.hasSuffix(q) { s.removeLast(q.count) }
        }
        return s
    }

    /// `apps` maps lowercase app names to their proper names. Returns nil when Claude should handle it.
    public static func parse(_ request: String, apps: [String: String], browserInFront: Bool) -> [Action]? {
        let s = plain(request)
        if let fixed = fixed[s] { return fixed }
        if browserInFront, let page = browser[s] { return page }

        for verb in ["open up ", "open ", "launch ", "switch to ", "go to ", "start "] where s.hasPrefix(verb) {
            var name = String(s.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
            for p in ["the ", "my "] where name.hasPrefix(p) { name.removeFirst(p.count) }
            if name.hasSuffix(" app") { name.removeLast(4) }
            if let app = apps[name] ?? apps[aliases[name] ?? ""] { return [.open(app: app)] }
            if name.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|edu|gov|io|dev|ai|app|co|us|tv)(/\S*)?$"#, options: .regularExpression) != nil {
                return [.url("https://" + name)]
            }
        }
        if let m = s.wholeMatch(of: #/scroll (up|down|left|right)(?: (a little|a bit|a lot|more|again))?/#) {
            let pages = ["a little": 0.3, "a bit": 0.3, "a lot": 3.0][m.2.map(String.init) ?? ""] ?? 0.8
            return [.scroll(Direction(rawValue: String(m.1))!, pages: pages, id: nil)]
        }
        if let m = s.wholeMatch(of: #/(?:set |turn )?(?:the )?volume (?:to )?(\d{1,3})(?:%| percent)?/#), let v = Int(m.1), v <= 100 {
            return [.volume(String(v))]
        }
        return nil
    }

    static let aliases = ["settings": "system settings", "preferences": "system settings", "chrome": "google chrome",
                          "browser": "nimbus", "calendar app": "calendar", "vs code": "visual studio code"]

    static let fixed: [String: [Action]] = {
        var d: [String: [Action]] = [
            "scroll to the top": [.scroll(.top, pages: 1, id: nil)], "scroll to top": [.scroll(.top, pages: 1, id: nil)],
            "go to the top": [.scroll(.top, pages: 1, id: nil)],
            "scroll to the bottom": [.scroll(.bottom, pages: 1, id: nil)], "scroll to bottom": [.scroll(.bottom, pages: 1, id: nil)],
            "go to the bottom": [.scroll(.bottom, pages: 1, id: nil)],
            "page down": [.scroll(.down, pages: 0.9, id: nil)], "page up": [.scroll(.up, pages: 0.9, id: nil)],
            "volume up": [.volume("up")], "turn it up": [.volume("up")], "louder": [.volume("up")],
            "volume down": [.volume("down")], "turn it down": [.volume("down")], "quieter": [.volume("down")],
            "mute": [.volume("mute")], "unmute": [.volume("unmute")],
        ]
        for (names, combo) in [(["copy", "copy that", "copy this"], "cmd+c"), (["paste", "paste it", "paste that"], "cmd+v"),
                               (["undo", "undo that"], "cmd+z"), (["redo", "redo that"], "cmd+shift+z"),
                               (["select all"], "cmd+a"), (["save", "save it", "save this"], "cmd+s"),
                               (["minimize", "minimise", "minimize the window", "minimize this"], "cmd+m"),
                               (["hide this app", "hide this"], "cmd+h"),
                               (["full screen", "make it full screen"], "control+cmd+f"),
                               (["new window", "open a new window"], "cmd+n")] {
            for n in names { d[n] = [.key(combo)] }
        }
        return d
    }()

    static let browser: [String: [Action]] = {
        var d: [String: [Action]] = [:]
        for (names, combo) in [(["new tab", "open a new tab", "open new tab"], "cmd+t"), (["close tab", "close this tab", "close the tab"], "cmd+w"),
                               (["reopen tab", "reopen the last tab", "reopen closed tab"], "cmd+shift+t"),
                               (["reload", "refresh", "reload the page", "refresh the page"], "cmd+r"),
                               (["go back", "back"], "cmd+["), (["go forward", "forward"], "cmd+]"),
                               (["next tab"], "control+tab"), (["previous tab"], "control+shift+tab"),
                               (["zoom in"], "cmd+="), (["zoom out"], "cmd+-")] {
            for n in names { d[n] = [.key(combo)] }
        }
        return d
    }()
}

public enum Model: String, CaseIterable, Sendable {
    case sonnet = "claude-sonnet-5-6", opus = "claude-opus-5-6"
    public var name: String { self == .sonnet ? "Sonnet" : "Opus" }

    /// Sonnet unless the request is plainly hard. Sonnet can also hand over by itself.
    public static func pick(_ request: String) -> (Model, String) {
        let s = request.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["opus:", "opus,", "think hard:"] where s.lowercased().hasPrefix(p) {
            return (.opus, String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces))
        }
        let hard = ["figure out", "compare", "research", "organize", "organise", "reorganize", "plan ", "summarize", "summarise",
                    "clean up", "sort through", "find the best", "troubleshoot"]
        let l = s.lowercased()
        return (hard.contains(where: l.contains) || l.split(separator: " ").count > 45 ? .opus : .sonnet, s)
    }
}
