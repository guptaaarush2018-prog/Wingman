import AppKit
import ApplicationServices
import ScreenCaptureKit
import WingmanCore

/// Marks our own input so the watcher doesn't mistake it for the user's.
let wingmanMark: Int64 = 0x57494E47

/// Installed apps by lowercase name.
final class AppIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String: String] = [:]
    init() { refresh() }

    func refresh() {
        let fm = FileManager.default
        var found: [String: String] = ["finder": "/System/Library/CoreServices/Finder.app"]
        for dir in [NSHomeDirectory() + "/Applications", "/System/Applications/Utilities", "/System/Applications", "/Applications/Utilities", "/Applications"] {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let p = dir + "/" + f
                if f.hasSuffix(".app") { found[String(f.dropLast(4)).lowercased()] = p; continue }
                guard dir == "/Applications", !f.hasPrefix(".") else { continue }
                for g in (try? fm.contentsOfDirectory(atPath: p)) ?? [] where g.hasSuffix(".app") {
                    if found[String(g.dropLast(4)).lowercased()] == nil { found[String(g.dropLast(4)).lowercased()] = p + "/" + g }
                }
            }
        }
        lock.withLock { paths = found }
    }
    var names: [String: String] {
        lock.withLock { paths.mapValues { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } }
    }
    func path(_ name: String) -> String? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        return lock.withLock { paths[n] ?? paths[n.hasSuffix(".app") ? String(n.dropLast(4)) : n + ".app"] }
    }
}

/// Reads the screen and does the clicking and typing. AX calls block, so everything runs on one private queue.
final class MacHands: Hands, @unchecked Sendable {
    let apps: AppIndex
    let dryRun: Bool
    /// Called with the screen point about to be used, for the visible cursor.
    var onPoint: (@Sendable (CGPoint) -> Void)?
    var onDry: (@Sendable (String) -> Void)?
    private let queue = DispatchQueue(label: "wingman.hands", qos: .userInteractive)
    private var refs: [Int: AXUIElement] = [:]
    private var last = Snapshot(app: "", bundleID: "", window: "", elements: [])
    private var expectedPid: pid_t = 0
    private var woken = Set<pid_t>()
    private var readyAt = Date.distantPast

    init(apps: AppIndex, dryRun: Bool = false) { self.apps = apps; self.dryRun = dryRun }

    private func on<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    // MARK: reading

    /// The front app that isn't us.
    static var front: NSRunningApplication? {
        let f = NSWorkspace.shared.frontmostApplication
        if f?.processIdentifier != getpid() { return f }
        return NSWorkspace.shared.menuBarOwningApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
    }

    /// Reads the screen a moment early, while the last words are still being turned into text.
    func prefetch() async {
        _ = await snapshot(image: false)
        await on { [self] in readyAt = Date() }
    }

    func begin() async {
        await on { [self] in
            let pid = Self.front?.processIdentifier ?? 0
            if pid != expectedPid { expectedPid = pid; readyAt = .distantPast }
        }
    }

    #if DEV
    /// Which app macOS says is at this point.
    func pidAt(_ p: CGPoint) async -> pid_t? { await on { [self] in hit(p)?.pid } }
    #endif

    func snapshot(image: Bool) async -> Snapshot {
        var snap: Snapshot = await on { [self] in
            guard let app = Self.front else { return Snapshot(app: "none", bundleID: "", window: "", elements: []) }
            let fresh = Date().timeIntervalSince(readyAt) < 1.5 && app.processIdentifier == expectedPid
            readyAt = .distantPast
            if fresh { return last }
            wake(app)
            var r = ScreenReader().read(app)
            // Web pages and Electron apps build their list only once asked, so give them a moment.
            var tries = 0
            while r.snapshot.elements.count < 4, tries < 3 { usleep(150_000); r = ScreenReader().read(app); tries += 1 }
            refs = r.refs; expectedPid = app.processIdentifier; last = r.snapshot
            return r.snapshot
        }
        if image, let shot = await Self.picture() {
            snap.pngBase64 = shot.png.base64EncodedString(); snap.imageRect = shot.rect; snap.imageWidth = shot.width
            let s = snap
            await on { [self] in last = s }
        }
        return snap
    }

