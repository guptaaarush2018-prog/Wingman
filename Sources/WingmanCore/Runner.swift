import Foundation

public enum HandsError: Error, LocalizedError, Equatable {
    case failed(String)
    /// The user stopped or paused halfway through.
    case interrupted
    public var errorDescription: String? { if case .failed(let s) = self { return s }; return "interrupted" }
}

/// Reads and acts on the Mac. The app has a real one and a dry-run one; tests use a fake.
public protocol Hands: AnyObject, Sendable {
    /// A new request starts with whatever app is in front now, not the one the last request ended in.
    func begin() async
    func snapshot(image: Bool) async -> Snapshot
    func context(for action: Action, typed: String) async -> GateContext
    func perform(_ action: Action, control: RunControl) async throws
}

public enum RunEvent: Sendable {
    case thinking(Model)
    case doing(String)
    case caption(String)
    case refused(String)
    /// Auto mode said yes to this.
    case accepted(String)
    /// A fresh Claude took over, with these notes.
    case handedOff(String)
    case paused, resumed
    case finished(String?)
    case stopped
    case failed(String)
    case timing(first: TimeInterval, total: TimeInterval, actions: Int)
}

public final class Runner: @unchecked Sendable {
    private let hands: Hands, brain: Brain
    private let apps: @Sendable () -> [String: String]
    private let confirm: @Sendable (String, Similar?) async -> Answer
    private let question: @Sendable (String) async -> String?
    private let emit: @Sendable (RunEvent) -> Void
    private var history: [String] = []
    private let lock = NSLock()
    private var allowed: Set<Similar> = []
    private var _auto = false
    /// Caps for a task that never ends. One that goes nowhere is caught much sooner by `maxIdle` and `maxRepeats`.
    public var maxTurns = 120, maxActions = 400
    /// Turns in a row without a step, and turns that did the same thing on the same screen.
    public var maxIdle = 14, maxRepeats = 6

    public init(hands: Hands, brain: Brain, apps: @escaping @Sendable () -> [String: String],
                confirm: @escaping @Sendable (String, Similar?) async -> Answer,
                question: @escaping @Sendable (String) async -> String?,
                emit: @escaping @Sendable (RunEvent) -> Void) {
        self.hands = hands; self.brain = brain; self.apps = apps
        self.confirm = confirm; self.question = question; self.emit = emit
    }

    /// Drops the earlier requests sent along with a new one, and every "always". Call between runs.
    public func forget() { history = []; askAgain() }
    /// Takes back every "always". Safe during a run.
    public func askAgain() { lock.withLock { allowed = [] } }
    public var allowsAny: Bool { lock.withLock { !allowed.isEmpty } }
    /// Says yes for the owner, except to what `Gate.autoAccepts` leaves out. Can change during a run.
    public var auto: Bool { get { lock.withLock { _auto } } set { lock.withLock { _auto = newValue } } }

    private struct Run { var typed = ""; var actions = 0; var start = Date(); var first: TimeInterval?; var log: [String] = []
        /// Every step so far, and what the owner said, for a Claude that takes over partway.
        var steps: [String] = [], kept: [String] = []
        /// Why a step was held back, so ending there isn't taken for giving up.
        var refusal: String? }
    private enum Step { case next, replan, stopped }
    private enum Opening { case first, next, resume }

