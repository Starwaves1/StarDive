import Testing
@testable import StardiveCore

struct TranscriptTests {
    func play(_ results: [(String, Bool)]) -> String {
        var t = Transcript()
        for (text, ended) in results { t.receive(text, segmentEnded: ended) }
        return t.text
    }

    @Test func segmentsAfterPausesAreKeptInOrder() {
        let heard = play([
            ("Open", false), ("Open Safari", false), ("Open Safari and go to", false), ("Open Safari and go to Amazon.", true),
            ("Search", false), ("Search for a USB-C", false), ("Search for a USB-C charger.", true),
            ("Then add", false), ("Then add the cheapest one to the cart.", false),
        ])
        #expect(heard == "Open Safari and go to Amazon. Search for a USB-C charger. Then add the cheapest one to the cart.")
    }

    @Test func aRestartWithoutMetadataIsStillCaught() {
        let heard = play([
            ("Move Spotify", false), ("Move Spotify to the other monitor.", false),
            ("And make", false), ("And make it full screen.", false),
        ])
        #expect(heard == "Move Spotify to the other monitor. And make it full screen.")
    }

    @Test func revisionsWithinASegmentReplaceRatherThanRepeat() {
        let heard = play([("open safe", false), ("Open Safari", false), ("Open Safari, please.", false)])
        #expect(heard == "Open Safari, please.")
    }

    @Test func aCumulativeFinalReplacesTheSegments() {
        let heard = play([
            ("Open Safari.", true), ("Search for chargers.", false),
            ("Open Safari. Search for chargers.", true),
        ])
        #expect(heard == "Open Safari. Search for chargers.")
    }

    /// The review's garbled cases.
    @Test func aRevisedFirstWordReplacesTheStaleOne() {
        #expect(play([("open spot", false), ("opening spotify", false)]) == "opening spotify")
    }

    @Test func aFlaggedSegmentStartingWithTheSameWordIsKept() {
        #expect(play([("Open Safari.", true), ("open", false), ("open notes", false)]) == "Open Safari. open notes")
    }

    @Test func emptyResultsChangeNothing() {
        #expect(play([("Hello there.", true), ("", false), ("  ", true)]) == "Hello there.")
        #expect(play([]) == "")
    }
}
