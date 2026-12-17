import Foundation
import Testing
@testable import StardiveCore

struct ChatHistoryTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func turnsAlternateInOrderWithStepsUnderTheirTurn() {
        var h = ChatHistory()
        h.userSaid("open safari", at: t0)
        h.step("opened Safari", at: t0 + 1)
        h.stardiveSaid("Opening it.", at: t0 + 1)
        h.step("clicked", at: t0 + 2)
        h.stardiveSaid("Done.", at: t0 + 3)
        h.userSaid("thanks", at: t0 + 4)
        #expect(h.entries.map(\.kind) == [
            .user("open safari"),
            .stardive(text: "Opening it.\n\nDone.", steps: ["opened Safari", "clicked"]),
            .user("thanks"),
        ])
        #expect(h.entries.map(\.id) == [0, 1, 2])
        #expect(h.entries[1].at == t0 + 1)
    }

    @Test func theFinalResultRepeatingTheLastReplyAddsNothing() {
        var h = ChatHistory()
        h.userSaid("save it", at: t0)
        h.stardiveSaid("Saved as hi.", at: t0 + 1)
        h.stardiveSaid("Saved as hi.", at: t0 + 2)
        h.stardiveSaid("  ", at: t0 + 3)
        #expect(h.entries.last?.kind == .stardive(text: "Saved as hi.", steps: []))
    }

    @Test func aFreshSessionGetsOneDividerButNotAtTheTop() {
        var h = ChatHistory()
        h.newConversation(at: t0)
        #expect(h.isEmpty)
        h.userSaid("open mail", at: t0)
        h.newConversation(at: t0 + 600)
        h.newConversation(at: t0 + 601)
        h.userSaid("open notes", at: t0 + 601)
        #expect(h.entries.map(\.kind) == [.user("open mail"), .newConversation, .user("open notes")])
    }

    @Test func clearEmptiesItAndIdsKeepIncreasing() {
        var h = ChatHistory()
        h.userSaid("a", at: t0)
        h.clear()
        #expect(h.isEmpty)
        h.userSaid("b", at: t0 + 1)
        #expect(h.entries.first?.id == 1)
    }

    @Test func itKeepsOnlyTheNewestEntries() {
        var h = ChatHistory()
        for i in 0..<(ChatHistory.limit + 10) { h.userSaid("\(i)", at: t0) }
        #expect(h.entries.count == ChatHistory.limit)
        #expect(h.entries.first?.kind == .user("10"))
    }

    @Test func stepsAreShortAndNeverShowTypedText() {
        #expect(StepSummary.describe("mcp__stardive__type", ["text": "hunter2"]) == "typed 7 chars")
        #expect(StepSummary.describe("mcp__stardive__click", ["x": 1, "y": 2, "count": 2]) == "double-clicked")
        #expect(StepSummary.describe("mcp__stardive__open_url", ["url": "https://www.amazon.com/s?k=x"]) == "opened www.amazon.com")
        #expect(StepSummary.describe("mcp__stardive__draw_shape", ["kind": "rect"]) == "drew rect")
        #expect(StepSummary.describe("mcp__stardive__say", ["text": "hi"]) == nil)
    }
}
