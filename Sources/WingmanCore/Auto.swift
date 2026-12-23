import Foundation

extension Gate {
    /// Money, permissions, accounts and things with no undo. Auto mode still asks about these.
    private static let ownerOnly = try! NSRegularExpression(pattern: #"\b(buy|purchase|pay|place (your )?order|order now|check ?out|"# +
        #"subscribe|donate|transfer|withdraw|book now|bid|confirm|allow|authorize|authorise|approve|grant|install|uninstall|"# +
        #"sign out|log out|deactivate|(close|delete|remove) (my |your |this )?account|erase|wipe|destroy|reset|empty|"# +
        #"immediately|permanently|forever|force quit|shut down|restart)\b"#, options: .caseInsensitive)
    /// On a page like this even a button called "Continue" can spend money.
    private static let paying = try! NSRegularExpression(pattern: #"\b(check ?out|payment|billing|purchase|place (your )?order)\b"#,
                                                         options: .caseInsensitive)

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Whether auto mode may say yes for the owner. Only call this for a step `judge` wants a yes for;
    /// refusals are never up for discussion.
    public static func autoAccepts(_ action: Action, _ c: GateContext) -> Bool {
        let bundle = c.bundleID.lowercased()
        // One Return in a terminal can be any command, and one switch in Settings any setting.
        guard !bundle.isEmpty, !terminals.contains(bundle), !scripting.contains(bundle),
              bundle != "com.apple.systempreferences", !has(paying, c.window) else { return false }

        func fine(_ label: String) -> Bool {
            if has(ownerOnly, label) { return label.lowercased().contains("cookie") }   // "Allow all cookies"
            // Finder's own Delete skips the Trash.
            return !(bundle == "com.apple.finder" && label.lowercased().contains("delete"))
        }
        /// Editors have a terminal inside, so keys only go to a text box that says it's something else.
        func safeFocus() -> Bool {
            guard editors.contains(bundle) else { return true }
            guard let f = c.focused, f.isTextInput, !f.label.isEmpty else { return false }
            return !f.label.lowercased().contains("terminal")
        }
        func pressing() -> Bool {
            if let b = c.defaultButton, !fine(b.label) { return false }
            guard let f = c.focused else { return true }
            return !f.secure && (f.isTextInput || fine(f.label))
        }

        switch action {
        case .click, .clickAt: return fine(c.target?.label ?? "")
        case .menu(let path): return fine(path.joined(separator: " > "))
        case .type(let text, _, _): return safeFocus() && (!text.contains(where: \.isNewline) || pressing())
        case .key(let combo):
            guard let k = KeyCombo(combo), safeFocus() else { return false }
            switch k.key {
            case "return", "space": return pressing()
            // Two modifiers skip or empty the Trash.
            case "delete", "forwarddelete": return k.modifiers.count < 2
            case "q": return k.modifiers.isEmpty   // Cmd-Q variants log out
            default: return true
            }
        // Links to this Mac, or long enough to carry data away.
        default: return false
        }
    }
}
