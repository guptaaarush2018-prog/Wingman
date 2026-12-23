import AppKit

/// Shows where Claude is about to act. Clicks pass through it, and the user's own pointer stays theirs.
@MainActor final class Cursor {
    private static let side: CGFloat = 80
    private let panel: NSPanel, arrow = CAShapeLayer(), ring = CAShapeLayer()
    private var last = CGPoint.zero, lastAt = Date.distantPast
    private var hideLater: Task<Void, Never>?

    init() {
        let side = Self.side, mid = side / 2
        panel = NSPanel(contentRect: .init(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        let v = NSView(frame: .init(x: 0, y: 0, width: side, height: side)); v.wantsLayer = true
        v.setAccessibilityElement(false)
        panel.contentView = v

        let orange = NSColor(srgbRed: 0.85, green: 0.42, blue: 0.27, alpha: 1).cgColor
        ring.path = CGPath(ellipseIn: .init(x: -16, y: -16, width: 32, height: 32), transform: nil)
        ring.position = .init(x: mid, y: mid)
        ring.fillColor = nil; ring.strokeColor = orange; ring.lineWidth = 2.5; ring.opacity = 0
        // The tip is the exact point, in the middle of the window.
        let p = CGMutablePath()
        p.addLines(between: [(0, 0), (0, -23), (5.6, -17.8), (9.6, -26.6), (13.8, -24.7), (9.9, -16.1), (17, -15.4)].map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        arrow.path = p; arrow.position = .init(x: mid, y: mid)
        arrow.fillColor = orange; arrow.strokeColor = .white; arrow.lineWidth = 1.8; arrow.lineJoin = .round
        arrow.shadowColor = .black; arrow.shadowOpacity = 0.35; arrow.shadowRadius = 3; arrow.shadowOffset = .init(width: 0, height: -1)
        v.layer?.addSublayer(ring); v.layer?.addSublayer(arrow)
    }

    /// `p` is in global top-left coordinates, as Accessibility reports it.
    func point(_ p: CGPoint) {
        hideLater?.cancel()
        if p == last, Date().timeIntervalSince(lastAt) < 0.5, panel.isVisible { return }
        last = p; lastAt = Date()
        guard let h = NSScreen.screens.first?.frame.height else { return }
        func origin(_ q: NSPoint) -> NSPoint { .init(x: q.x - Self.side / 2, y: q.y - Self.side / 2) }
        // It sets off from the user's pointer the first time.
        if !panel.isVisible { panel.setFrameOrigin(origin(NSEvent.mouseLocation)); panel.alphaValue = 1; panel.orderFrontRegardless() }
        let to = NSRect(origin: origin(.init(x: p.x, y: h - p.y)), size: panel.frame.size)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { c in
            c.duration = still ? 0 : 0.18; c.timingFunction = .init(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(to, display: true)
        }
        if !still { pulse(after: 0.14) }
    }

    private func pulse(after delay: Double) {
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.25; grow.toValue = 1.15
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 0.9; fade.toValue = 0
        let g = CAAnimationGroup(); g.animations = [grow, fade]; g.duration = 0.38; g.beginTime = CACurrentMediaTime() + delay
        ring.add(g, forKey: "pulse")
    }

    private func fade() { NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 0 } }

    func hide(after s: Double) {
        hideLater?.cancel()
        guard panel.isVisible else { return }
        hideLater = Task {
            try? await Task.sleep(for: .seconds(s))
            if Task.isCancelled { return }
            fade()
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }
}
