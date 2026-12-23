#if DEV
import AppKit
import WingmanCore

/// Test-only: `open Wingman.app --args --run "request" --run "request" --log /path [--dry] [--dump]`
@MainActor enum DevDriver {
    static func start(_ d: AppDelegate) -> Bool {
        let a = CommandLine.arguments
        func values(_ k: String) -> [String] { a.indices.filter { a[$0] == k && $0 + 1 < a.count }.map { a[$0 + 1] } }
        let runs = values("--run")
        guard let path = values("--log").first, !runs.isEmpty || a.contains("--dump") else { return false }
        FileManager.default.createFile(atPath: path, contents: nil)
        let file = FileHandle(forWritingAtPath: path)!
        let t0 = Date()
        d.log = { s in file.write(Data(String(format: "%7.2f  %@\n", Date().timeIntervalSince(t0), s).utf8)) }
        d.unattended = true
        d.log("accessibility \(AXIsProcessTrusted()) watch \(d.watch.start()) pictures \(CGPreflightScreenCaptureAccess()) front \(MacHands.front?.localizedName ?? "-")")
        Task {
            if a.contains("--dump") {
                for app in values("--app") { try? await d.hands.perform(.open(app: app), control: RunControl()) }
                let t = Date(), s = await d.hands.snapshot(image: a.contains("--image"))
                d.log(String(format: "read %d elements in %.0f ms, picture %d KB", s.elements.count, Date().timeIntervalSince(t) * 1000, (s.pngBase64?.count ?? 0) / 1366))
                d.log("\n" + s.describe())
            }
            if !runs.isEmpty { d.brain.warm(.sonnet); try? await Task.sleep(for: .seconds(6)) }
            for r in runs {
                d.log("REQUEST \(r)")
                d.start(r)
                while d.control != nil { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(400))
            }
            d.log("END"); NSApp.terminate(nil)
        }
        return true
    }
}
#endif
