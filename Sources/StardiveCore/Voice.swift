import Foundation

/// Who turns the user's speech into text for one push-to-talk hold.
public enum Listener: String, Sendable {
    case wispr = "Wispr"
    case apple = "Apple"
}

/// `voice_engine` in the config file.
public enum VoiceEngine: String, Sendable {
    case auto, wispr, apple
}

/// `~/.config/stardive/config.toml`: `key = value` lines, `#` comments.
public struct StardiveConfig: Sendable, Equatable {
    public var voiceEngine: VoiceEngine = .auto
    public var callHotkey: CallHotkey = .rightCommand
    /// Seconds of quiet that end an utterance on a call.
    public var callSilence: TimeInterval = 0.9

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/stardive/config.toml")
    }

    public init(voiceEngine: VoiceEngine = .auto) {
        self.voiceEngine = voiceEngine
    }

    public init(parsing text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let parts = content.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "voice_engine": VoiceEngine(rawValue: parts[1].lowercased()).map { voiceEngine = $0 }
            case "call_hotkey": CallHotkey(rawValue: parts[1].lowercased()).map { callHotkey = $0 }
            case "call_silence": Double(parts[1]).map { callSilence = min(max($0, 0.4), 5) }
            default: break
            }
        }
    }

    public static func load(_ url: URL = defaultURL) -> StardiveConfig {
        (try? String(contentsOf: url, encoding: .utf8)).map(StardiveConfig.init(parsing:)) ?? StardiveConfig()
    }
}

/// A process CoreAudio reports as doing audio I/O.
public struct AudioUser: Sendable, Equatable {
    public var pid: Int32
    public var bundleID: String
    public var name: String
    public var input: Bool
    public var output: Bool

    public init(pid: Int32, bundleID: String, name: String, input: Bool, output: Bool = false) {
        (self.pid, self.bundleID, self.name, self.input, self.output) = (pid, bundleID, name, input, output)
    }
}

public enum CallDetector {
    public static let wisprPrefix = "com.electron.wispr-flow"

    /// System services that listen or capture without a call: Siri, dictation, Voice Control, screen capture.
    static let background: Set<String> = [
        "com.apple.CoreSpeech", "com.apple.corespeechd_system", "com.apple.assistantd", "com.apple.Siri",
        "com.apple.accessibility.heard", "com.apple.universalaccessd", "com.apple.replayd",
    ]

    /// Native call apps; any audio from them means a call. In a browser only the microphone counts.
    static let callApps = [
        "com.hnc.Discord", "us.zoom", "com.apple.FaceTime", "com.apple.avconferenced", "com.apple.TelephonyUtilities",
        "com.microsoft.teams", "com.tinyspeck.slackmacgap", "org.whispersystems.signal-desktop",
    ]

    /// Dictation apps (Wispr Flow, macOS dictation) with the mic open: the user is talking to them, not to Stardive.
    static let dictationApps = [wisprPrefix, "com.apple.inputmethod.ironwood", "com.apple.DictationIM", "com.apple.SpeechRecognitionCore"]

    public static func dictating(among users: [AudioUser]) -> Bool {
        users.contains { user in user.input && dictationApps.contains { user.bundleID.hasPrefix($0) } }
    }

    /// The process that makes this a call, if any.
    public static func call(among users: [AudioUser], stardivePID: Int32) -> AudioUser? {
        users.first { user in
            guard user.pid != stardivePID, !user.bundleID.hasPrefix(wisprPrefix), !background.contains(user.bundleID) else { return false }
            let callApp = callApps.contains { user.bundleID.hasPrefix($0) }
            return user.input || (callApp && user.output)
        }
    }
}

public enum VoiceChoice {
    public static func choose(_ engine: VoiceEngine, wisprRunning: Bool, call: AudioUser?) -> (listener: Listener, reason: String) {
        switch engine {
        case .apple: return (.apple, "voice_engine = apple")
        case _ where !wisprRunning: return (.apple, "Wispr Flow isn't running")
        case .wispr: return (.wispr, "voice_engine = wispr")
        case .auto:
            if let call { return (.apple, "in a call (\(call.name.isEmpty ? call.bundleID : call.name))") }
            return (.wispr, "not in a call")
        }
    }
}
