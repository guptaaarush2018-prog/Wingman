#if DEV
import AppKit
import WingmanCore

/// Test-only. `open Wingman.app --args --log /path` and any of:
///   --run "text"            a typed request; can repeat
///   --over f.aiff           says this over the last --run, once it has done its first step
///   --esc                   presses Esc twice during the last --run, after its first step
///   --hear f.aiff [--act]   a spoken one; --act carries it out
///   --idle 20               waits until nobody has touched the Mac for this many seconds before each
///   --dump [--app X] [--private X --title T]   what Claude sees
///   --cursor                shows the cursor and the bar for a few seconds and checks they don't block clicks
///   --auto                  auto mode for this run only
///   --brain, --dry, --image
@MainActor enum DevDriver {
    static func start(_ d: AppDelegate) -> Bool {
        let a = CommandLine.arguments
        func values(_ k: String) -> [String] { a.indices.filter { a[$0] == k && $0 + 1 < a.count }.map { a[$0 + 1] } }
        let runs = values("--run")
        guard let path = values("--log").first, !runs.isEmpty || a.contains("--dump") || a.contains("--brain") || a.contains("--hear") || a.contains("--cursor") else { return false }
        FileManager.default.createFile(atPath: path, contents: nil)
        let file = FileHandle(forWritingAtPath: path)!
        let t0 = Date()
        var acted = false
        d.log = { s in
            if s.hasPrefix("doing(") { acted = true }
            file.write(Data(String(format: "%7.2f  %@\n", Date().timeIntervalSince(t0), s).utf8))
        }
        let wait = values("--idle").first.flatMap(Double.init) ?? 0
        // Don't take the screen from someone who is using it.
        func idle() async {
            let any = CGEventType(rawValue: ~0)!
            while CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) < wait { try? await Task.sleep(for: .milliseconds(500)) }
        }
        d.unattended = true
        d.setAuto(a.contains("--auto"))
        d.log("accessibility \(AXIsProcessTrusted()) watch \(d.watch.start()) pictures \(CGPreflightScreenCaptureAccess()) front \(MacHands.front?.localizedName ?? "-")")
        Task {
            let before = MacHands.front
            if a.contains("--brain") { await brainCheck(d) }
            if a.contains("--cursor") { await idle(); await cursorCheck(d) }
            for f in values("--hear") {
                if a.contains("--act") {
                    try? await d.listener.prepare(); d.brain.warm(.sonnet); try? await Task.sleep(for: .seconds(4)); await idle()
                    d.log("SPEAK \(f)")
                    do { try await d.talk(playing: URL(fileURLWithPath: f)) } catch { d.log("speech ERROR \(error)") }
                    await finish(d); await after(d); continue
                }
                do { try await d.listener.hear(URL(fileURLWithPath: f)) } catch { d.log("speech ERROR \(error)"); continue }
                let t = Date(), words = (try? await d.listener.finish()) ?? "(failed)"
                d.log(String(format: "text %.2f s after the last word: ", Date().timeIntervalSince(t)) + words)
            }
            if a.contains("--dump") {
                // --private App: log counts only, unless the window title has the --title text.
                let hidden = Set(values("--private")), title = values("--title").first
                for app in values("--app").isEmpty ? [""] : values("--app") {
                    if !app.isEmpty { try? await d.hands.perform(.open(app: app), control: RunControl()) }
                    for _ in 0..<2 {
                        let t = Date(), s = await d.hands.snapshot(image: a.contains("--image"))
                        d.log(String(format: "read %@: %d elements in %.0f ms, picture %d KB", s.app, s.elements.count, Date().timeIntervalSince(t) * 1000, (s.pngBase64?.count ?? 0) / 1366))
                        if hidden.contains(app), title == nil || !s.window.contains(title!) { d.log("private window, names not logged"); continue }
                        d.log("\n" + s.describe())
                    }
                }
            }
            if !runs.isEmpty { d.brain.warm(.sonnet); try? await Task.sleep(for: .seconds(6)) }
            if values("--over").first != nil { try? await d.listener.prepare() }
            for (i, r) in runs.enumerated() {
                await idle()
                d.brain.warm(.sonnet)
                d.log("REQUEST \(r)")
                acted = false
                d.start(r)
                if i == runs.count - 1, a.contains("--esc") || values("--over").first != nil {
                    while !acted, d.control != nil { try? await Task.sleep(for: .milliseconds(10)) }
                    try? await Task.sleep(for: .milliseconds(300))
                    if d.control == nil { d.log("ended before the cut-in") }
                    if a.contains("--esc") {
                        d.log("ESC ESC")
                        for down in [true, false, true, false] {
                            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
                            try? await Task.sleep(for: .milliseconds(60))
                        }
                    }
                    if let f = values("--over").first {
                        d.log("SPEAK \(f)")
                        do { try await d.talk(playing: URL(fileURLWithPath: f)) } catch { d.log("speech ERROR \(error)") }
                    }
                }
                await finish(d); await after(d)
            }
            if !runs.isEmpty || a.contains("--act") || a.contains("--cursor") { before?.activate() }
            d.log("END"); NSApp.terminate(nil)
        }
        return true
    }

    private static func after(_ d: AppDelegate) async {
        try? await Task.sleep(for: .milliseconds(400))
        let s = await d.hands.snapshot(image: false)
        if ["TextEdit", "Calculator", "Finder"].contains(s.app) { d.log("AFTER " + s.describe().prefix(700)) } else { d.log("AFTER \(s.app)") }
    }

    /// Points at the middle of the Calculator window and asks macOS what is there with and without the cursor on top.
    private static func cursorCheck(_ d: AppDelegate) async {
        try? await d.hands.perform(.open(app: "Calculator"), control: RunControl())
        guard let app = MacHands.front, let f = AXUIElementCreateApplication(app.processIdentifier).element("AXFocusedWindow")?.frame else { d.log("no window"); return }
        let p = CGPoint(x: f.midX, y: f.midY)
        let without = await d.hands.pidAt(p)
        d.bar.model.status = "Click Equals"; d.bar.model.model = "Sonnet"; d.bar.show(.working)
        d.cursor.point(p)
        try? await Task.sleep(for: .milliseconds(500))
        let with = await d.hands.pidAt(p)
        d.log("CURSOR at \(p) window \(f); app \(app.processIdentifier), hit without \(without ?? 0), with \(with ?? 0)")
        try? await Task.sleep(for: .seconds(4))
        d.cursor.hide(after: 0); d.bar.show(.hidden)
        try? await Task.sleep(for: .milliseconds(400))
    }

    /// Nobody is here to press Continue, so a pause ends the run.
    private static func finish(_ d: AppDelegate) async {
        var paused = 0
        while let c = d.control {
            paused = c.state == .paused ? paused + 1 : 0
            if paused == 60 { d.log("still paused, giving up"); d.stop() }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Talks to Claude directly, with no Mac control: speed, interrupt, then one picture.
    private static func brainCheck(_ d: AppDelegate) async {
        let screen = Snapshot.sampleForCheck
        func ask(_ name: String, _ text: String, png: String? = nil, stopAfter: Int? = nil) async {
            let t = Date(); var first: Double?, all = "", pieces = 0
            do {
                for try await p in d.brain.ask(text, model: .sonnet, pngBase64: png) {
                    if first == nil { first = Date().timeIntervalSince(t) }
                    all += p; pieces += 1
                    if pieces == stopAfter { d.log("  interrupt sent"); d.brain.interrupt() }
                }
            } catch { d.log("  ERROR \(error.localizedDescription)") }
            d.log(String(format: "%@: first text %.2f s, end %.2f s, %d pieces: ", name, first ?? -1, Date().timeIntervalSince(t), pieces) + all.prefix(400))
        }
        d.brain.warm(.sonnet)
        await ask("cold", screen + "REQUEST: make a new document")
        await ask("warm", screen + "REQUEST: write hello there")
        await ask("interrupted", screen + "REQUEST: type a 400 word story about a fox", stopAfter: 5)
        await ask("after interrupt", screen + "REQUEST: make a new document")
        let img = NSImage(size: NSSize(width: 400, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            NSColor.red.setFill(); NSRect(x: 280, y: 30, width: 80, height: 40).fill(); return true
        }
        let png = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        await ask("picture", screen + "The picture shows the window. REQUEST: click the red box", png: png.base64EncodedString())
        d.log("context \(d.brain.warm(.sonnet)?.contextTokens ?? 0) tokens")
        d.clearContext()
        await ask("after clearing", screen + "REQUEST: make a new document")
        d.log("context \(d.brain.warm(.sonnet)?.contextTokens ?? 0) tokens")
    }
}

private extension Snapshot {
    static let sampleForCheck = "SCREEN:\nAPP: TextEdit\nWINDOW: Untitled\n1 textarea 'Document' [focused]\n2 button 'Bold'\n"
}
#endif
