#if DEV
import AppKit
import WingmanCore

/// Test-only: `open Wingman.app --args --run "request" --run "request" --log /path [--dry] [--dump]`
@MainActor enum DevDriver {
    static func start(_ d: AppDelegate) -> Bool {
        let a = CommandLine.arguments
        func values(_ k: String) -> [String] { a.indices.filter { a[$0] == k && $0 + 1 < a.count }.map { a[$0 + 1] } }
        let runs = values("--run")
        guard let path = values("--log").first, !runs.isEmpty || a.contains("--dump") || a.contains("--brain") || a.contains("--hear") else { return false }
        FileManager.default.createFile(atPath: path, contents: nil)
        let file = FileHandle(forWritingAtPath: path)!
        let t0 = Date()
        d.log = { s in file.write(Data(String(format: "%7.2f  %@\n", Date().timeIntervalSince(t0), s).utf8)) }
        d.unattended = true
        d.log("accessibility \(AXIsProcessTrusted()) watch \(d.watch.start()) pictures \(CGPreflightScreenCaptureAccess()) front \(MacHands.front?.localizedName ?? "-")")
        Task {
            if a.contains("--brain") { await brainCheck(d) }
            for f in values("--hear") {
                do { try await d.listener.hear(URL(fileURLWithPath: f)) } catch { d.log("speech ERROR \(error)"); continue }
                if a.contains("--act") { await d.finishTalk(); await finish(d); continue }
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
            let before = MacHands.front, wait = values("--idle").first.flatMap(Double.init) ?? 0
            for r in runs {
                // Don't take the screen from someone who is using it.
                let any = CGEventType(rawValue: ~0)!
                while CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) < wait { try? await Task.sleep(for: .milliseconds(500)) }
                d.brain.warm(.sonnet)
                d.log("REQUEST \(r)")
                d.start(r)
                await finish(d)
                try? await Task.sleep(for: .milliseconds(400))
                let s = await d.hands.snapshot(image: false)
                if ["TextEdit", "Calculator", "Finder"].contains(s.app) { d.log("AFTER " + s.describe().prefix(700)) } else { d.log("AFTER \(s.app)") }
            }
            if !runs.isEmpty { before?.activate() }
            d.log("END"); NSApp.terminate(nil)
        }
        return true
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
    }
}

private extension Snapshot {
    static let sampleForCheck = "SCREEN:\nAPP: TextEdit\nWINDOW: Untitled\n1 textarea 'Document' [focused]\n2 button 'Bold'\n"
}
#endif
