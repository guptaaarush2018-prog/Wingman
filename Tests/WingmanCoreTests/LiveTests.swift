import Foundation
import Testing
@testable import WingmanCore

/// A made-up shop app with one product per page, so a long task can be tried with the real Claude
/// without touching the Mac. Uses your plan, so it only runs with WINGMAN_LIVE=1 ./test.sh --filter Live
final class ShopHands: Hands, @unchecked Sendable {
    let prices: [Int], filler: Int
    var page = 0, done: [Action] = [], failEvery = 0, onStep: (Int) -> Void = { _ in }
    init(pages: Int, filler: Int) { prices = (0..<pages).map { 10 + ($0 * 37) % 83 }; self.filler = filler }

    private var screen: [Element] {
        var e = [Element(id: 1, role: "text", label: "Product \(page + 1) of \(prices.count)"),
                 Element(id: 2, role: "text", label: "Price: $\(prices[page])"),
                 Element(id: 3, role: "button", label: "Back", enabled: page > 0),
                 Element(id: 4, role: "button", label: "Next", enabled: page < prices.count - 1)]
        for i in 0..<filler { e.append(Element(id: 5 + i, role: "text", label: "Review \(i + 1) for product \(page + 1): arrived on time and works as described")) }
        return e
    }
    func begin() async {}
    func snapshot(image: Bool) async -> Snapshot { Snapshot(app: "Shop", bundleID: "com.example.shop", window: "Product \(page + 1)", elements: screen) }
    func context(for action: Action, typed: String) async -> GateContext {
        var t: Element?
        if case .click(let id, _) = action { t = screen.first { $0.id == id } }
        return GateContext(app: "Shop", bundleID: "com.example.shop", window: "Product \(page + 1)", target: t, typed: typed)
    }
    func perform(_ action: Action, control: RunControl) async throws {
        done.append(action); onStep(done.count)
        if failEvery > 0, done.count % failEvery == 0 { throw HandsError.failed("the button didn't respond") }
        guard case .click(let id, _) = action else { return }
        if id == 4, page < prices.count - 1 { page += 1 }
        if id == 3, page > 0 { page -= 1 }
    }
}

/// Passes everything to the real Claude and prints what came back.
final class Watched: Brain, @unchecked Sendable {
    let real: ClaudeBrain, name: String; var turns = 0
    init(_ b: ClaudeBrain, _ name: String) { real = b; self.name = name }
    func remembers(_ model: Model) -> Bool { real.remembers(model) }
    func isLong(_ model: Model) -> Bool { real.isLong(model) }
    func prepare(_ model: Model) { real.prepare(model) }
    func renew(_ model: Model) { real.renew(model) }
    func ask(_ text: String, model: Model, pngBase64: String?) -> AsyncThrowingStream<String, Error> {
        turns += 1
        let n = turns, start = Date(), s = real.ask(text, model: model, pngBase64: pngBase64)
        return AsyncThrowingStream { c in
            let t = Task {
                var all = ""
                do { for try await p in s { all += p; c.yield(p) }; c.finish() } catch { all += " ERROR \(error)"; c.finish(throwing: error) }
                print(self.name, String(format: "turn %d %@ %.1fs, %d chars in, context %d: ", n, model.name, Date().timeIntervalSince(start), text.count,
                             self.real.warm(model)?.contextTokens ?? 0) + all.replacingOccurrences(of: "\n", with: " ").prefix(260))
            }
            c.onTermination = { if case .cancelled = $0 { _ = t } }
        }
    }
    func interrupt() { real.interrupt() }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["WINGMAN_LIVE"] == "1")) struct LiveTests {
    @Test func longTaskFinishes() async { await shop("long", ShopHands(pages: 22, filler: 120)) }
    @Test func failingStepsDoNotEndIt() async {
        let h = ShopHands(pages: 10, filler: 20); h.failEvery = 4
        await shop("flaky", h)
    }
    @Test func aKilledClaudeIsReplaced() async {
        let h = ShopHands(pages: 8, filler: 20)
        await shop("killed", h, killAt: 4)
    }

    private func shop(_ name: String, _ h: ShopHands, killAt: Int = 0) async {
        let b = Watched(ClaudeBrain(workDir: FileManager.default.temporaryDirectory.appending(path: "wingman-live")), name)
        defer { b.real.closeAll() }
        if killAt > 0 { h.onStep = { if $0 == killAt { b.real.closeAll() } } }
        nonisolated(unsafe) var end = ""
        let r = Runner(hands: h, brain: b, apps: { [:] }, confirm: { _, _ in .no }, question: { _ in "Up to you." },
                       emit: { e in switch e { case .finished(let t): end = "finished \(t ?? "")"; case .failed(let t): end = "failed \(t)"
                                               case .timing, .handedOff: print(name, e); default: break } })
        await r.run("go through every product and tell me the total of all the prices and which product costs the most", control: RunControl())
        let top = h.prices.max()!
        print("\(name) END \(end)\n\(name) EXPECTED total \(h.prices.reduce(0, +)), most \(h.prices.firstIndex(of: top)! + 1) at \(top)")
        #expect(end.hasPrefix("finished")); #expect(end.contains("\(h.prices.reduce(0, +))") || end.contains("1,048"))
    }
}