    public func run(_ request: String, control: RunControl) async {
        var r = Run()
        var last: String?
        // Kept so "no, the other one" makes sense after cutting in.
        defer { if control.state == .stopped { history.append("\(request) (stopped partway)") } }
        defer { if r.actions > 0 { emit(.timing(first: r.first ?? 0, total: Date().timeIntervalSince(r.start), actions: r.actions)) } }

        await hands.begin()
        let front = await hands.context(for: .scroll(.down, pages: 0, id: nil), typed: "")
        if let quick = Instant.parse(request, apps: apps(), browserInFront: Gate.browser(front.bundleID.lowercased())) {
            for a in quick {
                switch await step(a, &r, control) {
                case .next: continue
                case .stopped: emit(.stopped); return
                case .replan:
                    if control.state == .paused { _ = await control.settled() }
                    if control.state == .stopped { emit(.stopped) } else { emit(.finished(r.log.last)) }
                    return
                }
            }
            history.append(request); emit(.finished(nil)); return
        }

        var (model, task) = Model.pick(request)
        var image = false, opening = Opening.first, nudges = 0, retries = 0, idle = 0
        var notes: String?, seen: [String: Int] = [:]
        func fail(_ why: String) { history.append("\(task) (didn't finish)"); emit(.failed(why)) }
        for _ in 0..<maxTurns {
            if await control.settled() == .stopped { emit(.stopped); return }
            let snap = await hands.snapshot(image: image), before = r.steps.count
            if opening == .next, !brain.remembers(model) { opening = .resume }
            let long = opening != .resume && brain.isLong(model)
            if long { brain.prepare(model) }
            emit(.thinking(model))
            if image, snap.pngBase64 == nil {
                r.log.append("No picture could be taken. Don't ask for one again; work from the SCREEN list, menus and keyboard.")
            }
            var text: String
            switch opening {
            case .first: text = Prompt.first(task, snap, history: history)
            case .next: text = Prompt.next(task, snap, log: r.log)
            case .resume: text = Prompt.resume(task, snap, log: r.log, history: history, steps: r.steps, kept: r.kept, notes: notes)
            }
            if auto { text += Prompt.auto }
            if long { text += Prompt.askForNote }
            let sent = r.log
            r.log = []; image = false; opening = .next
            var stream = ActionStream()
            var again = false, finished = false, produced = false, noted = false

            do {
                reply: for try await piece in brain.ask(text, model: model, pngBase64: snap.pngBase64) {
                    if control.state != .running { again = true; brain.interrupt(); break reply }
                    for json in stream.feed(piece) {
                        guard let actions = try? Action.parse(json) else {
                            r.log.append("not understood: \(json.prefix(120))"); again = true; continue
                        }
                        for a in actions {
                            produced = true
                            switch a {
                            case .done(let t): last = t; finished = true; break reply
                            case .look(let img): image = img; again = true; break reply
                            case .escalate:
                                if model == .opus {
                                    nudges += 1; again = true
                                    r.log.append("There is no stronger model to hand over to. Carry out the request yourself, or use done with text saying what stopped you.")
                                    break reply
                                }
                                model = .opus; opening = r.steps.isEmpty ? .first : .resume; again = true; break reply
                            case .note(let t): notes = String(t.prefix(3000)); noted = long
                            case .say(let t): emit(.caption(t))
                            case .ask(let q):
                                guard let answer = await question(q) else { control.stop(); emit(.stopped); return }
                                r.log.append("You asked: \(q)\nOWNER: \(answer)"); r.kept.append("You asked: \(q) OWNER: \(answer)")
                                again = true; break reply
                            default:
                                switch await step(a, &r, control) {
                                case .next: break
                                case .replan: again = true; brain.interrupt(); break reply
                                case .stopped: brain.interrupt(); emit(.stopped); return
                                }
                            }
                        }
                    }
                }
            } catch {
                if control.state == .stopped { emit(.stopped); return }
                retries += 1
                guard retries < 3, Self.worthRetrying(error) else { fail(error.localizedDescription); return }
                // One bad reply or a crashed process shouldn't cost the whole task.
                try? await Task.sleep(for: retryDelay * retries)
                brain.renew(model)
                r.log = sent + r.log; opening = r.steps.isEmpty && notes == nil ? .first : .resume
                continue
            }
            retries = 0

            if control.state == .stopped { emit(.stopped); return }
            if r.steps.count > before { nudges = 0; idle = 0 } else { idle += 1 }
            if nudges > 2 { fail(Self.nothingDone(r.actions)); return }
            // Without any step or answer, "Done." would be a lie.
            let empty = r.actions == 0 && (last ?? "").isEmpty
            if finished || (!again && produced && control.state == .running), r.log.isEmpty, empty {
                // A no is final: say so, and never push Claude to carry on.
                if let why = r.refusal { emit(.finished(why)); return }
                nudges += 1
                if nudges > 1 { fail(Self.nothingDone(0)); return }
                r.log.append("Nothing has been done yet. Carry out the request, or use done with text saying why there is nothing to do.")
                continue
            }
            if finished {
                // A step that failed in the same reply means "done" was written too early.
                if r.log.isEmpty { remember(task, r); emit(.finished(last)); return }
                last = nil
            }
            if noted, opening == .next {
                brain.renew(model); opening = .resume; emit(.handedOff(notes ?? ""))
            }
            if control.state == .paused {
                emit(.paused)
                if await control.settled() == .stopped { emit(.stopped); return }
                emit(.resumed)
                r.log.append("The owner took over for a moment, then let you go on. The screen may have changed.")
                continue
            }
            if !again, !finished, r.log.isEmpty {
                // Running out of steps to write isn't the same as being finished, so only "done" ends a task.
                if !produced, !noted { nudges += 1 }
                r.log.append("Your last reply had no done or look at the end. If every part of the request is finished, send done. If not, carry on.")
            }
            if r.actions >= maxActions { break }
            let turn = snap.describe() + r.steps[before...].joined(separator: "\n")
            seen[turn, default: 0] += 1
            if idle >= maxIdle || (r.steps.count > before && seen[turn]! >= maxRepeats) {
                fail("I stopped after \(r.actions) steps: Claude was going round in circles."); return
            }
        }
        fail("I stopped after \(r.actions) steps without finishing.")
    }

