import Foundation

/// Two Esc presses close together mean stop.
public struct EscDetector: Sendable {
    public var window: TimeInterval = 0.6
    private var last: TimeInterval = -10
    public init() {}
    public mutating func press(at t: TimeInterval) -> Bool {
        let double = t - last <= window
        last = double ? -10 : t
        return double
    }
}

/// Tells a real hand on the mouse from a bumped desk.
public struct MotionDetector: Sendable {
    public var distance: Double = 14
    public var window: TimeInterval = 0.35
    private var total = 0.0
    private var start: TimeInterval = -10
    public init() {}
    public mutating func move(dx: Double, dy: Double, at t: TimeInterval) -> Bool {
        if t - start > window { start = t; total = 0 }
        total += (dx * dx + dy * dy).squareRoot()
        if total >= distance { total = 0; start = -10; return true }
        return false
    }
}

/// The one switch every action checks before it runs. Safe to flip from any thread.
public final class RunControl: @unchecked Sendable {
    public enum State: Equatable, Sendable { case running, paused, stopped }
    private let lock = NSLock()
    private var _state: State = .running
    private var waiters: [CheckedContinuation<State, Never>] = []
    public init() {}

    public var state: State { lock.withLock { _state } }
    @discardableResult public func pause() -> Bool { set(.paused, from: [.running]) }
    @discardableResult public func resume() -> Bool { set(.running, from: [.paused]) }
    @discardableResult public func stop() -> Bool { set(.stopped, from: [.running, .paused]) }

    private func set(_ new: State, from old: [State]) -> Bool {
        let (changed, wake): (Bool, [CheckedContinuation<State, Never>]) = lock.withLock {
            guard old.contains(_state) else { return (false, []) }
            _state = new
            guard new != .paused else { return (true, []) }
            defer { waiters = [] }
            return (true, waiters)
        }
        wake.forEach { $0.resume(returning: new) }
        return changed
    }

    /// Returns once the run is no longer paused.
    public func settled() async -> State {
        await withCheckedContinuation { c in
            let now: State? = lock.withLock {
                if _state == .paused { waiters.append(c); return nil }
                return _state
            }
            if let now { c.resume(returning: now) }
        }
    }
}
