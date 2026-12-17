import AVFoundation
import Speech

/// On-device speech-to-text for one push-to-talk hold. Audio never leaves the Mac and is never saved or played.
@MainActor
final class SpeechCapture {
    enum Failure: Error, CustomStringConvertible {
        case unavailable
        case notAuthorized

        var description: String {
            switch self {
            case .unavailable: "On-device speech recognition isn't available. Turn on Dictation in System Settings › Keyboard so the language model downloads."
            case .notAuthorized: "Dive needs Microphone and Speech Recognition access."
            }
        }
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var final: CheckedContinuation<String, Never>?
    /// Each hold's id, so a previous hold's late callbacks and fallback timer can't touch this one.
    private var hold = 0

    func start() throws {
        cancel()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw Failure.notAuthorized }
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw Failure.unavailable }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        let engine = AVAudioEngine()
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: Self.feeder(request))
        engine.prepare()
        try engine.start()

        latest = ""
        hold += 1
        let token = hold
        self.engine = engine
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in self?.receive(text, isFinal: isFinal || failed, hold: token) }
        }
    }

    /// Stops listening and waits briefly for the recognizer's final text.
    func finish() async -> String {
        guard request != nil else { return latest }
        stopAudio()
        request?.endAudio()
        let token = hold
        let text = await withCheckedContinuation { continuation in
            final = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if self?.hold == token { self?.resolve() }
            }
        }
        task = nil
        request = nil
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        resolve()
    }

    private func receive(_ text: String?, isFinal: Bool, hold token: Int) {
        guard token == hold else { return }
        if let text { latest = text }
        if isFinal { resolve() }
    }

    private func resolve() {
        final?.resume(returning: latest)
        final = nil
    }

    private func stopAudio() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private nonisolated static func feeder(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }
}
