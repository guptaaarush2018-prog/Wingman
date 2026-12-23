import AppKit
import SwiftUI
import WingmanCore

@MainActor final class BarModel: ObservableObject {
    enum Mode: Equatable { case hidden, input, listening, working, paused, confirm(String, always: String?), question(String), message(String) }
    @Published var mode: Mode = .hidden
    @Published var text = ""
    @Published var status = ""
    @Published var model = ""
    @Published var heard = ""
    @Published var auto = false
    var submit: (String) -> Void = { _ in }
    var stop: () -> Void = {}
    var resume: () -> Void = {}
    var answer: (Answer) -> Void = { _ in }
    var reply: (String?) -> Void = { _ in }
    var close: () -> Void = {}
}

/// Floats over everything without making Wingman the active app, so the app being controlled keeps its place.
final class BarPanel: NSPanel {
    var wantsKey = false
    override var canBecomeKey: Bool { wantsKey }
    override var canBecomeMain: Bool { false }
}

struct BarView: View {
    @ObservedObject var m: BarModel
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 12) { content }
            .font(.system(size: 15))
            .padding(.horizontal, 16).padding(.vertical, 11)
            .frame(width: 560, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.12)))
            .padding(18)
            .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch m.mode {
        case .hidden: EmptyView()
        case .input:
            field("What should I do?") { m.submit($0) }
            autoTag
            Text("esc").font(.system(size: 11)).foregroundStyle(.tertiary)
        case .listening:
            Image(systemName: "mic.fill").foregroundStyle(.red)
            Text(m.heard.isEmpty ? "Listening" : m.heard).foregroundStyle(m.heard.isEmpty ? .secondary : .primary)
                .lineLimit(4).truncationMode(.head).fixedSize(horizontal: false, vertical: true)
            Spacer()
        case .working:
            ProgressView().controlSize(.small)
            Text(m.status.isEmpty ? "Looking" : m.status).lineLimit(2)
            Spacer()
            autoTag
            Text(m.model).font(.system(size: 11)).foregroundStyle(.tertiary)
            Button("Stop", action: m.stop).help("Or press Esc twice")
        case .paused:
            Image(systemName: "pause.fill").foregroundStyle(.secondary)
            Text("Paused, you have the Mac.")
            Spacer()
            Button("Stop", action: m.stop)
            Button("Continue", action: m.resume).buttonStyle(.borderedProminent)
        case .confirm(let q, let always):
            VStack(alignment: .leading, spacing: 3) {
                Text(q).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                if let always {
                    Text("Always covers \(always)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button("No") { m.answer(.no) }
            if always != nil { Button("Always") { m.answer(.always) }.help("Until you clear context or quit Wingman") }
            Button("Yes") { m.answer(.yes) }.buttonStyle(.borderedProminent)
        case .question(let q):
            VStack(alignment: .leading, spacing: 6) {
                Text(q).fixedSize(horizontal: false, vertical: true)
                field("Your answer") { m.reply($0) }
            }
            Button("Stop") { m.reply(nil) }
        case .message(let s):
            Text(s).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Close", action: m.close)
        }
    }

    @ViewBuilder private var autoTag: some View {
        if m.auto { Text("Auto").font(.system(size: 11, weight: .medium)).foregroundStyle(.orange) }
    }

    private func field(_ hint: String, _ go: @escaping (String) -> Void) -> some View {
        TextField(hint, text: $m.text).textFieldStyle(.plain).font(.system(size: 17)).focused($typing)
            .onAppear { typing = true }
            .onSubmit {
                let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { m.text = ""; go(t) }
            }
            .onExitCommand { m.close() }
    }
}

@MainActor final class Bar {
    let model = BarModel()
    private let panel: BarPanel
    private var hideLater: Task<Void, Never>?

    init() {
        panel = BarPanel(contentRect: .init(x: 0, y: 0, width: 596, height: 90), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: BarView(m: model))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
    }

    func show(_ mode: BarModel.Mode, hideAfter: TimeInterval? = nil) {
        hideLater?.cancel()
        model.mode = mode
        guard mode != .hidden else { panel.wantsKey = false; panel.orderOut(nil); return }
        var keyed = false
        if case .question = mode { keyed = true }
        if mode == .input { keyed = true }
        // Give the keyboard back to the app underneath before any keys are sent.
        if panel.wantsKey, !keyed { panel.orderOut(nil) }
        panel.wantsKey = keyed
        place()
        if keyed { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        DispatchQueue.main.async { self.place() }
        if let hideAfter {
            hideLater = Task { try? await Task.sleep(for: .seconds(hideAfter)); if !Task.isCancelled { self.show(.hidden) } }
        }
    }

    private func place() {
        guard let v = panel.contentView, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let s = v.fittingSize, f = screen.visibleFrame
        panel.setFrame(NSRect(x: f.midX - s.width / 2, y: f.minY + 40, width: s.width, height: s.height), display: true)
    }

    /// `p` is in global top-left coordinates, as events report it.
    func contains(_ p: CGPoint) -> Bool {
        guard panel.isVisible, let h = NSScreen.screens.first?.frame.height else { return false }
        return panel.frame.contains(NSPoint(x: p.x, y: h - p.y))
    }
}
