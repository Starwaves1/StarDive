/// Every event Dive posts carries this in `eventSourceUserData`, so Dive's own key monitors
/// (push-to-talk, double-Esc) can tell the agent's keystrokes from the user's.
public let diveEventTag: Int64 = 0x4449_5645
