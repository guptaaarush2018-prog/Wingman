import Testing
import Foundation
@testable import WingmanCore

@Suite struct ParseTests {
    @Test func streamsObjectsAsTheyClose() {
        var s = ActionStream()
        do { let v = s.feed("```json\n[{\"a\":\"click\","); #expect(v == []) }
        do { let v = s.feed("\"id\":4},{\"a\":\"type\",\"text\":\"a } \\\" {\""); #expect(v == ["{\"a\":\"click\",\"id\":4}"]) }
        do { let v = s.feed("}]"); #expect(v == ["{\"a\":\"type\",\"text\":\"a } \\\" {\"}"]) }
    }
    @Test func parses() throws {
        #expect(try Action.parse(#"{"a":"type","text":"hi","id":7,"enter":true}"#) == [.type(text: "hi", id: 7, clear: false), .key("return")])
        #expect(try Action.parse(#"{"a":"menu","path":"File > New Folder"}"#) == [.menu(["File", "New Folder"])])
        #expect(try Action.parse(#"{"a":"click","x":3,"y":4}"#) == [.clickAt(x: 3, y: 4, kind: .left)])
        #expect(throws: ActionError.self) { try Action.parse(#"{"a":"rm"}"#) }
        #expect(throws: ActionError.self) { try Action.parse(#"{"a":"click"}"#) }
    }
    @Test func keys() {
        #expect(KeyCombo("Cmd+Shift+T")?.pretty == "Shift-Cmd-T")
        #expect(KeyCombo("cmd++")?.key == "+")
        #expect(KeyCombo("hyper+x") == nil)
        #expect(KeyCombo("nope") == nil)
    }
    @Test func instant() {
        let apps = ["safari": "Safari", "system settings": "System Settings", "notes": "Notes"]
        func p(_ s: String, _ b: Bool = false) -> [Action]? { Instant.parse(s, apps: apps, browserInFront: b) }
        #expect(p("Scroll down.") == [.scroll(.down, pages: 0.8, id: nil)])
        #expect(p("please open Safari") == [.open(app: "Safari")])
        #expect(p("open my settings") == [.open(app: "System Settings")])
        #expect(p("go to example.com") == [.url("https://example.com")])
        #expect(p("volume 40%") == [.volume("40")])
        #expect(p("new tab", true) == [.key("cmd+t")])
        #expect(p("new tab") == nil)
        #expect(p("open notes and write a poem") == nil)
        #expect(p("open the third email") == nil)
    }
    @Test func models() {
        #expect(Model.pick("make a new note").0 == .sonnet)
        #expect(Model.pick("compare these two laptops").0 == .opus)
        #expect(Model.pick("opus: rename this").1 == "rename this")
    }
}

@Suite struct WatchTests {
    @Test func escTwice() {
        var d = EscDetector()
        do { let v = d.press(at: 1); #expect(!v) }; do { let v = d.press(at: 1.4); #expect(v) }
        do { let v = d.press(at: 1.6); #expect(!v) }; do { let v = d.press(at: 3); #expect(!v) }; do { let v = d.press(at: 4); #expect(!v) }
    }
    @Test func bumpIsNotAHand() {
        var m = MotionDetector()
        do { let v = m.move(dx: 3, dy: 0, at: 1); #expect(!v) }; do { let v = m.move(dx: 3, dy: 0, at: 2); #expect(!v) }; do { let v = m.move(dx: 9, dy: 0, at: 3); #expect(!v) }
        do { let v = m.move(dx: 8, dy: 0, at: 3.1); #expect(v) }
    }
}

final class FakeHands: Hands, @unchecked Sendable {
    var done: [Action] = []
    var contexts: (Action) -> GateContext = { _ in GateContext(app: "TextEdit", bundleID: "com.apple.TextEdit", target: Element(id: 1, role: "button", label: "Bold")) }
    var onPerform: (Action, RunControl) throws -> Void = { _, _ in }
    var began = 0
    func begin() async { began += 1 }
    func snapshot(image: Bool) async -> Snapshot { Snapshot(app: "TextEdit", bundleID: "com.apple.TextEdit", window: "Untitled", elements: []) }
    func context(for action: Action, typed: String) async -> GateContext { var c = contexts(action); c.typed = typed; return c }
    func perform(_ action: Action, control: RunControl) async throws { try onPerform(action, control); done.append(action) }
}
final class FakeBrain: Brain, @unchecked Sendable {
    var replies: [String]; var asked: [String] = []; var models: [Model] = []; var interrupts = 0
    var long: (Int) -> Bool = { _ in false }, renewed = 0, prepared = 0, errors: [Error] = []
    var gone = false
    func remembers(_ model: Model) -> Bool { !gone }
    func isLong(_ model: Model) -> Bool { long(asked.count) }
    func prepare(_ model: Model) { prepared += 1 }
    func renew(_ model: Model) { renewed += 1 }
    init(_ r: [String]) { replies = r }
    func ask(_ text: String, model: Model, pngBase64: String?) -> AsyncThrowingStream<String, Error> {
        asked.append(text); models.append(model)
        if !errors.isEmpty { let e = errors.removeFirst(); return AsyncThrowingStream { $0.finish(throwing: e) } }
        let r = replies.isEmpty ? #"{"a":"done","text":"ok"}"# : replies.removeFirst()
        return AsyncThrowingStream { c in r.forEach { c.yield(String($0)) }; c.finish() }
    }
    func interrupt() { interrupts += 1 }
}
final class Log: @unchecked Sendable { var asks: [String] = []; var ended: [String] = []; var answer = Answer.yes }

private func go(_ request: String, _ hands: FakeHands, _ brain: FakeBrain, control: RunControl = RunControl(),
                yes: Bool = true, onAsk: @escaping () -> Void = {}) async -> Log {
    let log = Log()
    let r = Runner(hands: hands, brain: brain, apps: { ["notes": "Notes"] },
                   confirm: { q, _ in log.asks.append(q); onAsk(); return yes ? .yes : .no }, question: { _ in "blue" },
                   emit: { e in
                       switch e { case .stopped: log.ended.append("stopped"); case .finished(let t): log.ended.append("finished \(t ?? "")")
                       case .failed(let t): log.ended.append("failed \(t)"); default: break } })
    await r.run(request, control: control)
    return log
}
private let send: (Action) -> GateContext = { _ in GateContext(app: "Mail", bundleID: "com.apple.mail", target: Element(id: 1, role: "button", label: "Send")) }

@Suite struct RunnerTests {
    @Test func instantSkipsClaude() async {
        let h = FakeHands(), b = FakeBrain([])
        _ = await go("open notes", h, b)
        #expect(h.done == [.open(app: "Notes")]); #expect(b.asked.isEmpty)
    }
    @Test func runsBatchThenFinishes() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"type","text":"hi"}{"a":"done","text":"ok"}"#])
        let l = await go("do the thing", h, b)
        #expect(h.done.count == 2); #expect(l.ended == ["finished ok"])
    }
    @Test func sendingWaitsForYes() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"done"}"#]); h.contexts = send
        let l = await go("mail it off", h, b)
        #expect(l.asks.count == 1); #expect(h.done.count == 1)
    }
    @Test func noMeansNo() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"type","text":"x"}{"a":"done"}"#]); h.contexts = send
        _ = await go("mail it off", h, b, yes: false)
        #expect(h.done.isEmpty); #expect(b.asked.last!.contains("The owner said no"))
    }
    @Test func stopWhileAskingWinsOverYes() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"done"}"#]), c = RunControl(); h.contexts = send
        let l = await go("mail it off", h, b, control: c, yes: true, onAsk: { c.stop() })
        #expect(h.done.isEmpty); #expect(l.ended == ["stopped"])
    }
    @Test func yesOnlyCoversWhatWasShown() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"done"}"#]); var asked = false
        h.contexts = { _ in GateContext(app: "Mail", bundleID: "com.apple.mail", target: Element(id: 1, role: "button", label: asked ? "Delete" : "Send")) }
        _ = await go("mail it off", h, b, onAsk: { asked = true })
        #expect(h.done.isEmpty)
    }
    @Test func stopEndsTheRunMidBatch() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"click","id":1}{"a":"done"}"#])
        h.onPerform = { _, c in c.stop() }
        let l = await go("do the thing", h, b)
        #expect(h.done.count == 1); #expect(l.ended == ["stopped"])
    }
    @Test func pauseHoldsThenLooksAgain() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"click","id":1}{"a":"done"}"#, #"{"a":"done"}"#]), c = RunControl()
        h.onPerform = { _, c in if h.done.isEmpty { c.pause() } }
        async let l = go("do the thing", h, b, control: c)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(h.done.count == 1); #expect(b.asked.count == 1)
        c.resume()
        #expect(await l.ended == ["finished "]); #expect(h.done.count == 1); #expect(b.asked.last!.contains("took over"))
    }
    @Test func stopWhilePausedEnds() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"click","id":1}"#]), c = RunControl()
        h.onPerform = { _, c in c.pause() }
        async let l = go("do the thing", h, b, control: c)
        try? await Task.sleep(for: .milliseconds(100)); c.stop()
        #expect(await l.ended == ["stopped"])
    }
    @Test func hardTaskMovesToOpus() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"escalate"}"#])
        _ = await go("do the thing", h, b)
        #expect(b.models == [.sonnet, .opus])
    }
    @Test func opusCannotHandOverIntoDone() async {
        let up = #"{"a":"escalate"}"#
        let h = FakeHands(), b = FakeBrain([up, up, #"{"a":"click","id":1}{"a":"done"}"#])
        let l = await go("do the thing", h, b)
        #expect(b.models == [.sonnet, .opus, .opus]); #expect(b.asked[2].contains("no stronger model"))
        #expect(h.done.count == 1); #expect(l.ended == ["finished "])
        let l2 = await go("do the thing", FakeHands(), FakeBrain(Array(repeating: up, count: 20)))
        #expect(l2.ended.count == 1); #expect(l2.ended.first?.hasPrefix("failed I didn't do anything") == true)
        #expect(Prompt.system.contains("escalate")); #expect(!Prompt.system(for: .opus).contains("escalate"))
        #expect(Prompt.system(for: .opus).contains(#"{"a":"done""#))
    }
    @Test func doneWithNothingDoneIsNotDone() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"done"}"#, #"{"a":"click","id":1}{"a":"done"}"#])
        let l = await go("do the thing", h, b)
        #expect(b.asked[1].contains("Nothing has been done yet")); #expect(h.done.count == 1); #expect(l.ended == ["finished "])
        let l2 = await go("do the thing", FakeHands(), FakeBrain(Array(repeating: #"{"a":"done"}"#, count: 5)))
        #expect(l2.ended.first?.hasPrefix("failed") == true)
        let l3 = await go("what is this", FakeHands(), FakeBrain([#"{"a":"done","text":"A note"}"#]))
        #expect(l3.ended == ["finished A note"])
    }
    @Test func noIsNeverPushedPast() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}"#, #"{"a":"done"}"#]); h.contexts = send
        let l = await go("do the thing", h, b, yes: false)
        #expect(h.done.isEmpty); #expect(b.asked.count == 2); #expect(l.ended == ["finished Nothing was done, since you said no."])
    }
    @Test func missingPictureIsMentioned() async {
        let b = FakeBrain([#"{"a":"look","image":true}"#, #"{"a":"click","id":1}{"a":"done"}"#])
        _ = await go("do the thing", FakeHands(), b)
        #expect(b.asked[1].contains("No picture could be taken"))
    }
    @Test func failureIsReportedEvenAfterDone() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"done"}"#])
        h.onPerform = { _, _ in throw HandsError.failed("gone") }
        _ = await go("do the thing", h, b)
        #expect(b.asked.count == 2); #expect(b.asked[1].contains("gone"))
    }
    @Test func endlessLoopStops() async {
        let h = FakeHands(), b = FakeBrain(Array(repeating: #"{"a":"look"}"#, count: 50))
        let l = await go("do the thing", h, b)
        #expect(b.asked.count == 14); #expect(l.ended.first?.hasPrefix("failed") == true)
    }
    @Test func questionGoesBackWithAnswer() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"ask","text":"Which?"}"#])
        _ = await go("do the thing", h, b)
        #expect(b.asked.last!.contains("OWNER: blue"))
    }
}

@Suite struct LongTaskTests {
    private func pages(_ h: FakeHands) { h.contexts = { _ in GateContext(app: "Shop", bundleID: "com.shop", target: Element(id: 1, role: "button", label: "Page \(h.done.count)")) } }

    @Test func longTasksRunToTheEnd() async {
        let h = FakeHands(); pages(h)
        let b = FakeBrain(Array(repeating: #"{"a":"click","id":1}{"a":"look"}"#, count: 40) + [#"{"a":"done","text":"all"}"#])
        let l = await go("do the thing", h, b)
        #expect(h.done.count == 40); #expect(l.ended == ["finished all"])
    }
    @Test func goingInCirclesStops() async {
        let h = FakeHands(), b = FakeBrain(Array(repeating: #"{"a":"click","id":1}{"a":"look"}"#, count: 50))
        let l = await go("do the thing", h, b)
        #expect(h.done.count == 6); #expect(l.ended.first?.contains("circles") == true)
    }
    @Test func onlyDoneEndsATask() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}"#, #"{"a":"click","id":1}{"a":"done"}"#])
        let l = await go("do the thing", h, b)
        #expect(h.done.count == 2); #expect(b.asked[1].contains("no done or look")); #expect(l.ended == ["finished "])
    }
    @Test func handsOffWithTheNote() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"ask","text":"Which?"}"#, #"{"a":"click","id":1}{"a":"look"}"#,
                                            #"{"a":"note","text":"total 42"}{"a":"click","id":1}{"a":"look"}"#, #"{"a":"done","text":"42"}"#])
        b.long = { $0 == 2 }
        let l = await go("do the thing", h, b)
        #expect(b.prepared == 1); #expect(b.renewed == 1); #expect(l.ended == ["finished 42"])
        #expect(b.asked[2].contains("fresh one")); #expect(!b.asked[1].contains("fresh one"))
        #expect(b.asked[3].contains("total 42")); #expect(b.asked[3].contains("STEPS DONE SO FAR (2)")); #expect(b.asked[3].contains("OWNER: blue"))
    }
    @Test func aLostConversationIsExplainedAgain() async {
        let b = FakeBrain([#"{"a":"click","id":1}{"a":"look"}"#]); b.gone = true
        _ = await go("do the thing", FakeHands(), b)
        #expect(!b.asked[0].contains("partway")); #expect(b.asked[1].contains("You are partway"))
    }
    @Test func noNoteNoHandoff() async {
        let b = FakeBrain([#"{"a":"click","id":1}{"a":"look"}"#]); b.long = { _ in true }
        _ = await go("do the thing", FakeHands(), b)
        #expect(b.renewed == 0)
    }
    @Test func aNoSurvivesTheHandoff() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}"#, #"{"a":"note","text":"n"}{"a":"look"}"#]); h.contexts = send
        b.long = { $0 == 1 }
        _ = await go("do the thing", h, b, yes: false)
        #expect(b.asked[2].contains("The owner said no to"))
    }
    @Test func aCrashIsPickedUpFromTheSameSpot() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"click","id":1}{"a":"done"}"#]); b.errors = [BrainError.exited("boom")]
        let l = await go("do the thing", h, b)
        #expect(b.renewed == 1); #expect(h.done.count == 1); #expect(l.ended == ["finished "])
        let b2 = FakeBrain([]); b2.errors = [BrainError.failed("You've hit your limit · resets 3pm")]
        #expect(await go("do the thing", FakeHands(), b2).ended == ["failed You've hit your limit · resets 3pm"]); #expect(b2.asked.count == 1)
        let b3 = FakeBrain([]); b3.errors = Array(repeating: BrainError.failed("overloaded"), count: 5)
        #expect(await go("do the thing", FakeHands(), b3).ended == ["failed overloaded"]); #expect(b3.asked.count == 3)
    }
    @Test func autoSaysYesButNotToEverything() async {
        let h = FakeHands(), b = FakeBrain([]), log = Log(); var label = "Send"
        h.contexts = { _ in GateContext(app: "Mail", bundleID: "com.apple.mail", target: Element(id: 1, role: "button", label: label)) }
        let r = Runner(hands: h, brain: b, apps: { [:] }, confirm: { q, _ in log.asks.append(q); return .no }, question: { _ in nil }, emit: { _ in })
        func press() async { b.replies = [#"{"a":"click","id":1}{"a":"done"}"#]; await r.run("mail it off", control: RunControl()) }
        await press(); #expect(log.asks.count == 1); #expect(h.done.isEmpty); #expect(!b.asked[0].contains("AUTO MODE is on"))
        r.auto = true
        await press(); #expect(log.asks.count == 1); #expect(h.done.count == 1); #expect(b.asked.last!.contains("AUTO MODE is on"))
        label = "Buy Now"; await press(); #expect(log.asks.count == 2); #expect(h.done.count == 1)
        r.auto = false; label = "Send"
        await press(); #expect(log.asks.count == 3); #expect(h.done.count == 1)
    }
}

@Suite struct SpokenTests {
    @Test func onlyWholePhrasesCount() {
        #expect(Spoken.parse("Yes.") == .yes)
        #expect(Spoken.parse("No, don’t!") == .no)
        #expect(Spoken.parse("Yes, always.") == .always)
        #expect(Spoken.parse("Always send it to Sam") == nil)
        #expect(Spoken.parse("Never mind.") == .stop)
        #expect(Spoken.parse("Keep going") == .resume)
        #expect(Spoken.parse("Yes, but change the title first") == nil)
        #expect(Spoken.parse("Stop the music") == nil)
        #expect(Spoken.parse("") == nil)
    }
}

@Suite struct CalculatorTests {
    @Test func clearingASumNeedsNoYes() {
        let b = Element(id: 1, role: "button", label: "All Clear")
        #expect(Gate.judge(.click(id: 1, kind: .left), GateContext(app: "Calculator", bundleID: "com.apple.calculator", target: b)) == .allow)
        #expect(Gate.judge(.click(id: 1, kind: .left), GateContext(app: "Notes", bundleID: "com.apple.Notes", target: b)) != .allow)
    }
}

@Suite struct EarlyTests {
    let apps = ["notes": "Notes", "mail": "Mail", "google chrome": "Google Chrome", "system settings": "System Settings", "calculator": "Calculator"]
    func name(_ s: String) -> String? { Early.app(in: s, apps: apps).map { $0.name + ($0.sure ? "!" : "?") } }

    @Test func opensOnceTheNameIsClear() {
        #expect(name("Open notes") == "Notes?")
        #expect(name("Open Notes and") == "Notes!")
        #expect(name("Open Notes, write") == "Notes!")
        #expect(name("Hey Claude, open the calculator and add") == "Calculator!")
        #expect(name("Launch Google Chrome then") == "Google Chrome!")
        #expect(name("Open settings and") == "System Settings!")
    }
    @Test func waitsOrStaysOut() {
        #expect(name("Open") == nil)
        #expect(name("Open mail settings") == nil)
        #expect(name("Open notes folder") == nil)
        #expect(name("Don't open notes") == nil)
        #expect(name("Delete the notes") == nil)
        #expect(name("Write open notes") == nil)
    }
    @Test func spokenCommasStillCountAsInstant() {
        #expect(Instant.parse("Hey Claude, open Notes, please.", apps: apps, browserInFront: false) == [.open(app: "Notes")])
        #expect(Instant.parse("Please scroll down.", apps: apps, browserInFront: false) == [.scroll(.down, pages: 0.8, id: nil)])
    }
    @Test func forgettingDropsEarlierRequests() async {
        let h = FakeHands(), b = FakeBrain([])
        let r = Runner(hands: h, brain: b, apps: { [:] }, confirm: { _, _ in .yes }, question: { _ in nil }, emit: { _ in })
        await r.run("do the thing", control: RunControl())
        await r.run("do another", control: RunControl())
        #expect(b.asked.last!.contains("EARLIER REQUESTS: do the thing"))
        r.forget()
        await r.run("do a third", control: RunControl())
        #expect(!b.asked.last!.contains("EARLIER REQUESTS"))
    }
    @Test func alwaysCoversTheSameButtonUntilForgotten() async {
        let h = FakeHands(), b = FakeBrain([]), log = Log(); var label = "Send"
        h.contexts = { _ in GateContext(app: "Mail", bundleID: "com.apple.mail", target: Element(id: 1, role: "button", label: label)) }
        let r = Runner(hands: h, brain: b, apps: { [:] }, confirm: { q, _ in log.asks.append(q); return log.answer },
                       question: { _ in nil }, emit: { _ in })
        func press() async { b.replies = [#"{"a":"click","id":1}{"a":"done"}"#]; await r.run("mail it off", control: RunControl()) }
        await press(); #expect(log.asks.count == 1); #expect(!r.allowsAny)      // a plain yes is for one step
        log.answer = .always; await press(); #expect(log.asks.count == 2)
        log.answer = .no
        await press(); #expect(log.asks.count == 2); #expect(h.done.count == 3)  // covered now
        label = "Delete"; await press(); #expect(log.asks.count == 3); #expect(h.done.count == 3)
        label = "Send"; r.forget()
        await press(); #expect(log.asks.count == 4); #expect(h.done.count == 3)
    }
    @Test func alwaysNeverBeatsARefusal() async {
        let h = FakeHands(), b = FakeBrain([]); var guarded = Protected()
        h.contexts = { _ in GateContext(app: "Mail", bundleID: "com.apple.mail", target: Element(id: 1, role: "button", label: "Send"), guarded: guarded) }
        let r = Runner(hands: h, brain: b, apps: { [:] }, confirm: { _, _ in .always }, question: { _ in nil }, emit: { _ in })
        b.replies = [#"{"a":"click","id":1}{"a":"done"}"#]; await r.run("mail it off", control: RunControl())
        guarded = Protected(name: "Mail", bundles: ["com.apple.mail"])
        b.replies = [#"{"a":"click","id":1}{"a":"done"}"#]; await r.run("mail it off", control: RunControl())
        #expect(h.done.count == 1)
    }
    @Test func everyRequestStartsFromTheFrontApp() async {
        let h = FakeHands(), b = FakeBrain([#"{"a":"done"}"#])
        _ = await go("scroll down", h, b); _ = await go("do the thing", h, b)
        #expect(h.began == 2)
    }
}
