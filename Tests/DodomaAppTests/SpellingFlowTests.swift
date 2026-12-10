import DodomaCore
import XCTest

@testable import DodomaAppKit

/// A misspelt word, from the keystrokes to the card, the accept and the undo.
///
/// The decision itself is pure and covered in `SpellingDecisionTests`. What is
/// covered here is the wiring that only exists once the pipeline runs: that the
/// spell checker is asked only when the layout detector found nothing, that its
/// answer is dropped when the user typed in the meantime, that the card goes
/// through the same gate, accept and undo as every other fix — and that none of
/// it touches the keyboard layout.
///
/// The keys are typed through the committed English layout fixture and the
/// spell checker is `FakeSpelling`, so nothing here depends on the input
/// sources or the dictionaries of the machine running the suite.
final class SpellingFlowTests: XCTestCase {
    private var harness: PipelineHarness!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        harness = PipelineHarness()
        harness.spelling.misspell("wierd", guesses: ["weird", "wired"])
    }

    override func tearDown() {
        harness = nil
        super.tearDown()
    }

    // MARK: - The card

    func testAMisspeltWordIsOfferedItsCorrection() throws {
        try assertTheLayoutDetectorFindsNothingIn("this is wierd ")

        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)

        XCTAssertEqual(harness.spelling.questions, ["wierd"])
        let offer = try XCTUnwrap(harness.offers.last)
        XCTAssertEqual(offer.kind, .spelling)
        XCTAssertEqual(offer.replacedText, "wierd ")
        XCTAssertEqual(offer.insertText, "weird ")
        XCTAssertEqual(offer.deleteCount, 6)
        XCTAssertEqual(offer.targetLayoutID, Fixtures.english)
        XCTAssertEqual(offer.sourceLayoutID, Fixtures.english)
        XCTAssertEqual(harness.lastDecision?.verdict, "suggest")
        XCTAssertEqual(harness.lastDecision?.reason, "spelling")
        XCTAssertTrue(harness.applied.isEmpty, "a spelling correction is never applied unasked")
    }

    func testNothingIsAskedOrOfferedWithTheSettingOff() throws {
        harness.settings.setSpellingSuggestions(false)

        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)

        XCTAssertTrue(harness.spelling.questions.isEmpty)
        XCTAssertTrue(harness.offers.isEmpty)
        XCTAssertEqual(harness.lastDecision?.verdict, "ignore")
    }

    /// A wrong-layout run is the layout detector's, and it always wins: the
    /// spell checker is not even asked.
    func testALayoutCandidateIsNeverAskedAboutSpelling() throws {
        harness.spelling.misspell("hgsghl", guesses: ["hgsghk"])
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        XCTAssertNotNil(
            Detector(englishLayout: pair.english, arabicLayout: pair.arabic)
                .detect(text: "hgsghl ", typedLanguage: .english)?.region,
            "precondition: the layout detector has a candidate")

        try typeUnderEnglish("hgsghl ")
        harness.waitForTrigger(self)

        XCTAssertTrue(harness.spelling.questions.isEmpty)
        XCTAssertFalse(harness.offers.contains { $0.kind == .spelling })
    }

    /// Per-app policy applies to spelling exactly as it does to everything
    /// else: an app set to Off captures nothing, so there is nothing to ask.
    func testAnAppSetToOffIsNeverAsked() throws {
        harness = PipelineHarness(bundleID: "com.1password.1password")
        harness.spelling.misspell("wierd", guesses: ["weird"])

        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)

        XCTAssertTrue(harness.spelling.questions.isEmpty)
        XCTAssertTrue(harness.offers.isEmpty)
    }

    // MARK: - Staleness

    /// The answer is about the last word in front of the caret. A keystroke
    /// between the question and the answer means it no longer is, and a card
    /// for it would be measured from the wrong place.
    func testAnAnswerArrivingAfterMoreTypingIsDropped() throws {
        harness.spelling.beforeAnswering = { [weak harness = self.harness] in
            harness?.type("x", keycode: 7)
        }

        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)

        XCTAssertEqual(harness.spelling.questions, ["wierd"], "precondition: it was asked")
        XCTAssertTrue(harness.offers.isEmpty)
        XCTAssertTrue(
            harness.isEvaluationArmed,
            "the keystroke's own trigger was swallowed while the question was open; "
                + "the abandon has to re-arm it")

        harness.spelling.beforeAnswering = nil
        harness.waitForTrigger(self)
        XCTAssertTrue(harness.offers.isEmpty, "the word is no longer the last thing typed")
    }

    // MARK: - Learning

    /// A word offered a correction is not a sighting of this person's
    /// vocabulary. Ten of them would teach the typo, and the spelling check
    /// would never flag it again. A word the checker accepts is still counted.
    func testTheFlaggedWordIsNotCountedAndTheRestAre() throws {
        try assertTheLayoutDetectorFindsNothingIn("kamailio wierd ")

        try typeUnderEnglish("kamailio wierd ")
        harness.waitForTrigger(self)

        XCTAssertEqual(harness.offers.last?.replacedText, "wierd ", "precondition: it was flagged")
        let pending = harness.lexicon.pending(.english)
        XCTAssertNil(pending.first { $0.word == "wierd" })
        XCTAssertEqual(pending.first { $0.word == "kamailio" }?.count, 1)
    }

    /// The control: with no correction on offer, the same word is counted.
    func testAWordWithNoCorrectionOnOfferIsStillCounted() throws {
        harness.spelling.misspell("wierd", guesses: [])

        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)

        XCTAssertTrue(harness.offers.isEmpty)
        XCTAssertEqual(harness.lexicon.pending(.english).first { $0.word == "wierd" }?.count, 1)
    }

    // MARK: - Accept, undo, dismiss

    func testAcceptingAppliesTheCorrectionWithoutSwitchingTheLayout() throws {
        try offerTheCorrection()
        harness.oracle.answer(caret: .value("this is wierd "))

        harness.send(.suggestionAccept)

        let fix = try XCTUnwrap(harness.engine.lastFix)
        XCTAssertEqual(fix.kind, .spelling)
        XCTAssertEqual(fix.insertText, "weird ")
        XCTAssertEqual(fix.targetLayoutID, fix.sourceLayoutID)
        XCTAssertEqual(harness.applied.count, 1)
        XCTAssertTrue(harness.layoutSwitches.isEmpty)
        XCTAssertEqual(harness.pipeline.undoableFix()?.fix, fix)
    }

    func testUndoPutsTheWordBackAndIsNotOfferedAgain() throws {
        try offerTheCorrection()
        harness.oracle.answer(caret: .value("this is wierd "))
        harness.send(.suggestionAccept)
        harness.waitForApplyTail(self)
        harness.oracle.answer(caret: .value("this is weird "))

        harness.undo()

        let inverse = try XCTUnwrap(harness.engine.lastFix)
        XCTAssertEqual(harness.engine.applied.count, 2)
        XCTAssertEqual(inverse.kind, .spelling)
        XCTAssertEqual(inverse.replacedText, "weird ")
        XCTAssertEqual(inverse.insertText, "wierd ")
        XCTAssertEqual(inverse.targetLayoutID, Fixtures.english)
        XCTAssertEqual(harness.undoAppliedCount, 1)
        XCTAssertTrue(harness.layoutSwitches.isEmpty)

        // The same word typed again a moment later is the user insisting.
        harness.waitForApplyTail(self)
        try assertTheLayoutDetectorFindsNothingIn("so wierd ")
        try typeUnderEnglish("so wierd ")
        harness.waitForTrigger(self)

        XCTAssertEqual(harness.offers.count, 1, "not offered again")
        XCTAssertEqual(harness.spelling.questions, ["wierd"], "not even asked again")
    }

    /// The buffer survives a dismissal — the text is still on screen — so
    /// without the refusal being remembered the next pause would raise the
    /// same card again.
    func testADismissedCorrectionIsNotOfferedAgain() throws {
        try offerTheCorrection()

        harness.send(.suggestionDismiss)
        try assertTheLayoutDetectorFindsNothingIn("this is wierd so wierd ")
        try typeUnderEnglish("so wierd ")
        harness.waitForTrigger(self)

        XCTAssertEqual(harness.offers.count, 1)
        XCTAssertEqual(harness.spelling.questions, ["wierd"])
    }

    // MARK: - Helpers

    private func offerTheCorrection() throws {
        try typeUnderEnglish("this is wierd ")
        harness.waitForTrigger(self)
        XCTAssertEqual(harness.offers.count, 1, "precondition: the card is up")
    }

    /// The spelling check only runs where the layout detector found no
    /// candidate region, so every test text has to be one it leaves alone.
    /// Checked against the same fixture layouts the harness types through.
    private func assertTheLayoutDetectorFindsNothingIn(_ text: String) throws {
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let detection = try XCTUnwrap(
            Detector(englishLayout: pair.english, arabicLayout: pair.arabic)
                .detect(text: text, typedLanguage: .english))
        XCTAssertNil(detection.region, "precondition: the layout detector leaves \(text) alone")
    }

    /// Replays `text` as the English layout would produce it, one keystroke at
    /// a time, with real timestamps: the trigger reads the clock.
    private func typeUnderEnglish(_ text: String) throws {
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let keys = try XCTUnwrap(InverseKeymap.keys(for: text, layout: pair.english))
        for key in keys {
            harness.send(
                .key(
                    CapturedKey(
                        keycode: key.keycode, flags: key.flags, producedText: key.producedText,
                        keyboardType: key.keyboardType,
                        timestamp: Date().timeIntervalSinceReferenceDate)))
        }
    }
}
