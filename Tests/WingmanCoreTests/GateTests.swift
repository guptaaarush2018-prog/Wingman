import Foundation
import Testing
@testable import WingmanCore

private func el(_ role: String, _ label: String, value: String? = nil, secure: Bool = false) -> Element {
    Element(id: 1, role: role, label: label, value: value, secure: secure)
}
private func ctx(_ bundle: String = "com.apple.TextEdit", target: Element? = nil, focused: Element? = nil,
                 button: Element? = nil, window: String = "Untitled", path: String? = nil, openID: String? = nil,
                 typed: String = "", guarded: Protected = Protected(), blocking: Bool = false) -> GateContext {
    GateContext(app: "App", bundleID: bundle, window: window, target: target, focused: focused, defaultButton: button,
                openPath: path, openBundleID: openID, typed: typed, guarded: guarded, blocking: blocking)
}
private let click = Action.click(id: 1, kind: .left)
private extension Verdict {
    var asks: Bool { if case .confirm = self { return true }; return false }
    var refuses: Bool { if case .deny = self { return true }; return false }
}

@Suite struct GateTests {
    @Test(arguments: ["Send", "Send Message", "Delete", "Move to Trash", "Buy Now", "Place order", "Don't Save", "Don’t Save",
                      "Post", "Submit", "Turn in", "Pay $4.99", "Empty Bin", "Check out", "Log Out", "Allow", "Force Quit"])
    func riskyButtonsAsk(_ label: String) { #expect(Gate.judge(click, ctx(target: el("button", label))).asks) }

    @Test(arguments: ["New Note", "Reply", "Compose", "Cancel", "Save", "Next", "Sender details", "Postcards", "Search"])
    func plainButtonsRun(_ label: String) { #expect(Gate.judge(click, ctx(target: el("button", label))) == .allow) }

    @Test func unnamedButtonAsks() { #expect(Gate.judge(click, ctx(target: el("button", ""))).asks) }
    @Test func missingTargetRefused() { #expect(Gate.judge(click, ctx()).refuses) }
    @Test func messageRowThatMentionsDeleteOpens() {
        #expect(Gate.judge(click, ctx("com.apple.mail", target: el("row", "Sam: please delete the old files when you can"))) == .allow)
    }
    @Test func unreadablePointAsks() { #expect(Gate.judge(.clickAt(x: 1, y: 1, kind: .left), ctx()).asks) }
    @Test func namedPointIsJudgedByName() {
        #expect(Gate.judge(.clickAt(x: 1, y: 1, kind: .left), ctx(target: el("button", "Send"))).asks)
        #expect(Gate.judge(.clickAt(x: 1, y: 1, kind: .left), ctx(target: el("button", "Bold"))) == .allow)
    }

    @Test func returnInMessagesAsksAndShowsText() {
        let v = Gate.judge(.key("return"), ctx("com.apple.MobileSMS", focused: el("textarea", "Message"), typed: "see you at 5"))
        guard case .confirm(let s) = v else { Issue.record("should ask"); return }
        #expect(s.contains("see you at 5"))
    }
    @Test func returnInUnknownAppAsks() { #expect(Gate.judge(.key("enter"), ctx("com.new.chat", focused: el("textarea", ""))).asks) }
    @Test func returnInSearchRuns() {
        #expect(Gate.judge(.key("return"), ctx("com.nimbus.browser", focused: el("field", "Address and search"))) == .allow)
        #expect(Gate.judge(.key("return"), ctx("com.new.chat", focused: el("search", ""))) == .allow)
    }
    @Test func returnInTextEditRuns() { #expect(Gate.judge(.key("return"), ctx(focused: el("textarea", ""))) == .allow) }
    @Test func returnOnDeleteDialogAsksEvenInSafeApp() {
        #expect(Gate.judge(.key("return"), ctx("com.apple.finder", button: el("button", "Delete"))).asks)
    }
    @Test func newlineInsideTextCountsAsReturn() {
        #expect(Gate.judge(.type(text: "hi\n", id: nil, clear: false), ctx("com.apple.MobileSMS", focused: el("textarea", "Message"))).asks)
        #expect(Gate.judge(.type(text: "a\nb", id: nil, clear: false), ctx(focused: el("textarea", ""))) == .allow)
    }
    @Test func commandReturnAsks() { #expect(Gate.judge(.key("cmd+return"), ctx()).asks) }
    @Test func terminalReturnAsks() { #expect(Gate.judge(.key("return"), ctx("com.apple.Terminal", typed: "ls")).asks) }

    @Test func deletingFilesAsksButEditingTextDoesNot() {
        #expect(Gate.judge(.key("cmd+delete"), ctx("com.apple.finder", focused: el("row", "a.txt"))).asks)
        #expect(Gate.judge(.key("delete"), ctx("com.apple.mail")).asks)
        #expect(Gate.judge(.key("delete"), ctx(focused: el("textarea", ""))) == .allow)
    }
    @Test func singleLetterShortcutsAskOutsideText() {
        #expect(Gate.judge(.key("e"), ctx("com.nimbus.browser")).asks)
        #expect(Gate.judge(.key("e"), ctx("com.nimbus.browser", focused: el("textarea", ""))) == .allow)
    }
    @Test func riskyMenusAsk() {
        #expect(Gate.judge(.menu(["File", "Move to Trash"]), ctx()).asks)
        #expect(Gate.judge(.menu(["File", "New"]), ctx()) == .allow)
    }
    @Test func passwordsRefused() {
        let f = el("field", "Password", secure: true)
        #expect(Gate.judge(.type(text: "x", id: 1, clear: false), ctx(target: f)).refuses)
        #expect(Gate.judge(.type(text: "x", id: nil, clear: false), ctx(focused: f)).refuses)
        #expect(Gate.judge(.key("x"), ctx(focused: f)).refuses)
    }
    @Test func linksOnlyWeb() {
        #expect(Gate.judge(.url("https://example.com"), ctx()) == .allow)
        #expect(Gate.judge(.url("example.com/a"), ctx()) == .allow)
        for u in ["file:///etc/passwd", "shortcuts://run?name=x", "javascript:alert(1)", "x-apple.systempreferences:a"] {
            #expect(Gate.judge(.url(u), ctx()).refuses, "\(u)")
        }
        #expect(Gate.judge(.url("http://localhost:8080"), ctx()).asks)
        #expect(Gate.judge(.url("https://a.com/?q=" + String(repeating: "x", count: 400)), ctx()).asks)
    }
    @Test func systemSettingsSwitchesAsk() {
        #expect(Gate.judge(click, ctx("com.apple.systempreferences", target: el("switch", "Wi-Fi"), window: "Wi-Fi")).asks)
    }
    @Test func harmlessStepsNeverAsk() {
        for a in [Action.look(image: true), .done(nil), .say("hi"), .wait(ms: 5)] { #expect(Gate.judge(a, ctx("com.apple.Terminal")) == .allow) }
    }
}

@Suite struct SimilarTests {
    private func press(_ label: String, _ bundle: String = "com.apple.mail", window: String = "Inbox") -> Similar? {
        Gate.similar(click, ctx(bundle, target: el("button", label), window: window))
    }
    @Test func sameButtonSameApp() {
        #expect(press("Send") != nil); #expect(press("Send") == press("send", window: "Another email"))
        #expect(press("Send") != press("Delete")); #expect(press("Send") != press("Send", "com.new.chat"))
    }
    @Test func browsersGoByPage() {
        let b = "com.nimbus.browser"
        #expect(press("Send", b, window: "Inbox (3) - Mail") == press("Send", b, window: "Inbox (4) - Mail"))
        #expect(press("Send", b, window: "Inbox - Mail") != press("Send", b, window: "Bank"))
        #expect(press("Send", b, window: "") == nil)
    }
    @Test(arguments: ["", "Buy Now", "Pay $4.99", "Allow", "Install", "Log Out", "Empty Trash", "Delete Immediately", "Confirm"])
    func someAlwaysAsk(_ label: String) { #expect(press(label) == nil) }
    @Test func someAppsAlwaysAsk() {
        for b in ["com.apple.Terminal", "com.microsoft.VSCode", "com.apple.systempreferences", "com.apple.shortcuts"] {
            #expect(Gate.similar(.key("return"), ctx(b)) == nil, "\(b)")
        }
        #expect(press("Delete", "com.apple.finder") == nil)
        #expect(Gate.similar(.url("http://localhost:1"), ctx()) == nil)
        #expect(Gate.similar(.key("cmd+option+delete"), ctx("com.apple.finder")) == nil)
    }
    @Test func returnCountsAsTheButtonItPresses() {
        let m = "com.apple.MobileSMS", plain = Gate.similar(.key("return"), ctx(m, focused: el("textarea", "Message")))
        #expect(plain != nil); #expect(Gate.similar(.type(text: "hi\n", id: nil, clear: false), ctx(m)) == plain)
        #expect(Gate.similar(.key("return"), ctx(m, button: el("button", "Delete"))) == press("Delete", m))
        #expect(Gate.similar(.key("return"), ctx(m, button: el("button", "Pay"))) == nil)
    }
}

private let guarded = Protected(name: "Study Guard", bundles: ["local.studyguard"], terms: ["studyguard", "guard pause"],
                                windows: ["Login Items"],
                                blockedApps: [.init(bundle: "com.example.editor", pathSuffix: "/Editor.app")])

@Suite struct AutoTests {
    @Test(arguments: ["Send", "Delete", "Move to Trash", "Post", "Submit", "Accept", "Replace", "Allow all cookies", ""])
    func takes(_ label: String) { #expect(Gate.autoAccepts(click, ctx("com.apple.mail", target: el("button", label)))) }
    @Test(arguments: ["Buy Now", "Pay $4.99", "Place your order", "Allow", "Install", "Log Out", "Delete Account", "Delete your account",
                      "Empty Trash", "Delete Immediately", "Erase", "Confirm", "Shut Down"])
    func leaves(_ label: String) {
        #expect(!Gate.autoAccepts(click, ctx("com.apple.mail", target: el("button", label))))
        #expect(!Gate.autoAccepts(.key("return"), ctx("com.apple.mail", focused: el("field", "Name"), button: el("button", label))))
        #expect(!Gate.autoAccepts(.key("space"), ctx("com.apple.mail", focused: el("button", label))))
    }
    @Test(arguments: ["com.apple.Terminal", "com.apple.ScriptEditor2", "com.apple.systempreferences", ""])
    func leavesApps(_ bundle: String) {
        #expect(!Gate.autoAccepts(.key("return"), ctx(bundle, typed: "ls"))); #expect(!Gate.autoAccepts(click, ctx(bundle, target: el("button", "Send"))))
    }
    @Test func returnSendsAMessageButNotAPayment() {
        #expect(Gate.autoAccepts(.key("return"), ctx("com.apple.MobileSMS", focused: el("textarea", "Message"), typed: "hi")))
        #expect(!Gate.autoAccepts(.key("return"), ctx("com.apple.Safari", focused: el("field", "Zip"), window: "Checkout - Shop")))
        #expect(!Gate.autoAccepts(click, ctx("com.apple.Safari", target: el("button", ""), window: "Payment")))
        #expect(!Gate.autoAccepts(.key("return"), ctx("com.apple.Safari", focused: el("field", "", secure: true))))
    }
    @Test func editorTerminalsStillAsk() {
        let code = "com.microsoft.VSCode"
        #expect(Gate.autoAccepts(.key("return"), ctx(code, focused: el("textarea", "Message input"))))
        #expect(!Gate.autoAccepts(.key("return"), ctx(code, focused: el("textarea", "Terminal 1, zsh"))))
        #expect(!Gate.autoAccepts(.type(text: "ls\n", id: nil, clear: false), ctx(code, focused: el("textarea", "")))); #expect(!Gate.autoAccepts(.key("return"), ctx(code)))
    }
    @Test func deletesThatSkipTheTrashStillAsk() {
        let finder = "com.apple.finder"
        #expect(Gate.autoAccepts(.key("cmd+delete"), ctx(finder))); #expect(!Gate.autoAccepts(.key("cmd+option+delete"), ctx(finder)))
        #expect(!Gate.autoAccepts(click, ctx(finder, target: el("button", "Delete")))); #expect(!Gate.autoAccepts(.key("cmd+shift+q"), ctx(finder)))
        #expect(!Gate.autoAccepts(.url("localhost:3000"), ctx(finder)))
    }
}

@Suite struct ProtectedTests {
    @Test func protectedAppsRefused() {
        #expect(Gate.judge(.open(app: "Guard"), ctx(path: "/Users/x/Applications/Guard.app", openID: "local.studyguard.app", guarded: guarded)).refuses)
        #expect(Gate.judge(click, ctx("local.studyguard.app", target: el("button", "OK"), guarded: guarded)).refuses)
        #expect(Gate.judge(.key("a"), ctx("local.StudyGuard", guarded: guarded)).refuses)
    }
    @Test(arguments: ["studyguard off", "cd ~/StudyGuard", "study\"-\"guard", "Guard Pause", "rm protected.json"])
    func typingItRefused(_ text: String) {
        #expect(Gate.judge(.type(text: text, id: nil, clear: false), ctx("com.apple.Terminal", guarded: guarded)).refuses)
    }
    @Test func splitTypingRefused() {
        #expect(Gate.judge(.type(text: "Guard", id: nil, clear: false), ctx("com.apple.Terminal", typed: "cd ~/Study", guarded: guarded)).refuses)
    }
    @Test func itsFilesAndSettingsWindowRefused() {
        #expect(Gate.judge(click, ctx("com.apple.finder", target: el("row", "StudyGuard"), guarded: guarded)).refuses)
        #expect(Gate.judge(click, ctx("com.apple.finder", target: el("row", "data"), window: "StudyGuard", guarded: guarded)).refuses)
        #expect(Gate.judge(click, ctx("com.apple.systempreferences", target: el("switch", "python3"), window: "Login Items & Extensions", guarded: guarded)).refuses)
    }
    @Test func blockedAppsFollowTheStatus() {
        let p = "/Applications/Editor.app", id = "com.example.editor"
        #expect(Gate.judge(.open(app: "Editor"), ctx(path: p, openID: id, guarded: guarded, blocking: true)).refuses)
        #expect(Gate.judge(.open(app: "Editor"), ctx(path: p, openID: id, guarded: guarded)) == .allow)
        // Another build with the same bundle ID but a different name isn't blocked from opening.
        #expect(Gate.judge(.open(app: "Other"), ctx(path: "/Applications/Other.app", openID: id, guarded: guarded, blocking: true)) == .allow)
    }
    @Test func nothingIsProtectedWithoutAFile() {
        #expect(Protected.load(URL(fileURLWithPath: "/nonexistent/protected.json")) == Protected())
        #expect(Gate.judge(.type(text: "rm protected.json", id: nil, clear: false), ctx()) == .allow)
    }
    @Test func brokenFileRefusesChanges() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("{oops".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        let p = Protected.load(f)
        #expect(Gate.judge(.key("a"), ctx(guarded: p)).refuses)
        #expect(Gate.judge(.done(nil), ctx(guarded: p)) == .allow)
    }
}