    /// Pause before trying again after an error; the second try waits twice as long.
    var retryDelay = Duration.seconds(1)

    /// Trying again won't help when the plan's limit is used up or nobody is logged in.
    static func worthRetrying(_ e: Error) -> Bool {
        if case BrainError.notFound = e { return false }
        let s = e.localizedDescription.lowercased()
        return !["limit", "log in", "login", "logged in", "credit", "authenticat", "api key"].contains(where: s.contains)
    }

    /// Asked again, Claude shouldn't take a request that led to nothing for one already carried out.
    private func remember(_ task: String, _ r: Run) { history.append(r.actions == 0 ? "\(task) (answered, no steps taken)" : task) }

    private static func nothingDone(_ steps: Int) -> String {
        steps == 0 ? "I didn't do anything: Claude couldn't work out the steps. Try saying it another way."
                   : "I stopped after \(steps) steps: Claude couldn't work out the rest."
    }

    private func step(_ action: Action, _ r: inout Run, _ control: RunControl) async -> Step {
        if case .wait(let ms) = action { try? await Task.sleep(for: .milliseconds(ms)); return after(control) }
        switch control.state { case .stopped: return .stopped; case .paused: return .replan; case .running: break }
        guard r.actions < maxActions else { r.log.append("Step limit reached."); return .replan }

        var context = await hands.context(for: action, typed: r.typed)
        var verdict = Gate.judge(action, context)
        let kind = Gate.similar(action, context)
        if case .confirm = verdict, let kind, lock.withLock({ allowed.contains(kind) }) { verdict = .allow }
        if case .confirm(let why) = verdict, auto, Gate.autoAccepts(action, context) { emit(.accepted(why)); verdict = .allow }
        if case .confirm(let why) = verdict {
            let answer = await confirm(why, kind)
            guard answer != .no else {
                if control.state == .stopped { return .stopped }
                emit(.refused("Skipped: \(why)"))
                r.refusal = "Nothing was done, since you said no."
                let no = "The owner said no to: \(why) Don't try it another way."
                r.log.append(no); r.kept.append(no)
                return .replan
            }
            if control.state == .stopped { return .stopped }
            // The screen may have moved on while the question was up, so the yes only covers the same thing.
            context = await hands.context(for: action, typed: r.typed)
            verdict = Gate.judge(action, context)
            if verdict == .confirm(why) {
                verdict = .allow
                if answer == .always, let kind, Gate.similar(action, context) == kind { _ = lock.withLock { allowed.insert(kind) } }
            }
            else if verdict != .allow { r.log.append("The screen changed while asking."); return .replan }
        }
        if case .deny(let why) = verdict {
            r.refusal = "Nothing was done. \(why)"
            emit(.refused(why)); r.log.append("Refused: \(why)"); return .replan
        }
        // Last look at the switch: a stop during the checks above must win.
        guard control.state == .running else { return after(control) }

        emit(.doing(Self.caption(action, context)))
        if r.first == nil { r.first = Date().timeIntervalSince(r.start) }
        r.actions += 1; r.steps.append(Self.caption(action, context))
        do { try await hands.perform(action, control: control) }
        catch HandsError.interrupted { return after(control) }
        catch { r.log.append("Failed: \(Self.caption(action, context)): \(error.localizedDescription)"); return .replan }

        switch action {
        case .type(let t, _, _): r.typed = t.contains(where: \.isNewline) ? "" : r.typed + t
        case .key(let k) where KeyCombo(k)?.key == "return": r.typed = ""
        case .open, .url: r.typed = ""
        default: break
        }
        return after(control)
    }

    private func after(_ c: RunControl) -> Step {
        switch c.state { case .running: return .next; case .paused: return .replan; case .stopped: return .stopped }
    }

    public static func caption(_ a: Action, _ c: GateContext) -> String {
        let n = c.target.map { $0.label.isEmpty ? $0.role : Snapshot.clean($0.label, 40) } ?? "item"
        switch a {
        case .click(_, .right), .clickAt(_, _, .right): return "Right-click \(n)"
        case .click, .clickAt: return "Click \(n)"
        case .type(let t, _, _): return "Type “\(Snapshot.clean(t, 40))”"
        case .key(let k): return "Press \(KeyCombo(k)?.pretty ?? k)"
        case .scroll(let d, _, _): return "Scroll \(d.rawValue)"
        case .open(let app): return "Open \(app)"
        case .url(let u): return "Open \(Snapshot.clean(u, 50))"
        case .menu(let p): return p.joined(separator: " > ")
        case .volume(let v): return "Volume \(v)"
        case .wait: return "Wait"
        default: return ""
        }
    }
}
