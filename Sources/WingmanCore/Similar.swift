import Foundation

/// What the owner said to a yes-or-no question. `always` covers similar steps until the context is cleared.
public enum Answer: Equatable, Sendable { case no, yes, always }

/// The steps one "always" covers: the same button or key in the same app, and in a browser on the same page.
public struct Similar: Hashable, Sendable {
    let key: String
    public let title: String
    public static func == (a: Similar, b: Similar) -> Bool { a.key == b.key }
    public func hash(into h: inout Hasher) { h.combine(key) }
}

extension Gate {
    /// Money, permissions, accounts and things with no undo get a fresh question every time.
    private static let onceOnly = try! NSRegularExpression(pattern: #"\b(buy|purchase|pay|place order|order now|check ?out|subscribe|"# +
        #"donate|transfer|withdraw|book now|bid|confirm|allow|authorize|authorise|approve|accept|agree|grant|install|uninstall|"# +
        #"sign out|log out|deactivate|close account|erase|wipe|destroy|reset|empty|immediately|permanently|forever|"# +
        #"merge|push|deploy|force quit|shut down|restart)\b"#, options: .caseInsensitive)

    /// Nil when an "always" isn't on offer. Only call this for a step `judge` wants a yes for.
    public static func similar(_ action: Action, _ c: GateContext) -> Similar? {
        let bundle = c.bundleID.lowercased()
        // One Return in a terminal can be any command, and one switch in Settings any setting.
        guard !bundle.isEmpty, !terminals.contains(bundle), !editors.contains(bundle), !scripting.contains(bundle),
              bundle != "com.apple.systempreferences" else { return nil }
        var place = c.app, page = ""
        if browser(bundle) {
            // Counts such as "Inbox (3)" change all the time, so only the letters matter.
            page = String(c.window.lowercased().filter(\.isLetter))
            guard !page.isEmpty else { return nil }
            place = "this page"
        }
        func made(_ what: String, _ title: String) -> Similar {
            Similar(key: [bundle, page, what].joined(separator: "\n"), title: "\(title) in \(place)")
        }
        func pressing(_ label: String) -> Similar? {
            let all = NSRange(label.startIndex..., in: label)
            guard !label.isEmpty, onceOnly.firstMatch(in: label, range: all) == nil else { return nil }
            // Finder's own Delete skips the Trash.
            if bundle == "com.apple.finder", label.lowercased().contains("delete") { return nil }
            return made("press " + label.lowercased(), "“\(Snapshot.clean(label, 40))”")
        }
        func pressingReturn() -> Similar? {
            // Same order as judgeReturn: Return counts as whatever it presses.
            if let b = c.defaultButton, isRisky(b.label) { return pressing(b.label) }
            if let f = c.focused {
                if f.secure { return nil }
                if ["button", "link", "menuitem", "checkbox", "switch"].contains(f.role) { return pressing(f.label) }
            }
            return made("key return", "Return")
        }

        switch action {
        case .click, .clickAt: return pressing(c.target?.label ?? "")
        case .menu(let path): return pressing(path.joined(separator: " > "))
        case .type(let text, _, _): return text.contains(where: \.isNewline) ? pressingReturn() : nil
        case .key(let combo):
            guard let k = KeyCombo(combo) else { return nil }
            if k.key == "return", k.modifiers.isEmpty || k.modifiers == ["shift"] { return pressingReturn() }
            if k.key == "space" { return pressing(c.focused?.label ?? "") }
            // Cmd-Q variants log out, and Delete with two modifiers skips or empties the Trash.
            if k.key == "q" || (["delete", "forwarddelete"].contains(k.key) && k.modifiers.count > 1) { return nil }
            return made("key " + k.pretty, k.pretty)
        default: return nil
        }
    }
}
