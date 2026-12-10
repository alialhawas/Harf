import XCTest

@testable import DodomaCore

/// `WholeSwap`, every branch of it, against a scripted element.
final class WholeSwapTests: XCTestCase {
    /// A text element whose every answer can be dictated. The text and the
    /// selection are modelled, so a write that lands really does change what
    /// the next read returns.
    final class ScriptedSurface: TextSurface {
        enum Call: Equatable {
            case security, selectedRange, string(TextSpan), settable(TextSurfaceAttribute)
            case setRange(TextSpan), setText(String)
        }

        var units: [UInt16]
        var selection: TextSpan?
        var security: SecureFieldState {
            calls.append(.security)
            return securityAnswer
        }
        var securityAnswer: SecureFieldState = .notSecure
        var unreadable = false
        var settable: Set<TextSurfaceAttribute> = [.selectedRange, .selectedText]
        /// Answers for `setSelectedRange`, in order; once used up, true.
        var rangeWrites: [Bool] = []
        /// What the app selects, once, when asked to select a span.
        var selectionAfterSet: TextSpan?
        var textWriteLands = true
        var textWriteAnswer = true
        /// The app leaves what it inserted selected.
        var leavesInsertionSelected = false
        /// Overrides the read-back of the selection after the text write.
        var selectionAfterWrite: TextSpan??
        /// Runs after a successful selection of the span: the user's input
        /// arriving between the two writes.
        var afterSelect: (() -> Void)?
        /// Putting the caret back changes the text inside the span.
        var restoreChangesText = false
        private(set) var calls: [Call] = []
        private var wroteText = false

        init(_ text: String, caret: Int? = nil) {
            units = Array(text.utf16)
            selection = .caret(at: caret ?? units.count)
        }

        var text: String { String(decoding: units, as: UTF16.self) }
        var writes: [String] {
            calls.compactMap { if case .setText(let text) = $0 { return text } else { return nil } }
        }

        func selectedRange() -> TextSpan? {
            calls.append(.selectedRange)
            if wroteText, let selectionAfterWrite { return selectionAfterWrite }
            return selection
        }

        func string(in span: TextSpan) -> String? {
            calls.append(.string(span))
            guard !unreadable, span.location >= 0, span.end <= units.count else { return nil }
            return String(decoding: units[span.location..<span.end], as: UTF16.self)
        }

        func isSettable(_ attribute: TextSurfaceAttribute) -> Bool {
            calls.append(.settable(attribute))
            return settable.contains(attribute)
        }

        func setSelectedRange(_ span: TextSpan) -> Bool {
            calls.append(.setRange(span))
            let answer = rangeWrites.isEmpty ? true : rangeWrites.removeFirst()
            guard answer else { return false }
            if wroteText { selectionAfterWrite = nil }
            if !span.isCaret, let override = selectionAfterSet {
                selection = override
                selectionAfterSet = nil
            } else {
                selection = span
            }
            if span.isCaret, restoreChangesText { units[0] = Array("H".utf16)[0] }
            if !span.isCaret { afterSelect?() }
            return true
        }

        func setSelectedText(_ text: String) -> Bool {
            calls.append(.setText(text))
            wroteText = true
            guard textWriteLands, let target = selection else { return textWriteAnswer }
            let inserted = Array(text.utf16)
            units.replaceSubrange(target.location..<target.end, with: inserted)
            selection =
                leavesInsertionSelected
                ? TextSpan(location: target.location, length: inserted.count)
                : .caret(at: target.location + inserted.count)
            return textWriteAnswer
        }
    }

    private var stale = false
    private var expired = false
    private var steps: [WholeSwap.Step] = []

    private func run(_ surface: ScriptedSurface, replacing: String, with insert: String)
        -> WholeSwap.Outcome
    {
        WholeSwap.run(
            replacing: replacing, with: insert, on: surface,
            isStale: { self.stale }, deadlineExpired: { self.expired },
            step: { self.steps.append($0) })
    }

    // MARK: - UTF-16 arithmetic

