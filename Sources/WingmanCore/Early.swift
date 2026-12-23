import Foundation

/// What can safely begin while the user is still talking. Only opening an app counts: it is quick to undo and loses nothing.
public enum Early {
    /// `sure` means the next word shows the name is complete. Otherwise wait to see whether more words come.
    public static func app(in heard: String, apps: [String: String]) -> (name: String, sure: Bool)? {
        let s = Instant.plain(heard)
        guard let verb = ["open up ", "open ", "launch ", "switch to "].first(where: s.hasPrefix) else { return nil }
        var words = s.dropFirst(verb.count).split(separator: " ").map(String.init)
        if let w = words.first, ["the", "my"].contains(w) { words.removeFirst() }
        for n in stride(from: min(words.count, 5), to: 0, by: -1) {
            let raw = words.prefix(n).joined(separator: " ")
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
            guard let app = apps[name] ?? apps[Instant.aliases[name] ?? ""] else { continue }
            if n == words.count { return (app, raw != name) }
            // "open notes folder" and "open mail settings" are about something else.
            return raw != name || ["and", "then", "app", "to", "so"].contains(words[n]) ? (app, true) : nil
        }
        return nil
    }
}
