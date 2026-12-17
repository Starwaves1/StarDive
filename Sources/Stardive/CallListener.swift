import AVFoundation
import StardiveCore
import Speech

/// Listens for the whole call with Apple's on-device recognizer, one recognition request per utterance on a
/// continuously running microphone. Audio is never saved or played.
@MainActor
final class CallListener {
    var onPartial: (String) -> Void = { _ in }
    var onUtterance: (String) -> Void = { _ in }
    var onTick: () -> Void = {}
    /// The input device changed or recognition failed; the caller restarts listening.
    var onTrouble: (String) -> Void = { _ in }
    private var configObserver: NSObjectProtocol?

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let feed = RequestBox()
    private var engine: AVAudioEngine?
    private var task: SFSpeechRecognitionTask?
    private var segmenter = UtteranceSegmenter()
    private var ticker: Timer?
    private var requestStarted = Date()
    private var token = 0

    var isListening: Bool { engine != nil }

    func start(silence: TimeInterval) throws {
        stop()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw SpeechCapture.Failure.notAuthorized }
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw SpeechCapture.Failure.unavailable }
        segmenter = UtteranceSegmenter(silence: silence)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: feed.tap)
        engine.prepare()
        try engine.start()
        self.engine = engine
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTrouble("the microphone changed") }
        }
        newRequest()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        ticker?.invalidate()
        ticker = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        task?.cancel()
        task = nil
        feed.request = nil
        segmenter.reset()
        token += 1
    }

    /// Drops what the user's saying now (it was acted on as a stop) and listens afresh.
    func discardUtterance() {
        segmenter.reset()
        newRequest()
    }

    private func tick() {
        onTick()
        if let utterance = segmenter.finished(at: Date()) {
            onPartial("")
            onUtterance(utterance)
            newRequest()
        } else if segmenter.partial.isEmpty, Date().timeIntervalSince(requestStarted) > 50 {
            newRequest()
        }
    }

    private var failures: [Date] = []

    /// A recognizer error restarts recognition; three within 10 s restart the whole microphone path.
    private func recognitionFailed(_ reason: String) {
        failures = failures.filter { Date().timeIntervalSince($0) < 10 } + [Date()]
        if failures.count >= 3 {
            failures = []
            onTrouble("recognition kept failing: \(reason)")
        } else {
            newRequest()
        }
    }

    private func newRequest() {
        task?.cancel()
        feed.request?.endAudio()
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        feed.request = request
        requestStarted = Date()
        token += 1
        let mine = token
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let failure = error.map { "\($0.localizedDescription)" }
            let text = result?.bestTranscription.formattedString
            let ended = result?.speechRecognitionMetadata != nil
            Task { @MainActor in
                guard let self, mine == self.token else { return }
                if let failure, text == nil { return self.recognitionFailed(failure) }
                guard let text else { return }
                self.segmenter.heard(text, segmentEnded: ended, at: Date())
                self.onPartial(self.segmenter.partial)
            }
        }
    }
}

/// The microphone tap runs on an audio thread; it appends to whichever request is current.
final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _request: SFSpeechAudioBufferRecognitionRequest?

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.withLock { _request } }
        set { lock.withLock { _request = newValue } }
    }

    nonisolated var tap: AVAudioNodeTapBlock {
        { [weak self] buffer, _ in self?.request?.append(buffer) }
    }
}
