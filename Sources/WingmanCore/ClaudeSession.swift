import Foundation

public enum BrainError: Error, LocalizedError {
    case notFound, exited(String), failed(String)
    public var errorDescription: String? {
        switch self {
        case .notFound: return "Claude Code isn't installed where I look for it."
        case .exited(let s): return "Claude stopped: \(s)"
        case .failed(let s): return s
        }
    }
}

/// One long-lived `claude -p` process on the user's plan. Text comes back as it is written.
public final class ClaudeSession: @unchecked Sendable {
    public let model: Model
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var partial = Data()
    private var turns: [Turn] = []
    private var lastError = ""
    private var _tokens = 0, _lastUsed = Date(), _alive = false
    private final class Turn { let out: AsyncThrowingStream<String, Error>.Continuation?; var sawText = false
        init(_ o: AsyncThrowingStream<String, Error>.Continuation?) { out = o } }

    public init(model: Model) { self.model = model }

    public var isAlive: Bool { lock.withLock { _alive } }
    public var idle: TimeInterval { lock.withLock { turns.isEmpty ? Date().timeIntervalSince(_lastUsed) : 0 } }
    /// Screen lists pile up in the conversation and all of it is read again every turn, so it gets replaced.
    /// Starting over costs only about 1,500 tokens here, which is why this is far below Relay's 100k.
    public static let handOffAt = 20_000
    public var isStale: Bool { contextTokens > Self.handOffAt }
    public var contextTokens: Int { lock.withLock { _tokens } }

    public static func findClaude() -> String? {
        ["/opt/homebrew/bin/claude", "/usr/local/bin/claude", NSHomeDirectory() + "/.local/bin/claude",
         NSHomeDirectory() + "/.claude/local/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func start(system: String, workDir: URL) throws {
        guard let path = Self.findClaude() else { throw BrainError.notFound }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["-p", "--model", model.rawValue, "--effort", "low", "--input-format", "stream-json",
                             "--output-format", "stream-json", "--include-partial-messages", "--verbose", "--tools", "",
                             "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence", "--system-prompt", system]
        var env = ProcessInfo.processInfo.environment
        // Use the plan login, never an API key, and don't look like a nested Claude Code session.
        for k in env.keys where k.hasPrefix("ANTHROPIC_") || k.hasPrefix("CLAUDE") { env[k] = nil }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        process.currentDirectoryURL = workDir
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in self?.receive(h.availableData) }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            if let self, let s = String(data: d, encoding: .utf8) { self.lock.withLock { self.lastError = String(s.suffix(300)) } }
        }
        process.terminationHandler = { [weak self] _ in self?.ended() }
        try process.run()
        lock.withLock { _alive = true }
        send(Prompt.warmUp, image: nil, turn: Turn(nil))
    }

    /// Text pieces of the reply, in order.
    public func ask(_ text: String, pngBase64: String? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { c in
            guard isAlive else { c.finish(throwing: BrainError.exited(lock.withLock { lastError })); return }
            send(text, image: pngBase64, turn: Turn(c))
        }
    }

    public func interrupt() {
        guard lock.withLock({ _alive && !turns.isEmpty }) else { return }
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
    }

    public func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    private func send(_ text: String, image: String?, turn: Turn) {
        lock.withLock { turns.append(turn); _lastUsed = Date() }
        var content: Any = text
        if let image {
            content = [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image]],
                       ["type": "text", "text": text]]
        }
        write(["type": "user", "message": ["role": "user", "content": content]])
    }

    private func write(_ o: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(10)
        try? input.fileHandleForWriting.write(contentsOf: d)
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { output.fileHandleForReading.readabilityHandler = nil; return }
        partial.append(data)
        while let nl = partial.firstIndex(of: 10) {
            let line = partial[partial.startIndex..<nl]
            if let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] { handle(o) }
            partial.removeSubrange(partial.startIndex...nl)
        }
    }

    private func handle(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "stream_event":
            guard let e = o["event"] as? [String: Any] else { return }
            if let m = e["message"] as? [String: Any], let u = m["usage"] as? [String: Any] {
                let n = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
                lock.withLock { _tokens = n }
            }
            if let d = e["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String {
                let turn = lock.withLock { turns.first }
                turn?.sawText = true
                turn?.out?.yield(t)
            }
        case "result":
            let turn: Turn? = lock.withLock { _lastUsed = Date(); return turns.isEmpty ? nil : turns.removeFirst() }
            if (o["is_error"] as? NSNumber)?.boolValue == true, turn?.sawText == false {
                turn?.out?.finish(throwing: BrainError.failed(String((o["result"] as? String ?? "Claude couldn't answer.").prefix(300))))
            } else { turn?.out?.finish() }
        default: break
        }
    }

    private func ended() {
        let (open, err): ([Turn], String) = lock.withLock { defer { turns = [] }; _alive = false; return (turns, lastError) }
        open.forEach { $0.out?.finish(throwing: BrainError.exited(err)) }
    }
}

