import XCTest

@testable import DodomaCore

/// What counts as a completed word for the boundary pass, read through a real
/// session so the reset policy's verdict on each key is the one the pipeline
/// would see.
final class WordBoundaryTests: XCTestCase {
    private var session: TypingSession!
    private var clock: TimeInterval = 100

    override func setUp() {
        super.setUp()
        session = TypingSession(frontmostBundleID: "com.apple.TextEdit")
    }

    /// Types `text` one key at a time and returns, per key, whether it was a
    /// boundary.
    private func boundaries(
        _ text: String, keycode: (Character) -> UInt16 = { _ in 0 }, flags: KeyFlags = [],
        gap: TimeInterval = 0.1
    ) -> [Bool] {
        text.map { character in
            clock += gap
            let key = CapturedKey(
                keycode: character == " " ? Keycode.space : keycode(character), flags: flags,
                producedText: String(character), timestamp: clock)
            let previous = session.lastKeyText
            let outcome = session.handle(.key(key))
            return WordBoundary.completesToken(
                key, action: outcome.action, previousText: previous,
                performedReset: outcome.performedReset)
        }
    }

    func testTheQuietPeriodIsTheOwnersValueAndShorterThanTheIdleTrigger() {
        XCTAssertEqual(WordBoundary.quietPeriod, 0.300)
        XCTAssertLessThan(WordBoundary.quietPeriod, TypingSession.triggerDelay)
    }

    func testASpaceAfterALetterIsABoundary() {
        XCTAssertEqual(boundaries("hi "), [false, false, true])
    }

    func testAnArabicWordIsFinishedTheSameWay() {
        XCTAssertEqual(boundaries("هلا "), [false, false, false, true])
    }

    /// Option-space types a no-break space, which the segmenter already counts
    /// as finishing a token.
    func testANoBreakSpaceIsABoundary() {
        XCTAssertEqual(boundaries("hi\u{00A0}"), [false, false, true])
    }

    func testRepeatedSpacesAreOneBoundary() {
        XCTAssertEqual(boundaries("hi   x "), [false, false, true, false, false, false, true])
    }

    func testALeadingSpaceFinishesNothing() {
        XCTAssertEqual(boundaries(" hi"), [false, false, false])
    }

    /// Punctuation inside a URL, a path or an identifier finishes nothing.
    func testPunctuationIsNotABoundary() {
        XCTAssertEqual(boundaries("a.b/c:d,e;"), Array(repeating: false, count: 10))
    }

    /// Tab and Return clear the buffer, so there is nothing left to look at.
    func testTabAndReturnAreNotBoundaries() {
        _ = boundaries("hi")
        for keycode in [Keycode.tab, Keycode.returnKey] {
            clock += 0.1
            let key = CapturedKey(keycode: keycode, producedText: "\t", timestamp: clock)
            let previous = session.lastKeyText
            let outcome = session.handle(.key(key))
            XCTAssertFalse(
                WordBoundary.completesToken(
                    key, action: outcome.action, previousText: previous,
                    performedReset: outcome.performedReset))
        }
    }

    /// ⌘-space and friends are chords, which reset rather than append.
    func testAChordedSpaceIsNotABoundary() {
        _ = boundaries("hi")
        XCTAssertEqual(boundaries(" ", flags: .command), [false])
    }

    /// The space after a long silence lands on a buffer the idle timeout has
    /// just emptied: the word it would have finished is gone.
    func testASpaceAfterTheIdleTimeoutIsNotABoundary() {
        _ = boundaries("hi")
        XCTAssertEqual(boundaries(" ", gap: BufferResetPolicy.idleTimeout + 1), [false])
    }

    func testABackspaceIsNotABoundary() {
        _ = boundaries("hi")
        clock += 0.1
        let key = CapturedKey(keycode: Keycode.delete, producedText: "", timestamp: clock)
        let previous = session.lastKeyText
        let outcome = session.handle(.key(key))
        XCTAssertFalse(
            WordBoundary.completesToken(
                key, action: outcome.action, previousText: previous,
                performedReset: outcome.performedReset))
    }
}
