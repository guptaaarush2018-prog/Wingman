import AppKit
import WingmanCore

/// Listens to the real mouse and keyboard so the user always wins: Esc twice stops, any other input pauses.
final class InputWatch {
    var onStop: (() -> Void)?
    var onUserInput: (() -> Void)?
    /// Right Option went down or up. nil means another key joined in, so it wasn't meant for us.
    var onTalk: ((Bool?) -> Void)?
    private var talking = false
    /// Points on our own panel don't count as taking over.
    var isOurs: ((CGPoint) -> Bool)?
    private var tap: CFMachPort?
    private var esc = EscDetector(), motion = MotionDetector()

    var isWorking: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    /// Returns false when macOS won't allow it; the app then refuses to run anything.
    func start() -> Bool {
        if isWorking { return true }
        if let tap { CGEvent.tapEnable(tap: tap, enable: true); if isWorking { return true } }
        let kinds: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .flagsChanged]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
                                        callback: { _, type, event, me in
            Unmanaged<InputWatch>.fromOpaque(me!).takeUnretainedValue().handle(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return isWorking
    }

    private func handle(_ type: CGEventType, _ e: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard e.getIntegerValueField(.eventSourceUserData) != wingmanMark else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .flagsChanged:
            // 61 is Right Option; 0x40 is its own bit, as the plain Option flag is shared with the left key.
            guard e.getIntegerValueField(.keyboardEventKeycode) == 61 else {
                if talking { talking = false; onTalk?(nil) }
                return
            }
            let down = e.flags.rawValue & 0x40 != 0
            if down != talking { talking = down; onTalk?(down) }
        case .keyDown:
            if talking { talking = false; onTalk?(nil); return }
            if e.getIntegerValueField(.keyboardEventKeycode) == 53 {
                if e.getIntegerValueField(.keyboardEventAutorepeat) == 0, esc.press(at: now) { onStop?() }
            } else { onUserInput?() }
        case .mouseMoved, .leftMouseDragged:
            if motion.move(dx: e.getDoubleValueField(.mouseEventDeltaX), dy: e.getDoubleValueField(.mouseEventDeltaY), at: now),
               isOurs?(e.location) != true { onUserInput?() }
        default:
            if isOurs?(e.location) != true { onUserInput?() }
        }
    }
}