    func testTheSpanIsMeasuredInUTF16BehindTheCaret() {
        XCTAssertEqual(
            WholeSwap.span(behindCaret: 19, replacing: "hgsghl "), TextSpan(location: 12, length: 7))
        // Arabic letters are one unit each, like ASCII.
        XCTAssertEqual(
            WholeSwap.span(behindCaret: 10, replacing: "السلام"), TextSpan(location: 4, length: 6))
        // An emoji outside the BMP is two units and one cluster.
        XCTAssertEqual("😀".count, 1)
        XCTAssertEqual(
            WholeSwap.span(behindCaret: 5, replacing: "a😀"), TextSpan(location: 2, length: 3))
        // A combining mark is its own unit, inside one cluster.
        let accented = "e\u{0301}"
        XCTAssertEqual(accented.count, 1)
        XCTAssertEqual(
            WholeSwap.span(behindCaret: 2, replacing: accented), TextSpan(location: 0, length: 2))
        // Arabic with a haraka: two clusters, three units.
        XCTAssertEqual(
            WholeSwap.span(behindCaret: 3, replacing: "بَب"), TextSpan(location: 0, length: 3))
    }

    func testNoSpanWhenTheCaretIsNotFarEnoughIn() {
        XCTAssertNil(WholeSwap.span(behindCaret: 2, replacing: "abc"))
        XCTAssertNil(WholeSwap.span(behindCaret: -1, replacing: "a"))
        XCTAssertNil(WholeSwap.span(behindCaret: 4, replacing: ""))
        XCTAssertEqual(WholeSwap.span(behindCaret: 3, replacing: "abc"), TextSpan(location: 0, length: 3))
    }

    func testTheCaretEndsAfterTheInsertionInUTF16() {
        XCTAssertEqual(WholeSwap.caretAfter(inserting: "السلام ", at: 12), .caret(at: 19))
        XCTAssertEqual(WholeSwap.caretAfter(inserting: "😀👍🏽", at: 0), .caret(at: 6))
        XCTAssertEqual(WholeSwap.caretAfter(inserting: "e\u{0301}", at: 3), .caret(at: 5))
    }

    // MARK: - (a) preconditions

