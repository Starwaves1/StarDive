/// Every event Stardive posts carries this in `eventSourceUserData`, so Stardive's own key monitors
/// (push-to-talk, double-Esc) can tell the agent's keystrokes from the user's.
public let stardiveEventTag: Int64 = 0x4449_5645

/// An event Stardive itself posted, which must never count as the user's (a click on a request bubble, a stop).
public func isStardiveEvent(userData: Int64?) -> Bool {
    userData == stardiveEventTag
}