public protocol Brain: AnyObject, Sendable {
    func ask(_ text: String, model: Model, pngBase64: String?) -> AsyncThrowingStream<String, Error>
    func interrupt()
    /// False when the conversation is gone, so the next message has to explain the task again.
    func remembers(_ model: Model) -> Bool
    /// Whether the conversation has grown enough to be worth replacing.
    func isLong(_ model: Model) -> Bool
    /// Starts a replacement in the background, so `renew` doesn't have to wait for it.
    func prepare(_ model: Model)
    /// Swaps in a fresh conversation that has seen nothing.
    func renew(_ model: Model)
}

/// Keeps sessions warm while they are being used and drops them after a while, since each holds memory.
public final class ClaudeBrain: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [Model: ClaudeSession] = [:], spares: [Model: ClaudeSession] = [:]
    private let workDir: URL
    public var keepWarm: TimeInterval = 15 * 60

    public init(workDir: URL) { self.workDir = workDir }

    @discardableResult
    public func warm(_ model: Model) -> ClaudeSession? { try? session(model) }

    private func session(_ model: Model) throws -> ClaudeSession {
        try lock.withLock {
            if let s = sessions[model], s.isAlive { return s }
            let s = try spares.removeValue(forKey: model).flatMap { $0.isAlive ? $0 : nil } ?? fresh(model)
            sessions[model] = s
            return s
        }
    }

    private func fresh(_ model: Model) throws -> ClaudeSession {
        let s = ClaudeSession(model: model)
        try s.start(system: Prompt.system(for: model), workDir: workDir)
        return s
    }

    public func remembers(_ model: Model) -> Bool { lock.withLock { sessions[model]?.isAlive ?? false } }
    public func isLong(_ model: Model) -> Bool { lock.withLock { sessions[model]?.isStale ?? false } }

    public func prepare(_ model: Model) {
        lock.withLock { if spares[model]?.isAlive != true { spares[model] = try? fresh(model) } }
    }

    public func renew(_ model: Model) {
        lock.withLock { sessions.removeValue(forKey: model) }?.close()
        warm(model)
    }

    public func ask(_ text: String, model: Model, pngBase64: String?) -> AsyncThrowingStream<String, Error> {
        do { return try session(model).ask(text, pngBase64: pngBase64) }
        catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    }

    public func interrupt() { lock.withLock { Array(sessions.values) }.forEach { $0.interrupt() } }

    /// Call between requests: swaps out long conversations and closes idle ones.
    public func tidy() {
        let old: [ClaudeSession] = lock.withLock {
            let gone = sessions.filter { $0.value.isStale || $0.value.idle > keepWarm || !$0.value.isAlive }
            gone.keys.forEach { sessions[$0] = nil }
            // Left over when a task ended before its handoff. One for a session being replaced now is about to be used.
            let extra = spares.filter { gone[$0.key]?.isStale != true }
            extra.keys.forEach { spares[$0] = nil }
            return Array(gone.values) + extra.values
        }
        for s in old {
            if s.isAlive, s.isStale, s.idle < 60 { warm(s.model) }
            s.close()
        }
    }

    public func closeAll() {
        lock.withLock { defer { sessions = [:]; spares = [:] }; return Array(sessions.values) + spares.values }.forEach { $0.close() }
    }
}
