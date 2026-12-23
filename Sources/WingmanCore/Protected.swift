import Foundation

/// Apps and words on this Mac that Wingman must leave alone. They come from a local file,
/// ~/Library/Application Support/Wingman/protected.json, so they aren't part of the project.
public struct Protected: Decodable, Equatable, Sendable {
    public struct App: Decodable, Equatable, Sendable {
        public var bundle: String
        public var pathSuffix: String
        public init(bundle: String, pathSuffix: String) { self.bundle = bundle; self.pathSuffix = pathSuffix }
    }

    /// Used in the refusal: "That would touch <name>."
    public var name = "something protected"
    /// Bundle ID prefixes of apps to stay out of.
    public var bundles: [String] = []
    /// Never typed, opened or clicked. Case, spaces, quotes and dashes are ignored.
    public var terms: [String] = []
    /// System Settings windows, by title, where only scrolling is allowed.
    public var windows: [String] = []
    /// A JSON file with a "mode" key. While the mode isn't one of openModes, blockedApps are off limits.
    public var statusFile: String?
    public var openModes: [String] = []
    public var blockedApps: [App] = []
    /// The file is there but can't be understood, so nothing that changes the Mac is allowed.
    public var unreadable = false

    private enum Key: String, CodingKey { case name, bundles, terms, windows, statusFile, openModes, blockedApps }

    public init(name: String = "something protected", bundles: [String] = [], terms: [String] = [], windows: [String] = [],
                blockedApps: [App] = [], unreadable: Bool = false) {
        self.name = name; self.bundles = bundles; self.terms = terms; self.windows = windows
        self.blockedApps = blockedApps; self.unreadable = unreadable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "something protected"
        bundles = try c.decodeIfPresent([String].self, forKey: .bundles) ?? []
        terms = try c.decodeIfPresent([String].self, forKey: .terms) ?? []
        windows = try c.decodeIfPresent([String].self, forKey: .windows) ?? []
        statusFile = try c.decodeIfPresent(String.self, forKey: .statusFile)
        openModes = try c.decodeIfPresent([String].self, forKey: .openModes) ?? []
        blockedApps = try c.decodeIfPresent([App].self, forKey: .blockedApps) ?? []
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Wingman/protected.json")
    }

    /// No file means nothing is protected.
    public static func load(_ url: URL = defaultURL) -> Protected {
        guard FileManager.default.fileExists(atPath: url.path) else { return Protected() }
        guard let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Protected.self, from: d) else {
            return Protected(unreadable: true)
        }
        return p
    }

    /// Read-only look at the status file. If it exists but can't be read, assume the block is on.
    public var blocking: Bool {
        guard let statusFile else { return false }
        let p = (statusFile as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: p) else { return false }
        guard let d = FileManager.default.contents(atPath: p),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let m = o["mode"] as? String else { return true }
        return !openModes.contains(m)
    }
}