    func testASwapReplacesTheSpanAndLeavesTheCaretAfterIt() {
        let surface = ScriptedSurface("please send hgsghl ")
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .applied(collapsed: false))
        XCTAssertEqual(surface.text, "please send السلام ")
        XCTAssertEqual(surface.selection, .caret(at: 19))
        XCTAssertEqual(surface.writes, ["السلام "])
        XCTAssertEqual(steps, [.checked, .written])
    }

    func testEmojiAndMarksAroundTheSpanAreLeftExactlyAlone() {
        let surface = ScriptedSurface("😀 e\u{0301} hgsghl")
        XCTAssertEqual(run(surface, replacing: "hgsghl", with: "السلام"), .applied(collapsed: false))
        XCTAssertEqual(surface.text, "😀 e\u{0301} السلام")
    }

    func testAnInsertionLongerInUTF16IsVerifiedOverItsOwnLength() {
        let surface = ScriptedSurface("ok :)")
        XCTAssertEqual(run(surface, replacing: ":)", with: "😀👍🏽"), .applied(collapsed: false))
        XCTAssertEqual(surface.text, "ok 😀👍🏽")
        XCTAssertEqual(surface.selection, .caret(at: 9))
    }

    func testASwapInTheMiddleOfTheTextCountsFromTheCaret() {
        let surface = ScriptedSurface("hgsghl and more", caret: 6)
        XCTAssertEqual(run(surface, replacing: "hgsghl", with: "السلام"), .applied(collapsed: false))
        XCTAssertEqual(surface.text, "السلام and more")
    }

    func testAPasswordFieldIsRefusedBeforeAnythingIsRead() {
        let surface = ScriptedSurface("hgsghl ")
        surface.securityAnswer = .secure
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .refusedSecure)
        XCTAssertEqual(surface.calls, [.security])
    }

    func testAnElementThatWillNotSayIfItIsSecureFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.securityAnswer = .unknown
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.securityUnknown))
        XCTAssertEqual(surface.calls, [.security])
    }

    func testNoCaretFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selection = nil
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.noCaret))
        XCTAssertTrue(surface.writes.isEmpty)
    }

    func testASelectionFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selection = TextSpan(location: 0, length: 3)
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.selectionPresent))
    }

    func testACaretTooCloseToTheStartFallsBack() {
        let surface = ScriptedSurface("ghl ")
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.spanOutOfRange))
    }

    func testUnreadableTextFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.unreadable = true
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.textUnreadable))
    }

    func testDifferentTextBehindTheCaretFallsBack() {
        let surface = ScriptedSurface("hgsghL ")
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.textMismatch))
    }

    /// The comparison is over UTF-16 with no normalisation: a precomposed
    /// letter on screen is not the decomposed one the fix names.
    func testCanonicallyEquivalentTextIsStillAMismatch() {
        let surface = ScriptedSurface("caf\u{00E9}")
        XCTAssertEqual(run(surface, replacing: "fe\u{0301}", with: "x"), .fellBack(.textMismatch))
    }

    func testARangeThatCannotBeSetFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.settable = [.selectedText]
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.rangeNotSettable))
        XCTAssertFalse(surface.calls.contains { if case .setRange = $0 { return true } else { return false } })
    }

    func testTextThatCannotBeSetFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.settable = [.selectedRange]
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.textNotSettable))
    }

    func testInputSinceTheVerificationAbandonsBeforeAnythingIsTouched() {
        let surface = ScriptedSurface("hgsghl ")
        stale = true
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .abandonedStale)
        XCTAssertEqual(surface.selection, .caret(at: 7))
        XCTAssertTrue(steps.isEmpty)
    }

    func testChecksPastTheDeadlineFallBackRatherThanWriteLate() {
        let surface = ScriptedSurface("hgsghl ")
        expired = true
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.deadline))
        XCTAssertEqual(surface.text, "hgsghl ")
        XCTAssertTrue(steps.isEmpty)
    }

    // MARK: - (b) selecting the span

    func testASelectionThatWouldNotSetPutsTheCaretBackAndFallsBack() {
        let surface = ScriptedSurface("hgsghl ")
        surface.rangeWrites = [false]
        XCTAssertEqual(
            run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.selectionNotConfirmed))
        XCTAssertEqual(surface.selection, .caret(at: 7))
        XCTAssertTrue(surface.writes.isEmpty)
        XCTAssertEqual(steps, [.checked])
    }

    func testASelectionThatReadsBackDifferentlyFallsBackOnceTheCaretIsConfirmed() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selectionAfterSet = TextSpan(location: 1, length: 6)
        XCTAssertEqual(
            run(surface, replacing: "hgsghl ", with: "السلام "), .fellBack(.selectionNotConfirmed))
        XCTAssertEqual(surface.selection, .caret(at: 7))
        XCTAssertTrue(surface.writes.isEmpty)
    }

    func testACaretThatCannotBeConfirmedBackStopsEverything() {
        let surface = ScriptedSurface("hgsghl ")
        surface.rangeWrites = [true, false]
        surface.selectionAfterSet = TextSpan(location: 1, length: 6)
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .caretNotRestored)
        XCTAssertTrue(surface.writes.isEmpty)
    }

    func testTextThatChangedWhileTheCaretWasAwayStopsEverything() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selectionAfterSet = TextSpan(location: 1, length: 6)
        surface.restoreChangesText = true
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .caretNotRestored)
        XCTAssertTrue(surface.writes.isEmpty)
    }

    func testInputBetweenTheSelectionAndTheWriteUndoesTheSelection() {
        let surface = ScriptedSurface("hgsghl ")
        surface.afterSelect = { self.stale = true }
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .abandonedStale)
        XCTAssertEqual(surface.selection, .caret(at: 7))
        XCTAssertTrue(surface.writes.isEmpty)
    }

    // MARK: - (c) and (d) the write and its verification

    func testAReplacementLeftSelectedIsCollapsedToItsEnd() {
        let surface = ScriptedSurface("x hgsghl ")
        surface.leavesInsertionSelected = true
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .applied(collapsed: true))
        XCTAssertEqual(surface.selection, .caret(at: 9))
    }

    func testACollapseThatDoesNotTakeIsUnverified() {
        let surface = ScriptedSurface("hgsghl ")
        surface.leavesInsertionSelected = true
        surface.rangeWrites = [true, false]
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .unverified)
        XCTAssertEqual(surface.writes.count, 1)
    }

    func testAWriteThatDidNotLandIsUnverifiedAndNotRetried() {
        let surface = ScriptedSurface("hgsghl ")
        surface.textWriteLands = false
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .unverified)
        XCTAssertEqual(surface.writes, ["السلام "], "written once, never again")
        XCTAssertEqual(steps, [.checked, .written])
        let afterWrite = surface.calls.drop { $0 != .setText("السلام ") }.dropFirst()
        XCTAssertFalse(
            afterWrite.contains {
                if case .setText = $0 { return true }
                if case .setRange(let span) = $0 { return !span.isCaret }
                return false
            }, "no retry and no compensating edit")
    }

    func testAWriteTheElementRefusedIsStillOnlyVerified() {
        let surface = ScriptedSurface("hgsghl ")
        surface.textWriteAnswer = false
        // The element said no and changed the text anyway: the answer is
        // never trusted, only the read-back is.
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .applied(collapsed: false))
        let second = ScriptedSurface("hgsghl ")
        second.textWriteLands = false
        second.textWriteAnswer = false
        XCTAssertEqual(run(second, replacing: "hgsghl ", with: "السلام "), .unverified)
    }

    func testACaretSomewhereElseAfterTheWriteIsUnverified() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selectionAfterWrite = .some(.caret(at: 2))
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .unverified)
    }

    func testAnUnreadableSelectionAfterTheWriteIsUnverified() {
        let surface = ScriptedSurface("hgsghl ")
        surface.selectionAfterWrite = .some(nil)
        XCTAssertEqual(run(surface, replacing: "hgsghl ", with: "السلام "), .unverified)
    }

    // MARK: - The pure decisions

    func testVerification() {
        XCTAssertEqual(
            WholeSwap.verify(written: "ab", selection: .caret(at: 5), start: 3, insertText: "ab"),
            .verified)
        XCTAssertEqual(
            WholeSwap.verify(
                written: "ab", selection: TextSpan(location: 3, length: 2), start: 3, insertText: "ab"),
            .collapse(to: .caret(at: 5)))
        XCTAssertEqual(
            WholeSwap.verify(written: "aB", selection: .caret(at: 5), start: 3, insertText: "ab"),
            .unverified)
        XCTAssertEqual(
            WholeSwap.verify(written: nil, selection: .caret(at: 5), start: 3, insertText: "ab"),
            .unverified)
        XCTAssertEqual(
            WholeSwap.verify(
                written: "ab", selection: TextSpan(location: 0, length: 5), start: 3, insertText: "ab"),
            .unverified)
    }

    func testRestorationNeedsTheCaretAndTheTextBoth() {
        let caret = TextSpan.caret(at: 7)
        XCTAssertTrue(
            WholeSwap.restored(readBack: caret, textBehind: "hgsghl ", caret: caret, replacedText: "hgsghl "))
        XCTAssertFalse(
            WholeSwap.restored(readBack: .caret(at: 6), textBehind: "hgsghl ", caret: caret, replacedText: "hgsghl "))
        XCTAssertFalse(
            WholeSwap.restored(readBack: caret, textBehind: nil, caret: caret, replacedText: "hgsghl "))
        XCTAssertFalse(
            WholeSwap.restored(readBack: nil, textBehind: "hgsghl ", caret: caret, replacedText: "hgsghl "))
        XCTAssertFalse(
            WholeSwap.restored(readBack: caret, textBehind: "hgsghL ", caret: caret, replacedText: "hgsghl "))
    }

    func testWhichFallbacksMeanTheAppCannotDoIt() {
        let unsupported: Set<WholeSwap.Fallback> = [
            .focusChanged, .securityUnknown, .noCaret, .textUnreadable, .rangeNotSettable,
            .textNotSettable, .selectionNotConfirmed,
        ]
        let all: [WholeSwap.Fallback] = [
            .noElement, .focusChanged, .securityUnknown, .noCaret, .selectionPresent, .spanOutOfRange,
            .textUnreadable, .textMismatch, .rangeNotSettable, .textNotSettable, .deadline,
            .selectionNotConfirmed,
        ]
        for fallback in all {
            XCTAssertEqual(fallback.meansUnsupported, unsupported.contains(fallback), fallback.rawValue)
        }
    }

    // MARK: - Memory

    func testTheMemoryLearnsPerAppAndNeverForgetsUnsafe() {
        let memory = WholeSwapMemory()
        XCTAssertTrue(memory.mayTry("a"))
        XCTAssertFalse(memory.mayTry(nil), "no app, no swap")

        memory.note(.fellBack(.textMismatch), for: "a")
        memory.note(.applied(collapsed: false), for: "a")
        memory.note(.abandonedStale, for: "a")
        XCTAssertEqual(memory.verdict(for: "a"), .untried, "a passing moment teaches nothing")

        memory.note(.fellBack(.rangeNotSettable), for: "a")
        XCTAssertEqual(memory.verdict(for: "a"), .unsupported)
        XCTAssertFalse(memory.mayTry("a"))
        XCTAssertTrue(memory.mayTry("b"), "per app")

        memory.note(.unverified, for: "b")
        XCTAssertEqual(memory.verdict(for: "b"), .unsafe)
        memory.note(.fellBack(.rangeNotSettable), for: "b")
        XCTAssertEqual(memory.verdict(for: "b"), .unsafe, "never downgraded")

        memory.note(.caretNotRestored, for: "c")
        XCTAssertEqual(memory.verdict(for: "c"), .unsafe)
    }
}