    private func wake(_ app: NSRunningApplication) {
        guard woken.insert(app.processIdentifier).inserted else { return }
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(e, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    static func picture() async -> (png: Data, rect: CGRect, width: Double)? {
        guard CGPreflightScreenCaptureAccess(), let app = front,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let mine = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width > 80 }
        // A full-screen app also has thin title strips and floating panels, so take the window that is being read.
        let focus = AXUIElementCreateApplication(app.processIdentifier).element("AXFocusedWindow")?.frame
        let same = focus.flatMap { f in mine.first { abs($0.frame.minX - f.minX) + abs($0.frame.minY - f.minY) + abs($0.frame.width - f.width) + abs($0.frame.height - f.height) < 8 } }
        guard let w = same ?? mine.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
        let cfg = SCStreamConfiguration()
        let scale = min(1, 1280 / w.frame.width)
        cfg.width = Int(w.frame.width * scale); cfg.height = Int(w.frame.height * scale); cfg.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg),
              let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return nil }
        return (png, w.frame, Double(cfg.width))
    }

    private func screenPoint(_ x: Double, _ y: Double) -> CGPoint? {
        guard last.imageWidth > 0 else { return nil }
        let k = last.imageRect.width / last.imageWidth
        let p = CGPoint(x: last.imageRect.minX + x * k, y: last.imageRect.minY + y * k)
        return last.imageRect.contains(p) ? p : nil
    }

    private func hit(_ p: CGPoint) -> AXUIElement? {
        var e: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &e)
        return e
    }

    func context(for action: Action, typed: String) async -> GateContext {
        await on { [self] in
            let guarded = Protected.load()
            var c = GateContext(typed: typed, guarded: guarded, blocking: guarded.blocking)
            if case .open(let name) = action {
                c.openPath = apps.path(name)
                c.openBundleID = c.openPath.flatMap { Bundle(path: $0)?.bundleIdentifier }
            }
            guard let app = Self.front else { return c }
            c.app = app.localizedName ?? ""; c.bundleID = app.bundleIdentifier ?? ""
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.6)
            let window = root.element("AXFocusedWindow")
            c.window = window?.string("AXTitle") ?? ""
            switch action {
            case .click(let id, _), .type(_, let id?, _):
                if let r = refs[id], r.string("AXRole") != nil { c.target = AX.read(r, id: id) }
            case .clickAt(let x, let y, _):
                if let p = screenPoint(x, y), let e = hit(p), e.pid == app.processIdentifier { c.target = AX.read(e) }
            default: break
            }
            switch action {
            case .key, .type:
                if let f = root.element("AXFocusedUIElement") { c.focused = AX.read(f); c.focused?.focused = true }
                let holder = window?.elements("AXSheets").first ?? window
                if let b = holder?.element("AXDefaultButton") { c.defaultButton = AX.read(b) }
            default: break
            }
            return c
        }
    }

    // MARK: acting

    func perform(_ action: Action, control: RunControl) async throws {
        if dryRun { onDry?("DRY \(action)"); return }
        let r: Result<Void, Error> = await on { [self] in Result { try act(action, control) } }
        try r.get()
        if case .open = action { await settle() }
        if case .url = action { try? await Task.sleep(for: .milliseconds(500)); await settle() }
    }

    /// Waits for the front app to have a window, so the next step lands in it.
    private func settle() async {
        for _ in 0..<40 {
            let ready: Bool = await on { [self] in
                guard let app = Self.front, app.isFinishedLaunching, app.processIdentifier == expectedPid || expectedPid == 0 else { return false }
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.3)
                return root.element("AXFocusedWindow") != nil || app.bundleIdentifier == "com.apple.finder"
            }
            if ready { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func sameApp() throws -> pid_t {
        guard let f = Self.front else { throw HandsError.failed("no app in front") }
        guard expectedPid == 0 || f.processIdentifier == expectedPid else {
            throw HandsError.failed("\(f.localizedName ?? "Another app") came to the front; look again")
        }
        return f.processIdentifier
    }

    private func act(_ action: Action, _ control: RunControl) throws {
        guard control.state == .running else { throw HandsError.interrupted }
        switch action {
        case .open(let name):
            guard let path = apps.path(name) else { throw HandsError.failed("no app called \(name)") }
            let done = DispatchSemaphore(value: 0)
            var opened: NSRunningApplication?, failure: String?
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: cfg) { a, e in
                opened = a; failure = e?.localizedDescription; done.signal()
            }
            guard done.wait(timeout: .now() + 12) == .success, let opened else { throw HandsError.failed(failure ?? "\(name) is slow to open") }
            for _ in 0..<60 where Self.front?.processIdentifier != opened.processIdentifier {
                guard control.state == .running else { throw HandsError.interrupted }
                usleep(50_000)
            }
            expectedPid = opened.processIdentifier
        case .url(let raw):
            guard let u = URL(string: raw.contains("://") ? raw : "https://" + raw) else { throw HandsError.failed("bad link") }
            guard NSWorkspace.shared.open(u) else { throw HandsError.failed("couldn't open the link") }
            expectedPid = 0
        case .volume(let v): try volume(v)
        case .menu(let path): try menu(path, pid: sameApp())
        case .key(let k):
            guard let combo = KeyCombo(k) else { throw HandsError.failed("unknown key \(k)") }
            press(combo, pid: try sameApp())
        case .type(let text, let id, let clear):
            let pid = try sameApp()
            if let id { try focus(id, pid: pid) }
            if clear { press(KeyCombo("cmd+a")!, pid: pid); usleep(40_000) }
            try type(text, pid: pid, control)
        case .click(let id, let kind):
            _ = try sameApp()
            guard let e = refs[id] else { throw HandsError.failed("no item \(id)") }
            try click(e, kind)
        case .clickAt(let x, let y, let kind):
            let pid = try sameApp()
            guard let p = screenPoint(x, y) else { throw HandsError.failed("no picture to point at; use look with image") }
            guard hit(p)?.pid == pid else { throw HandsError.failed("something else covers that spot") }
            mouse(p, kind)
        case .scroll(let dir, let pages, let id): try scroll(dir, pages, id.flatMap { refs[$0] }, pid: sameApp(), control)
        default: break
        }
    }

    private func click(_ e: AXUIElement, _ kind: ClickKind) throws {
        guard let role = e.string("AXRole") else { throw HandsError.failed("that item is gone") }
        if let f = e.frame { onPoint?(CGPoint(x: f.midX, y: f.midY)) }
        let acts = e.actions
        // Pressing through Accessibility leaves the user's pointer alone and can't miss.
        let pressable = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXLink", "AXDisclosureTriangle", "AXTab"]
        if kind == .left, acts.contains("AXPress"), pressable.contains(role) {
            let r = AXUIElementPerformAction(e, "AXPress" as CFString)
            // A press that opens a dialog can time out although it worked.
            if r == .success || r == .cannotComplete { return }
        }
        if kind == .right, acts.contains("AXShowMenu"), AXUIElementPerformAction(e, "AXShowMenu" as CFString) == .success { return }
        if kind == .left, role == "AXRow", AXUIElementSetAttributeValue(e, "AXSelected" as CFString, kCFBooleanTrue) == .success { return }
        if acts.contains("AXScrollToVisible") { AXUIElementPerformAction(e, "AXScrollToVisible" as CFString); usleep(60_000) }
        guard let f = e.frame, f.width > 0 else { throw HandsError.failed("that item has no place on screen") }
        let p = CGPoint(x: f.midX, y: f.midY)
        guard hit(p)?.pid == e.pid || hit(p) == nil && e.pid == expectedPid else { throw HandsError.failed("something covers that item") }
        mouse(p, kind)
    }

    private func focus(_ id: Int, pid: pid_t) throws {
        guard let e = refs[id] else { throw HandsError.failed("no item \(id)") }
        if let f = e.frame { onPoint?(CGPoint(x: f.midX, y: f.midY)) }
        let root = AXUIElementCreateApplication(pid)
        func focused() -> Bool { root.element("AXFocusedUIElement").map { CFEqual($0, e) } ?? false }
        if focused() { return }
        AXUIElementSetAttributeValue(e, "AXFocused" as CFString, kCFBooleanTrue)
        for _ in 0..<6 { if focused() { return }; usleep(20_000) }
        try click(e, .left); usleep(100_000)
        // Some fields hand focus to an inner editor, so accept any text input inside the same spot.
        guard let now = root.element("AXFocusedUIElement"), focused() || AX.read(now, deep: false).isTextInput else {
            throw HandsError.failed("couldn't put the cursor in that field")
        }
        if now.string("AXSubrole") == "AXSecureTextField" { throw HandsError.failed("that is a password field") }
    }

    private func mouse(_ p: CGPoint, _ kind: ClickKind) {
        onPoint?(p)
        let back = CGEvent(source: nil)?.location
        let right = kind == .right
        let n = kind == .double ? 2 : 1
        post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)); usleep(15_000)
        for i in 1...n {
            for t: CGEventType in right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: right ? .right : .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); post(e); usleep(12_000)
            }
        }
        if let back { usleep(30_000); CGWarpMouseCursorPosition(back) }
    }

    private func post(_ e: CGEvent?) { e?.setIntegerValueField(.eventSourceUserData, value: wingmanMark); e?.post(tap: .cghidEventTap) }

    /// Keys go straight to the app they are meant for, so they can't land in another one.
    private func press(_ k: KeyCombo, pid: pid_t) {
        var flags: CGEventFlags = []
        if k.modifiers.contains("cmd") { flags.insert(.maskCommand) }
        if k.modifiers.contains("shift") { flags.insert(.maskShift) }
        if k.modifiers.contains("option") { flags.insert(.maskAlternate) }
        if k.modifiers.contains("control") { flags.insert(.maskControl) }
        if k.key == "+" || k.key == "*" { flags.insert(.maskShift) }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: k.code, keyDown: down) else { continue }
            e.flags = flags; e.setIntegerValueField(.eventSourceUserData, value: wingmanMark); e.postToPid(pid)
            usleep(8_000)
        }
        usleep(25_000)
    }

    private func type(_ text: String, pid: pid_t, _ control: RunControl) throws {
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if i > 0 { press(KeyCombo("return")!, pid: pid) }
            var rest = Substring(line)
            while !rest.isEmpty {
                guard control.state == .running else { throw HandsError.interrupted }
                guard Self.front?.processIdentifier == pid else { throw HandsError.failed("another app came to the front while typing") }
                let chunk = Array(String(rest.prefix(16)).utf16); rest = rest.dropFirst(16)
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    e.flags = []
                    e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    e.setIntegerValueField(.eventSourceUserData, value: wingmanMark); e.postToPid(pid)
                }
                usleep(9_000)
            }
        }
        usleep(30_000)
    }

    private func menu(_ path: [String], pid: pid_t) throws {
        guard let bar = AXUIElementCreateApplication(pid).element("AXMenuBar") else { throw HandsError.failed("no menu bar") }
        func norm(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespaces)
        }
        var items = bar.elements("AXChildren"), current: AXUIElement?
        for part in path {
            let named = items.map { ($0, $0.string("AXTitle") ?? "") }
            guard let m = named.first(where: { norm($0.1) == norm(part) }) else {
                throw HandsError.failed("no “\(part)” there; choices: " + named.map(\.1).filter { !$0.isEmpty }.prefix(30).joined(separator: ", "))
            }
            current = m.0
            items = m.0.elements("AXChildren").first?.elements("AXChildren") ?? []
        }
        guard let current else { return }
        guard (current.get("AXEnabled") as? NSNumber)?.boolValue != false else { throw HandsError.failed("\(path.last!) is greyed out") }
        let r = AXUIElementPerformAction(current, "AXPress" as CFString)
        guard r == .success || r == .cannotComplete else { throw HandsError.failed("the menu didn't respond") }
        usleep(60_000)
    }

    private func scroll(_ dir: Direction, _ pages: Double, _ target: AXUIElement?, pid: pid_t, _ control: RunControl) throws {
        let root = AXUIElementCreateApplication(pid)
        let window = root.element("AXFocusedWindow")
        guard let area = (target ?? biggestScroll(window) ?? window)?.frame else { throw HandsError.failed("nothing to scroll") }
        let p = CGPoint(x: area.midX, y: area.midY)
        guard hit(p)?.pid == pid else { throw HandsError.failed("something covers the area to scroll") }
        onPoint?(p)
        let vertical = [.up, .down, .top, .bottom].contains(dir)
        let sign: Double = [.up, .left, .top].contains(dir) ? 1 : -1
        let far = dir == .top || dir == .bottom
        var left = far ? 60_000 : pages * Double(vertical ? area.height : area.width)
        let back = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(p)
        defer { if let back { CGWarpMouseCursorPosition(back) } }
        while left > 0 {
            guard control.state == .running else { throw HandsError.interrupted }
            let d = min(left, far ? 3000 : 90); left -= d
            let n = Int32(sign * d)
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: vertical ? n : 0, wheel2: vertical ? 0 : n, wheel3: 0)
            e?.location = p; post(e); usleep(9_000)
        }
        usleep(40_000)
    }

    private func biggestScroll(_ window: AXUIElement?) -> AXUIElement? {
        guard let window else { return nil }
        var best: (AXUIElement, CGFloat)?, queue: [(AXUIElement, Int)] = [(window, 0)], seen = 0
        while !queue.isEmpty, seen < 120 {
            let (e, d) = queue.removeFirst(); seen += 1
            let v = e.many(["AXRole", "AXPosition", "AXSize", "AXChildren"])
            if let r = v[0] as? String, r == "AXScrollArea" || r == "AXWebArea", let f = AX.rect(v[1], v[2]) {
                let area = f.width * f.height
                if area > (best?.1 ?? 0) { best = (e, area) }
                continue
            }
            if d < 9 { queue += (v[3] as? [AXUIElement] ?? []).prefix(30).map { ($0, d + 1) } }
        }
        return best?.0
    }

    private func volume(_ v: String) throws {
        let script: String
        switch v.lowercased() {
        case "up": script = "set volume output volume ((output volume of (get volume settings)) + 12)"
        case "down": script = "set volume output volume ((output volume of (get volume settings)) - 12)"
        case "mute": script = "set volume with output muted"
        case "unmute": script = "set volume without output muted"
        default:
            guard let n = Int(v), (0...100).contains(n) else { throw HandsError.failed("volume goes from 0 to 100") }
            script = "set volume output volume \(n)"
        }
        var err: NSDictionary?
        DispatchQueue.main.sync { _ = NSAppleScript(source: script)?.executeAndReturnError(&err) }
        if err != nil { throw HandsError.failed("couldn't change the volume") }
    }
}
