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
    let bar = Bar(), cursor = Cursor(), watch = InputWatch(), index = AppIndex(), listener = Listener()
    let brain = ClaudeBrain(workDir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Wingman/session"))
    private(set) var hands: MacHands!
    private(set) var runner: Runner!
    private(set) var control: RunControl?
    private var waitingYes: CheckedContinuation<Answer, Never>?
    private var waitingReply: CheckedContinuation<String?, Never>?
    private var hotKey: EventHotKeyRef?
    /// When the talk key went down, and what the bar showed before that.
    private var talkStart: Date?, beforeTalk = BarModel.Mode.hidden
    /// Goes up on every stop, so words still being worked out when Esc was pressed are thrown away.
    private var stops = 0
    /// The app opened while the user was still talking, one per key press.
    private var early: Task<Void, Never>?, earlyControl: RunControl?, earlyWait: Task<Void, Never>?
    var log: (String) -> Void = { _ in }
    /// Dev runs answer every question with no.
    var unattended = false

    func applicationDidFinishLaunching(_ n: Notification) {
        var dry = false
        #if DEV
        dry = CommandLine.arguments.contains("--dry")
        #endif
        hands = MacHands(apps: index, dryRun: dry)
        let cursor = cursor
        hands.onPoint = { p in Task { @MainActor in cursor.point(p) } }
        hands.onDry = { s in Task { @MainActor in self.log(s) } }
        let index = index
        runner = Runner(hands: hands, brain: brain, apps: { index.names },
                        confirm: { q, kind in await self.askYes(q, kind) }, question: { q in await self.askText(q) },
                        emit: { e in Task { @MainActor in self.show(e) } })
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setAuto(UserDefaults.standard.bool(forKey: "auto"))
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
        listener.onWords = { [weak self] in self?.bar.model.heard = $0; self?.startEarly($0) }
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
        let auto = menu.addItem(withTitle: "Auto Mode", action: #selector(flipAuto), keyEquivalent: ""); auto.target = self
        auto.state = runner.auto ? .on : .off
        auto.toolTip = "Says yes for you, except to money, permissions, accounts, permanent deletes, System Settings and terminals"
        // No action greys it out: a running task still needs its conversation.
        menu.addItem(withTitle: "Clear Context", action: control == nil ? #selector(clearContext) : nil, keyEquivalent: "").target = self
        if runner.allowsAny {
            menu.addItem(withTitle: "Take Back Every “Always”", action: #selector(askAgain), keyEquivalent: "").target = self
        }
        if !AXIsProcessTrusted() {
            menu.addItem(withTitle: "Turn On Accessibility…", action: #selector(openAccessibility), keyEquivalent: "").target = self
        }
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(withTitle: "Allow Pictures of Windows…", action: #selector(askScreen), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Wingman", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func flipAuto() { changeAuto(!runner.auto) }

    /// A question that is already up stays up; this counts from the next step.
    private func changeAuto(_ on: Bool) {
        setAuto(on)
        UserDefaults.standard.set(on, forKey: "auto")
        if control == nil { bar.show(.message(on ? "Auto mode is on. I'll still ask about money, permissions and permanent deletes." : "Auto mode is off."), hideAfter: 3) }
    }

    func setAuto(_ on: Bool) {
        runner.auto = on; bar.model.auto = on
        item.button?.image = NSImage(systemSymbolName: on ? "cursorarrow.motionlines" : "cursorarrow.rays",
                                     accessibilityDescription: on ? "Wingman, auto mode on" : "Wingman")
        log("auto \(on)")
    }

    @objc private func askAgain() { runner.askAgain(); log("asking again") }

    /// Forgets earlier requests, screens and every "always". The next request starts a fresh Claude.
    @objc func clearContext() {
        guard control == nil else { return }
        brain.closeAll(); runner.forget()
        bar.show(.message("Context cleared."), hideAfter: 1.5)
        log("context cleared")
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
        switch Spoken.parse(request) {
        case .autoOn: changeAuto(true); return
        case .autoOff: changeAuto(false); return
        default: break
        }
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
        beginTalk()
        Task {
            do { try await listener.start() }
            catch { talkStart = nil; listener.cancel(); bar.show(.message(error.localizedDescription), hideAfter: 12) }
        }
    }

    #if DEV
    /// A held talk key, with a sound file for the voice.
    func talk(playing f: URL) async throws {
        beginTalk()
        defer { talkStart = nil }
        try await listener.hear(f)
        talkStart = nil
        log("KEY UP")
        await finishTalk()
    }
    #endif

    private func beginTalk() {
        dropEarly()
        talkStart = Date(); beforeTalk = bar.model.mode
        // Talking over a running task holds it still until we know what was said.
        if waitingYes == nil, waitingReply == nil { control?.pause() }
        bar.model.heard = ""; bar.show(.listening)
        let brain = brain
        Task.detached { brain.tidy(); brain.warm(.sonnet) }
    }

    /// Opens the app as soon as its name is clear, before the rest of the sentence.
    private func startEarly(_ words: String) {
        earlyWait?.cancel()
        guard talkStart != nil, control == nil, early == nil, AXIsProcessTrusted(), watch.isWorking,
              let (app, sure) = Early.app(in: words, apps: index.names) else { return }
        earlyWait = Task {
            if !sure { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled, talkStart != nil, early == nil else { return }
            let c = RunControl(), action = Action.open(app: app); earlyControl = c
            early = Task {
                // Same rules as any other step; anything that would need a question waits for the whole sentence.
                guard Gate.judge(action, await hands.context(for: action, typed: "")) == .allow, c.state == .running else { return }
                log("EARLY open \(app)")
                try? await hands.perform(action, control: c)
            }
        }
    }

    private func dropEarly() { earlyWait?.cancel(); earlyControl?.stop(); early = nil; earlyControl = nil }

    /// Drops what was said and puts things back as they were.
    private func talkOff() {
        guard talkStart != nil else { return }
        talkStart = nil; listener.cancel(); dropEarly(); backToTask()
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
        earlyWait?.cancel()
        let opening = early, idle = control == nil, before = stops
        async let ready: Void = { await opening?.value; if idle { await hands.prefetch() } }()
        do {
            let text = try await listener.finish()
            await ready
            log(String(format: "heard in %.2f s: ", Date().timeIntervalSince(t)) + text)
            guard before == stops else { bar.show(.message("Stopped."), hideAfter: 1.5); return }
            await said(text)
        } catch { log("speech: \(error)"); bar.show(.message("I couldn't hear that: \(error.localizedDescription)"), hideAfter: 8) }
    }

    private func said(_ text: String) async {
        let short = Spoken.parse(text)
        if short == .autoOn || short == .autoOff {
            changeAuto(short == .autoOn)
            if control != nil { backToTask() }
        } else if waitingYes != nil {
            switch short {
            case .yes: settleYes(.yes)
            case .always: settleYes(.always)   // counts as a plain yes when Always isn't on offer
            case .no: settleYes(.no)
            case .stop: stop()
            default: backToTask()
            }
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
        stops += 1; dropEarly()
        if talkStart != nil { talkStart = nil; listener.cancel(); if control == nil { bar.show(.hidden) } }
        guard let c = control, c.stop() else { return }
        brain.interrupt()
        settleYes(.no); settleReply(nil)
        bar.show(.message("Stopped."), hideAfter: 1.5)
        log("stopped by the user")
    }

    private func askYes(_ q: String, _ kind: Similar?) async -> Answer {
        log("CONFIRM \(q)")
        if unattended { return .no }
        guard control?.state != .stopped else { return .no }
        NSSound(named: "Tink")?.play()
        let answer = await withCheckedContinuation { c in waitingYes = c; bar.show(.confirm(q, always: kind?.title)) }
        if control?.state == .running { bar.show(.working) }
        return answer
    }
    private func settleYes(_ v: Answer) { let c = waitingYes; waitingYes = nil; c?.resume(returning: v) }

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
        switch e {
        case .finished, .stopped, .failed: cursor.hide(after: 0.8)
        case .paused: cursor.hide(after: 0)
        default: break
        }
        // The bar shows what is being heard until the key is let go.
        if talkStart != nil { return }
        switch e {
        case .thinking(let m): bar.model.model = m.name
        case .doing(let s), .caption(let s), .refused(let s): bar.model.status = s
        case .accepted, .handedOff: break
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
