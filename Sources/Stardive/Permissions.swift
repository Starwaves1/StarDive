import AppKit
import ApplicationServices
import AVFoundation
import Speech
import StardiveCore

enum Permission: String, CaseIterable, Identifiable {
    case microphone = "Microphone"
    case speech = "Speech Recognition"
    case accessibility = "Accessibility"
    case screenRecording = "Screen Recording"

    var id: String { rawValue }

    func why(holdKey: TalkKey) -> String {
        switch self {
        case .microphone: "hear you while you hold \(holdKey.phrase)"
        case .speech: "turn speech into text on this Mac"
        case .accessibility: "click and type, and see \(holdKey.phrase) / Esc"
        case .screenRecording: "take screenshots for Claude"
        }
    }

    var isGranted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speech: SFSpeechRecognizer.authorizationStatus() == .authorized
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    @MainActor
    func request() {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            } else {
                openSettings("Privacy_Microphone")
            }
        case .speech:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
            } else {
                openSettings("Privacy_SpeechRecognition")
            }
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { openSettings("Privacy_Accessibility") }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
        }
    }

    private func openSettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    static var missing: [Permission] { allCases.filter { !$0.isGranted } }
}
