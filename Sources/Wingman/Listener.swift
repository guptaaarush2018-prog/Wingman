import AVFoundation
import Speech

/// Turns speech into text on this Mac while the talk key is held. No audio leaves the Mac or is saved.
@MainActor final class Listener {
    enum Problem: LocalizedError {
        case noMic, denied, unsupported
        var errorDescription: String? {
            switch self {
            case .noMic: return "I can't find a microphone."
            case .denied: return "Turn on Wingman in System Settings > Privacy & Security > Microphone, then try again."
            case .unsupported: return "This Mac can't turn speech into text by itself."
            }
        }
    }

    /// One held key press.
    private final class Session {
        let transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer
        let input: AsyncStream<AnalyzerInput>.Continuation, stream: AsyncStream<AnalyzerInput>
        var capture: CaptureInputSequenceProvider?, over = false
        var pump: Task<Void, Never>?, begin: Task<Void, Error>?, words: Task<String, Error>?
        init(_ locale: Locale) {
            transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
            (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        }
    }

    private var session: Session?
    private var locale: Locale?
    /// Counts key presses, so a start that is still getting ready knows the key was let go.
    private var turn = 0
    /// App names and the like, so "open Epoch" isn't heard as something else.
    var hints: () -> [String] = { [] }
    var onWords: (String) -> Void = { _ in }

    /// Gets Apple's speech model if it isn't on this Mac yet. Safe to call again.
    func prepare() async throws {
        if locale != nil { return }
        guard SpeechTranscriber.isAvailable else { throw Problem.unsupported }
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) }
        guard let found else { throw Problem.unsupported }
        let t = SpeechTranscriber(locale: found, preset: .progressiveTranscription)
        if let get = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await get.downloadAndInstall() }
        locale = found
    }

    static func allowed() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    /// The built-in microphone comes first: using a Bluetooth headset's would drop its sound to call quality.
    private static func mic() -> AVCaptureDevice? {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        return all.first { $0.uniqueID == "BuiltInMicrophoneDevice" } ?? AVCaptureDevice.default(for: .audio)
    }

    func start() async throws {
        turn += 1; let mine = turn
        guard await Self.allowed() else { throw Problem.denied }
        try await prepare()
        guard mine == turn else { return }
        guard let mic = Self.mic() else { throw Problem.noMic }
        let s = open()
        let source = try await CaptureInputSequenceProvider.providerWithSession(from: mic, compatibleWith: [s.transcriber])
        guard session === s, !s.over else { return }
        s.capture = source
        let input = s.input
        s.pump = Task.detached { do { for try await i in source.analyzerInputs { input.yield(i) } } catch {} }
        let run = source.captureSession
        await Task.detached { run.startRunning() }.value
        if session !== s || s.over { run.stopRunning() }
    }

    private func open() -> Session {
        drop()
        let s = Session(locale ?? Locale(identifier: "en_US"))
        session = s
        let context = AnalysisContext(); context.contextualStrings[.general] = Array(hints().prefix(100))
        s.begin = Task { try await s.analyzer.setContext(context); try await s.analyzer.start(inputSequence: s.stream) }
        s.words = Task { [weak self] in
            var done = ""
            for try await r in s.transcriber.results {
                let t = String(r.text.characters)
                if r.isFinal { done += t }
                if self?.session === s { self?.onWords((r.isFinal ? done : done + t).trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            return done.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    /// Stops listening and returns everything that was said.
    func finish() async throws -> String {
        turn += 1
        guard let s = session else { return "" }
        s.over = true
        if let c = s.capture {
            try? await Task.sleep(for: .milliseconds(80))     // the end of the last word
            let run = c.captureSession
            await Task.detached { run.stopRunning() }.value
        }
        s.pump?.cancel(); s.input.finish()
        defer { if session === s { session = nil } }
        try await s.begin?.value
        try await s.analyzer.finalizeAndFinishThroughEndOfInput()
        return try await s.words?.value ?? ""
    }

    func cancel() { turn += 1; drop() }

    private func drop() {
        guard let s = session else { return }
        session = nil; s.over = true
        s.pump?.cancel(); s.input.finish(); s.words?.cancel()
        let run = s.capture?.captureSession
        Task.detached { run?.stopRunning(); await s.analyzer.cancelAndFinishNow() }
    }

    #if DEV
    /// Plays a sound file into the listener at normal speed, in place of the microphone.
    func hear(_ file: URL) async throws {
        try await prepare()
        let s = open()
        let audio = try AVAudioFile(forReading: file), step = AVAudioFrameCount(audio.processingFormat.sampleRate / 10)
        let convert = try await AnalyzerInputConverter.converter(compatibleWith: [s.transcriber])
        while audio.framePosition < audio.length, let b = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: step) {
            try audio.read(into: b, frameCount: step)
            for i in try convert.convert(b, at: nil) { s.input.yield(i) }
            try await Task.sleep(for: .milliseconds(100))
        }
        for i in try convert.flush() { s.input.yield(i) }
    }
    #endif
}
