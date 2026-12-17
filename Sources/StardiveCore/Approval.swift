import Foundation

/// What a separate model decided the user's words meant for a pending request.
public struct ApprovalVerdict: Sendable, Equatable {
    public enum Decision: String, Sendable {
        case once, session, always, no
        case notAnAnswer = "not_an_answer"
    }

    public var decision: Decision
    public var confidence: Double
    public var quote: String

    public init(_ decision: Decision, confidence: Double, quote: String = "") {
        (self.decision, self.confidence, self.quote) = (decision, confidence, quote)
    }

    public static let undecided = ApprovalVerdict(.notAnAnswer, confidence: 0)

    /// Strict parsing of the classifier's reply: the first JSON object in it, every field present and in range.
    public static func parse(_ text: String) -> ApprovalVerdict? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: Data(text[start...end].utf8)),
              let decision = o["decision"]?.string.flatMap(Decision.init(rawValue:)),
              let confidence = o["confidence"]?.double, (0...1).contains(confidence),
              let quote = o["quote"]?.string
        else { return nil }
        return ApprovalVerdict(decision, confidence: confidence, quote: quote)
    }
}

/// Decides what the user's words mean for a request; the real one is a fresh Sonnet call.
public protocol ApprovalClassifier: Sendable {
    func classify(_ request: ConnectorRequest, utterance: String) async -> (ApprovalVerdict, JSONValue?)
}

/// What Stardive does with a verdict. Kept safety rules: Always needs a click; on a call every grant needs a click.
public enum ApprovalOutcome: Sendable, Equatable {
    case grant(ConnectorScope)
    /// "always" by voice: allowed for this session, and the bubble asks for a click to keep it.
    case grantSessionAskClick
    /// A grant spoken on a call: the request keeps waiting for a click.
    case clickNeeded
    /// Not an answer (or not sure enough): the request keeps waiting and the user's words go to Claude as usual.
    case passThrough

    public static let minimumConfidence = 0.8

    public static func from(_ verdict: ApprovalVerdict, onCall: Bool) -> ApprovalOutcome {
        guard verdict.decision != .notAnAnswer, verdict.confidence >= minimumConfidence else { return .passThrough }
        switch verdict.decision {
        case .no: return .grant(.no)
        case _ where onCall: return .clickNeeded
        case .always: return .grantSessionAskClick
        case .once: return .grant(.once)
        case .session: return .grant(.session)
        case .notAnAnswer: return .passThrough
        }
    }
}

/// The real classifier: the unmodified `claude -p --model sonnet` with no tools, no MCP, project settings only, no
/// transcript, and a tight prompt. Anything but valid JSON within `timeout` counts as not an answer.
public struct ClaudeApprovalClassifier: ApprovalClassifier {
    public var model = "sonnet"
    public var timeout: TimeInterval = 5
    /// claude, unless a test points elsewhere.
    public var executable: String?

    public init(model: String = "sonnet", timeout: TimeInterval = 5, executable: String? = nil) {
        (self.model, self.timeout, self.executable) = (model, timeout, executable)
    }

    public static let systemPrompt = """
    You decide whether a person's spoken words answer a permission request, and which choice they mean.
    Choices: "once" (only for this task), "session" (until Stardive quits, the call ends or 4 idle hours), "always" (from now on), "no" (refuse).
    Reply with only one JSON object and nothing else:
    {"decision": "once" | "session" | "always" | "no" | "not_an_answer", "confidence": 0 to 1, "quote": "the exact words you relied on"}
    Rules: any refusal or negation of granting means "no" ("no, not for now" is no). A plain yes, okay or sure means \
    "once". Words that aren't clearly answering this request (side talk, other people, unrelated sentences, \
    "I always forget") are "not_an_answer". When unsure, use "not_an_answer" or a low confidence.
    """

    public static func message(_ request: ConnectorRequest, utterance: String) -> String {
        "Request: Stardive wants \(request.connector.name) to \(request.reason).\nWhat the user said: \(JSONValue.string(utterance).lineData.dropLast().string)"
    }

    public static func arguments(model: String, message: String) -> [String] {
        ["-p", "--model", model, "--output-format", "json", "--tools", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
         "--setting-sources", "project", "--no-session-persistence", "--disable-slash-commands", "--permission-mode", "dontAsk",
         "--system-prompt", systemPrompt, message]
    }

    public func classify(_ request: ConnectorRequest, utterance: String) async -> (ApprovalVerdict, JSONValue?) {
        guard let claude = executable ?? ClaudeCommand.locateClaude() else { return (.undecided, nil) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        process.arguments = Self.arguments(model: model, message: Self.message(request, utterance: utterance))
        process.environment = ClaudeCommand.environment(from: ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (.undecided, nil) }
        let deadline = Date() + timeout
        while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(25)) }
        if process.isRunning {
            process.terminate()
            return (.undecided, nil)
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        guard let reply = try? JSONDecoder().decode(JSONValue.self, from: data), let text = reply["result"]?.string else { return (.undecided, nil) }
        return (ApprovalVerdict.parse(text) ?? .undecided, reply)
    }
}

private extension Data {
    var string: String { String(decoding: self, as: UTF8.self) }
}
