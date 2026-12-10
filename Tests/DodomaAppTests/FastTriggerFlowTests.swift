import DodomaCore
import XCTest

@testable import DodomaAppKit

/// The fast trigger behind `fastBoundary`: a third of a second after the last
/// key, once a space has finished a word, acting only on an auto-apply, with
/// the verdict computed while the user typed — and the keystroke hold around
/// the edit it makes.
///
/// Keys go through `PipelineHarness.tapKey`, which stands where the tap does:
/// offered to the hold first, and reaching the screen model and the pipeline
/// only when not held.
final class FastTriggerFlowTests: XCTestCase {
    private var harness: PipelineHarness!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        harness = PipelineHarness()
        harness.connectScreen()
    }

    override func tearDown() {
        harness = nil
        super.tearDown()
    }

    /// Waits on the main thread, so that anything the pipeline sends there —
    /// the spelling ask, the learned-word card — still runs.
    private func wait(_ seconds: TimeInterval) {
        let done = expectation(description: "waited \(seconds)s")
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.fulfill() }
        wait(for: [done], timeout: seconds + 5)
        harness.drain()
    }

    /// Past the quiet period, the gate, the apply and its tail.
    private func waitOutFastTrigger() {
        wait(WordBoundary.quietPeriod + 0.35)
    }

    private func type(_ text: String, under layoutID: String = Fixtures.english) throws {
        harness.screen.select(layoutID)
        try harness.tapType(text)
        harness.drain()
    }

    // MARK: - When it fires

    func testWithTheFlagOffNothingIsArmedOrJudgedAhead() throws {
        harness.hold.setAvailable(true)
        try type("hgsghl ")

        XCTAssertFalse(harness.isFastTriggerArmed)
        XCTAssertFalse(harness.hasSpeculativeVerdict, "the detector is never run while typing")
        waitOutFastTrigger()
        XCTAssertTrue(harness.engine.applied.isEmpty, "a second is still the wait")

        harness.waitForTrigger(self)
        XCTAssertEqual(harness.engine.lastFix?.insertText, "السلام ")
        XCTAssertEqual(harness.latencySamples.last?.trigger, .idle)
    }

    func testAFinishedWrongLayoutWordIsFixedAfterTheQuietPeriod() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        XCTAssertTrue(harness.isFastTriggerArmed)

        waitOutFastTrigger()

        XCTAssertEqual(harness.engine.applied.count, 1)
        XCTAssertEqual(harness.engine.lastFix?.insertText, "السلام ")
        XCTAssertEqual(harness.screen.text, "السلام ")
        let sample = try XCTUnwrap(harness.latencySamples.last)
        XCTAssertEqual(sample.trigger, .boundary)
        XCTAssertEqual(sample.outcome, .applied)
        XCTAssertEqual(sample.strategy, .keystrokeBurst)
        let toEdit = try XCTUnwrap(sample.durations.originToEditStart)
        XCTAssertGreaterThanOrEqual(toEdit, WordBoundary.quietPeriod * 1000)
        XCTAssertLessThan(toEdit, WordBoundary.quietPeriod * 1000 + 250, "a third of a second, not one")
    }

    /// A finished word, the next one begun, and a pause inside it: the same
    /// buffer the idle evaluation would rewrite a second later — partial
    /// word and all — and the same edit.
    func testAPauseInsideTheNextWordFiresOnTheSameBufferTheIdlePassWould() throws {
        harness.enableFastBoundary()
        try type("hgsghl ug")
        XCTAssertTrue(harness.isFastTriggerArmed)

        waitOutFastTrigger()

        let fix = try XCTUnwrap(harness.engine.lastFix)
        XCTAssertEqual(fix.replacedText, "hgsghl ug")
        XCTAssertEqual(fix.insertText, "السلام عل")
        XCTAssertEqual(harness.screen.text, "السلام عل")
    }

    /// Before any space there is no finished word, and a pause there is the
    /// idle trigger's and the second look's, as it always was.
    func testAPauseInsideTheFirstWordArmsNothing() throws {
        harness.enableFastBoundary()
        try type("hgsghl")

        XCTAssertFalse(harness.isFastTriggerArmed)
        XCTAssertFalse(harness.hasSpeculativeVerdict)
        waitOutFastTrigger()
        XCTAssertTrue(harness.engine.applied.isEmpty)
        XCTAssertTrue(harness.isEvaluationArmed, "the idle trigger is still there")
    }

    /// Every typing key starts the quiet period over.
    func testEveryKeyRestartsTheQuietPeriod() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        wait(WordBoundary.quietPeriod * 0.6)
        try harness.tapType("u")
        wait(WordBoundary.quietPeriod * 0.6)
        XCTAssertTrue(harness.engine.applied.isEmpty, "1.2 quiet periods since the space, 0.6 since the key")

        waitOutFastTrigger()
        XCTAssertEqual(harness.engine.lastFix?.replacedText, "hgsghl u")
    }

    /// No hold, no fast path: at this pace the next keys would land in the
    /// burst.
    func testNothingIsArmedWhenTheTapCannotHold() throws {
        harness.settings.setFastBoundary(true)
        try type("hgsghl ")
        XCTAssertFalse(harness.isFastTriggerArmed)
    }

    // MARK: - Auto-apply only

    /// "lvpfh hgsghl " is a card, not a rewrite. The fast pass leaves no
    /// trace of having looked; the idle evaluation raises the card a second
    /// after the last key, exactly as with the flag off.
    func testASuggestionIsLeftToTheIdleEvaluation() throws {
        harness.enableFastBoundary()
        try type("lvpfh hgsghl ")

        waitOutFastTrigger()
        XCTAssertTrue(harness.engine.applied.isEmpty)
        XCTAssertTrue(harness.offers.isEmpty, "no card from the fast pass")
        XCTAssertTrue(harness.decisions.isEmpty, "nothing published either")
        XCTAssertTrue(harness.isEvaluationArmed, "the idle trigger survives the fast pass")

        harness.waitForTrigger(self)
        XCTAssertEqual(harness.offers.first?.insertText, "مدحبا السلام ")
        XCTAssertEqual(harness.decisions.count, 1)
    }

    /// Nothing for the fast pass to do, and the spell checker is not asked by
    /// it: only the idle evaluation asks, once.
    func testTheFastPassNeverAsksTheSpellChecker() throws {
        harness.enableFastBoundary()
        harness.spelling.misspell("wierd", guesses: ["weird"])
        try type("this is wierd ")

        waitOutFastTrigger()
        XCTAssertTrue(harness.spelling.questions.isEmpty)

        harness.waitForTrigger(self)
        wait(0.1)
        XCTAssertEqual(harness.spelling.questions, ["wierd"])
    }

    // MARK: - Learning

    /// Ten words, three pauses long enough for the fast pass: the vocabulary
    /// counts afterwards are the ones the flag-off run leaves.
    func testATenWordSentenceTeachesTheSameCountsEitherWay() throws {
        let sentence = [
            "kamailio ", "talks ", "to ", "freeswitch ", "over ", "sip ", "and ", "homer ",
            "captures ", "everything ",
        ]
        func run(fast: Bool) throws -> [String: Int] {
            let harness = PipelineHarness()
            harness.connectScreen()
            if fast { harness.enableFastBoundary() }
            for (index, word) in sentence.enumerated() {
                try harness.tapType(word)
                harness.drain()
                if index % 3 == 2 {
                    let paused = expectation(description: "pause")
                    DispatchQueue.global().asyncAfter(deadline: .now() + WordBoundary.quietPeriod + 0.1) {
                        paused.fulfill()
                    }
                    wait(for: [paused], timeout: 5)
                    harness.drain()
                }
            }
            harness.waitForTrigger(self)
            XCTAssertTrue(harness.engine.applied.isEmpty, "English typed under English")
            return Dictionary(
                uniqueKeysWithValues: harness.lexicon.pending(.english).map { ($0.word, $0.count) })
        }

        let off = try run(fast: false)
        let on = try run(fast: true)
        XCTAssertFalse(off.isEmpty, "precondition: the sentence teaches something")
        XCTAssertEqual(on, off)
    }

    // MARK: - The verdict computed while typing

    func testTheCachedVerdictIsUsedWhenNothingMoved() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        XCTAssertTrue(harness.hasSpeculativeVerdict)
        XCTAssertTrue(harness.speculativeVerdictIsCurrent)

        waitOutFastTrigger()

        XCTAssertEqual(harness.latencySamples.last?.verdict, .cached)
        XCTAssertNil(
            harness.latencySamples.last?.durations.detector, "no detector run at fire time")
        XCTAssertNotNil(harness.pipeline.latency.summary().speculation)
    }

    /// A key the buffer ignores still moves the input serial, and a verdict
    /// about one serial is not used at another.
    func testAnyInputDiscardsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        harness.send(.key(CapturedKey(keycode: 56, producedText: "")))

        XCTAssertFalse(harness.speculativeVerdictIsCurrent)
        waitOutFastTrigger()
        XCTAssertEqual(harness.latencySamples.last?.verdict, .computed)
        XCTAssertEqual(harness.engine.lastFix?.insertText, "السلام ", "recomputed, same answer")
    }

    func testAPolicyChangeDiscardsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        harness.settings.setPolicy(.suggestOnly, for: Fixtures.app)

        XCTAssertFalse(harness.speculativeVerdictIsCurrent)
        waitOutFastTrigger()
        XCTAssertTrue(harness.engine.applied.isEmpty, "suggestOnly never auto-applies")
        XCTAssertTrue(harness.offers.isEmpty, "and the fast pass never offers")
    }

    func testALayoutPairChangeDiscardsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        harness.setLayoutPair { (english: pair.arabic, arabic: pair.english) }

        XCTAssertFalse(harness.speculativeVerdictIsCurrent)
    }

    func testASettingThatFeedsTheDecisionDiscardsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        harness.settings.setAggressiveness(.conservative)
        XCTAssertFalse(harness.speculativeVerdictIsCurrent)

        try harness.tapType("u")
        harness.drain()
        XCTAssertTrue(harness.speculativeVerdictIsCurrent, "recomputed on the next key")
        harness.settings.setConfidentScore(0.99)
        XCTAssertFalse(harness.speculativeVerdictIsCurrent)
    }

    func testAVocabularyChangeDiscardsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        harness.lexicon.add("hgsghl", language: .english)
        XCTAssertFalse(harness.speculativeVerdictIsCurrent)
    }

    /// An app switch resets the buffer, and the verdict goes with it.
    func testAnAppSwitchDropsTheCachedVerdict() throws {
        harness.enableFastBoundary()
        try type("hgsghl ")
        harness.activate(Fixtures.otherApp)
        XCTAssertFalse(harness.hasSpeculativeVerdict)
        XCTAssertFalse(harness.isFastTriggerArmed)
    }

    /// Judging while typing touches nothing: no vocabulary, no published
    /// decision, no card, no refusal remembered.
    func testJudgingWhileTypingHasNoSideEffects() throws {
        harness.enableFastBoundary()
        try type("kamailio is ")
        XCTAssertTrue(harness.hasSpeculativeVerdict, "precondition: it was judged")

        XCTAssertTrue(harness.lexicon.pending(.english).isEmpty)
        XCTAssertTrue(harness.decisions.isEmpty)
        XCTAssertTrue(harness.offers.isEmpty)
        XCTAssertEqual(harness.hideCount, 0)
        XCTAssertEqual(harness.lexicon.revision, 0)
    }

    /// The cost the per-keystroke judgement adds, on the largest buffer the
    /// pipeline keeps. Printed so that the report can quote it.
    func testJudgingAFullBufferIsCheapEnough() throws {
        harness.enableFastBoundary()
        let text = String(String(repeating: "hgsghl ugdl ;dt ", count: 13).prefix(199))
        try type(text)
        XCTAssertGreaterThan(harness.buffer.keyCount, 150, "precondition: a long buffer")

        let speculation = try XCTUnwrap(harness.pipeline.latency.summary().speculation)
        print(
            "speculative detector pass, \(speculation.count) passes up to \(harness.buffer.keyCount) keys: "
                + "p50 \(speculation.p50) ms, p95 \(speculation.p95) ms, p99 \(speculation.p99) ms")
        XCTAssertLessThan(speculation.p99, 50, "debug build; the shipped build is faster")
    }

    // MARK: - The hold

    /// A key typed while the correction is written is held, comes back after
    /// it — under the layout the fix selected — and is buffered as typing.
    func testAKeyTypedDuringTheEditArrivesAfterItAndIsBuffered() throws {
        harness.enableFastBoundary()
        let harness = self.harness!
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let k = try XCTUnwrap(InverseKeymap.keys(for: "k", layout: pair.english, keyboardType: 0)?.first)
        harness.engine.duringApply = { harness.tapKey(keycode: k.keycode, flags: k.flags) }
        try type("hgsghl ")

        waitOutFastTrigger()
        wait(0.1)

        let arabicK = LayoutRenderer.render([k], layout: pair.arabic, capsMode: .asTyped)
        XCTAssertEqual(harness.screen.text, "السلام " + arabicK, "after the fix, not inside it")
        XCTAssertEqual(harness.buffer.text, arabicK, "and buffered rather than dropped")
        XCTAssertTrue(harness.hold.isIdle)
    }

    /// The flag-off picture the hold exists for: the same key lands inside
    /// the burst and the pipeline drops it.
    func testWithoutTheHoldAKeyTypedDuringTheEditLandsInsideIt() throws {
        let harness = self.harness!
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let k = try XCTUnwrap(InverseKeymap.keys(for: "k", layout: pair.english, keyboardType: 0)?.first)
        harness.engine.duringApply = { harness.tapKey(keycode: k.keycode, flags: k.flags) }
        try type("hgsghl ")

        harness.waitForTrigger(self)
        wait(0.2)

        XCTAssertNotEqual(harness.screen.text, "السلام k", "the burst ate it or overtook it")
        XCTAssertTrue(harness.buffer.text.isEmpty)
    }

    /// A failed apply lets go at once: nothing more is coming, and the held
    /// keys are the user's.
    func testAFailedApplyReleasesTheHeldKeysAtOnce() throws {
        harness.enableFastBoundary()
        let harness = self.harness!
        harness.engine.result = .failure(
            FixFailure(error: .modifierHeld, progress: FixProgress()))
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let k = try XCTUnwrap(InverseKeymap.keys(for: "k", layout: pair.english, keyboardType: 0)?.first)
        harness.engine.duringApply = { harness.tapKey(keycode: k.keycode, flags: k.flags) }
        try type("hgsghl ")

        waitOutFastTrigger()

        XCTAssertEqual(harness.screen.text, "hgsghl k", "nothing lost, nothing reordered")
        XCTAssertTrue(harness.hold.isIdle)
    }
}
