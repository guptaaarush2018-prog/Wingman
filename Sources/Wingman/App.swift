import AppKit
import ApplicationServices
import Carbon.HIToolbox
import WingmanCore

@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared, d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(d) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    let bar = Bar(), watch = InputWatch(), index = AppIndex(), listener = Listener()
    let brain = ClaudeBrain(workDir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Wingman/session"))
    private(set) var hands: MacHands!
    private(set) var runner: Runner!
    private(set) var control: RunControl?
    private var waitingYes: CheckedContinuation<Bool, Never>?
    private var waitingReply: CheckedContinuation<String?, Never>?
    private var hotKey: EventHotKeyRef?
    /// When the talk key went down, and what the bar showed before that.
    private var talkStart: Date?, beforeTalk = BarModel.Mode.hidden
    var log: (String) -> Void = { _ in }
    /// Dev runs answer every question with no.
    var unattended = false

    func applicationDidFinishLaunching(_ n: Notification) {
        var dry = false
        #if DEV
        dry = CommandLine.arguments.contains("--dry")
        #endif
        hands = MacHands(apps: index, dryRun: dry)
        hands.onDry = { s in Task { @MainActor in self.log(s) } }
        let index = index
        runner = Runner(hands: hands, brain: brain, apps: { index.names },
                        confirm: { q in await self.askYes(q) }, question: { q in await self.askText(q) },
                        emit: { e in Task { @MainActor in self.show(e) } })
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "Wingman")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        wire()
        registerHotKey()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                if self.control == nil { self.brain.tidy() }
                if AXIsProcessTrusted() { _ = self.watch.start() }
            }
        }
        #if DEV
        if DevDriver.start(self) { return }
        #endif
        if AXIsProcessTrusted() { _ = watch.start() } else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    func applicationWillTerminate(_ n: Notification) { control?.stop(); brain.closeAll() }

    private func wire() {
        bar.model.submit = { [weak self] in self?.start($0) }
        bar.model.stop = { [weak self] in self?.stop() }
        bar.model.resume = { [weak self] in self?.control?.resume() }
        bar.model.answer = { [weak self] in self?.settleYes($0) }
        bar.model.reply = { [weak self] in self?.settleReply($0) }
        bar.model.close = { [weak self] in
            guard let self else { return }
            if self.waitingReply != nil { self.settleReply(nil) } else { self.bar.show(.hidden) }
        }
        listener.hints = { [index] in Array(index.names.values) }
        listener.onWords = { [weak self] in self?.bar.model.heard = $0 }
        watch.onTalk = { [weak self] down in
            MainActor.assumeIsolated {
                switch down { case true?: self?.talkDown(); case false?: self?.talkUp(); case nil: self?.talkOff() }
            }
        }
        watch.isOurs = { [weak self] p in MainActor.assumeIsolated { self?.bar.contains(p) ?? false } }
        watch.onStop = { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        watch.onUserInput = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let c = self.control, self.waitingYes == nil, self.waitingReply == nil else { return }
                if c.pause() { self.log("paused by the user"); self.bar.show(.paused) }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let ask = menu.addItem(withTitle: "Ask Wingman (⌃⌥Space)", action: #selector(toggle), keyEquivalent: ""); ask.target = self
        if !AXIsProcessTrusted() {
            menu.addItem(withTitle: "Turn On Accessibility…", action: #selector(openAccessibility), keyEquivalent: "").target = self
        }
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(withTitle: "Allow Pictures of Windows…", action: #selector(askScreen), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Wingman", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func askScreen() { CGRequestScreenCaptureAccess() }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            let d = Unmanaged<AppDelegate>.fromOpaque(me!).takeUnretainedValue()
            MainActor.assumeIsolated { d.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x57494E47, id: 1),
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    @objc func toggle() {
        if let c = control {
            if c.state == .paused { c.resume() }
            return
        }
        if bar.model.mode == .input { bar.show(.hidden); return }
        // Starting Claude takes a few seconds, so do it while the user types.
        let brain = brain
        Task.detached { brain.tidy(); brain.warm(.sonnet) }
        index.refresh()
        bar.model.text = ""
        bar.show(.input)
    }

    func start(_ request: String) {
        guard control == nil else { return }
        guard AXIsProcessTrusted() else {
            bar.show(.message("Turn on Wingman in System Settings > Privacy & Security > Accessibility, then try again.")); log("no accessibility"); return
        }
        guard watch.start() else {
            bar.show(.message("I can't watch for Esc and your mouse, so I won't start. Quit and reopen Wingman.")); log("no input watch"); return
        }
        let c = RunControl(); control = c
        bar.model.status = "“\(request)”"; bar.model.model = ""
        bar.show(.working)
        Task {
            // Let the panel hand the keyboard back first.
            try? await Task.sleep(for: .milliseconds(60))
            await runner.run(request, control: c)
            self.control = nil
        }
    }

    // MARK: talking

    private func talkDown() {
        guard talkStart == nil else { return }
        talkStart = Date(); beforeTalk = bar.model.mode
        // Talking over a running task holds it still until we know what was said.
        if waitingYes == nil, waitingReply == nil { control?.pause() }
        bar.model.heard = ""; bar.show(.listening)
        let brain = brain
        Task.detached { brain.tidy(); brain.warm(.sonnet) }
        Task {
            do { try await listener.start() }
            catch { talkStart = nil; listener.cancel(); bar.show(.message(error.localizedDescription), hideAfter: 12) }
        }
    }

    /// Drops what was said and puts things back as they were.
    private func talkOff() {
        guard talkStart != nil else { return }
        talkStart = nil; listener.cancel(); backToTask()
    }

    private func backToTask() {
        guard let c = control else { bar.show(.hidden); return }
        if waitingYes != nil || waitingReply != nil || beforeTalk == .paused { bar.show(beforeTalk) }
        else { c.resume(); bar.show(.working) }
    }

    private func talkUp() {
        guard let t = talkStart else { return }
        if Date().timeIntervalSince(t) < 0.3 { talkOff(); return }
        talkStart = nil
        Task { await self.finishTalk() }
    }

    func finishTalk() async {
        let t = Date()
        async let early: Void = control == nil ? hands.prefetch() : ()
        do {
            let text = try await listener.finish()
            await early
            log(String(format: "heard in %.2f s: ", Date().timeIntervalSince(t)) + text)
            await said(text)
        } catch { log("speech: \(error)"); bar.show(.message("I couldn't hear that: \(error.localizedDescription)"), hideAfter: 8) }
    }

    private func said(_ text: String) async {
        let short = Spoken.parse(text)
        if waitingYes != nil {
            switch short { case .yes: settleYes(true); case .no: settleYes(false); case .stop: stop(); default: backToTask() }
        } else if waitingReply != nil {
            if short == .stop { stop() } else if text.isEmpty { backToTask() } else { settleReply(text) }
        } else if let c = control {
            if short == .stop { stop(); return }
            if short == .resume { c.resume(); bar.show(.working); return }
            if text.isEmpty { backToTask(); return }
            c.stop(); brain.interrupt()
            for _ in 0..<100 where control != nil { try? await Task.sleep(for: .milliseconds(20)) }
            start(text)
        } else if text.isEmpty { bar.show(.message("I didn't hear anything."), hideAfter: 2) }
        else if short == .stop || short == .no { bar.show(.hidden) }
        else { start(text) }
    }

    func stop() {
        if talkStart != nil { talkStart = nil; listener.cancel(); if control == nil { bar.show(.hidden) } }
        guard let c = control, c.stop() else { return }
        brain.interrupt()
        settleYes(false); settleReply(nil)
        bar.show(.message("Stopped."), hideAfter: 1.5)
        log("stopped by the user")
    }

    private func askYes(_ q: String) async -> Bool {
        log("CONFIRM \(q)")
        if unattended { return false }
        guard control?.state != .stopped else { return false }
        NSSound(named: "Tink")?.play()
        let yes = await withCheckedContinuation { c in waitingYes = c; bar.show(.confirm(q)) }
        if control?.state == .running { bar.show(.working) }
        return yes
    }
    private func settleYes(_ v: Bool) { let c = waitingYes; waitingYes = nil; c?.resume(returning: v) }

    private func askText(_ q: String) async -> String? {
        log("ASK \(q)")
        if unattended { return nil }
        guard control?.state != .stopped else { return nil }
        bar.model.text = ""
        let t = await withCheckedContinuation { c in waitingReply = c; bar.show(.question(q)) }
        if control?.state == .running { bar.show(.working) }
        return t
    }
    private func settleReply(_ t: String?) { let c = waitingReply; waitingReply = nil; c?.resume(returning: t) }

    private func show(_ e: RunEvent) {
        log("\(e)")
        // The bar shows what is being heard until the key is let go.
        if talkStart != nil { return }
        switch e {
        case .thinking(let m): bar.model.model = m.name
        case .doing(let s), .caption(let s), .refused(let s): bar.model.status = s
        case .paused: bar.show(.paused)
        case .resumed: bar.show(.working)
        case .finished(let t):
            if let t, !t.isEmpty { bar.show(.message(t), hideAfter: 20) } else { bar.show(.message("Done."), hideAfter: 1.2) }
        case .stopped: bar.show(.message("Stopped."), hideAfter: 1.5)
        case .failed(let t): bar.show(.message(t), hideAfter: 15)
        case .timing: break
        }
    }
}
