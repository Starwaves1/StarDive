import CoreGraphics
import Foundation
import Testing
@testable import StardiveCore

/// The review's failure stories, played through Stardive's decisions end to end.
struct ScenarioTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let p = CGPoint(x: 400, y: 300)

    @Test func formFillingStopsOnASpokenNoStop() {
        var c = Conductor()
        let r1 = c.heard("fill in the shipping form", at: t0)
        #expect(r1 == .startNew("fill in the shipping form"))
        c.toolStarted(at: t0 + 1)
        let r2 = c.heard("No, stop, stop!", at: t0 + 2)
        #expect(r2 == .stop)
        c.stopped(pointer: p, at: t0 + 2)
        #expect(!c.lifecycle.isActive)
        let r3 = c.heard("yes", at: t0 + 3)
        #expect(r3 == .bareAnswer)
    }

    @Test func answeringAStaleQuestionDoesNotStartABlindTask() {
        var c = Conductor(lifecycle: TaskLifecycle(replyWindow: 180))
        _ = c.heard("tidy up the chat", at: t0)
        _ = c.finished("Delete the full one?", pointer: p, at: t0 + 5)
        #expect(c.replies.current?.stay == .answered)
        let closed = c.expireIfQuiet(at: t0 + 245)
        #expect(closed)
        #expect(c.replies.current == nil)
        let r4 = c.heard("yes", at: t0 + 246)
        #expect(r4 == .bareAnswer)
        let r5 = c.heard("delete the full screenshot from the chat", at: t0 + 250)
        #expect(r5 == .startNew("delete the full screenshot from the chat"))
    }

    @Test func answeringALiveQuestionReachesTheSameTask() {
        var c = Conductor()
        _ = c.heard("tidy up the chat", at: t0)
        _ = c.finished("Delete the full one?", pointer: p, at: t0 + 5)
        let r6 = c.heard("yes", at: t0 + 20)
        #expect(r6 == .followUp("yes"))
        #expect(c.lifecycle.phase == .working)
    }

    @Test func passwordPageStopsByMouseAndWarnsAboutEsc() {
        var c = Conductor()
        _ = c.heard("log in to my bank", at: t0)
        c.secureInput(true, pointer: p, at: t0 + 3)
        #expect(c.replies.current?.bubble.text == Conductor.secureInputNotice)
        _ = c.physicalMouse(.down(p))
        let r7 = c.physicalMouse(.up(p))
        #expect(r7)
    }

    @Test func escTwiceStopsATaskOrClearsTheScreen() {
        var c = Conductor()
        _ = c.heard("open safari", at: t0)
        let r8 = c.escapeTwice(listening: false)
        #expect(r8 == .stop)
        c.stopped(pointer: p, at: t0 + 1)
        let r9 = c.escapeTwice(listening: false)
        #expect(r9 == .clearScreen)
        #expect(c.replies.current == nil)
        let r10 = c.escapeTwice(listening: true)
        #expect(r10 == .stop)
    }

    @Test func aFinishedTaskLeavesItsAnswerUntilHeLooksAway() {
        var c = Conductor()
        _ = c.heard("what's the weather", at: t0)
        _ = c.finished("Sunny, 21°.", pointer: p, at: t0 + 4)
        c.replies.expire(at: t0 + 600)
        #expect(c.replies.current?.bubble.text == "Sunny, 21°.")
        c.replies.pointerMoved(to: CGPoint(x: p.x, y: p.y + 120))
        #expect(c.replies.current == nil)
    }
}

struct StopRaceTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// The user speaks a follow-up, then presses Esc Esc while its screenshot is still being taken; the send then fails.
    @Test func aFollowUpFailingAfterAStopIsNotRestarted() {
        var c = Conductor()
        _ = c.heard("fill in the form", at: t0)
        let followUp = c.heard("use the work address", at: t0 + 1)
        #expect(followUp == .followUp("use the work address"))
        let epoch = c.lifecycle.epoch
        c.stopped(pointer: .zero, at: t0 + 1.1)
        #expect(!c.mayRetry(sentIn: epoch))
    }

    @Test func aFollowUpFailingOnADeadSessionIsRetried() {
        var c = Conductor()
        _ = c.heard("fill in the form", at: t0)
        _ = c.heard("use the work address", at: t0 + 1)
        #expect(c.mayRetry(sentIn: c.lifecycle.epoch))
    }
}

struct AnsweringNoTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func asking() -> Conductor {
        var c = Conductor()
        _ = c.heard("tidy the chat", at: t0)
        _ = c.finished("Keep the original?", pointer: .zero, at: t0 + 1)
        return c
    }

    @Test func noAnswersAWaitingQuestion() {
        var c = asking()
        let no = c.heard("No.", at: t0 + 2)
        #expect(no == .followUp("No."))
    }

    @Test func stopCancelAndNeverMindStillStop() {
        for phrase in ["stop", "cancel", "never mind"] {
            var c = asking()
            let said = c.heard(phrase, at: t0 + 2)
            #expect(said == .stop, "\(phrase)")
        }
    }

    @Test func noWithNoQuestionStillStops() {
        var c = Conductor()
        _ = c.heard("fill in the form", at: t0)
        let no = c.heard("no no", at: t0 + 1)
        #expect(no == .stop)
    }
}

struct SubtaskTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func aRunningSubtaskIgnoresHisClicksAndIsNeverStuck() {
        var c = Conductor()
        _ = c.heard("write up the meeting notes", at: t0)
        c.subtaskRunning = true
        _ = c.physicalMouse(.down(.zero))
        let click = c.physicalMouse(.up(.zero))
        #expect(!click)
        c.checkStall(pointer: .zero, at: t0 + 600)
        #expect(c.replies.current == nil)
        #expect(c.escapeTwice(listening: false) == .stop)

        c.subtaskRunning = false
        _ = c.physicalMouse(.down(.zero))
        let after = c.physicalMouse(.up(.zero))
        #expect(after)
    }
}
