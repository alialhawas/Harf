import DodomaCore
import XCTest

@testable import DodomaAppKit

/// What a user who never opens Settings gets: the fast correction and the
/// one-step replacement both on, the keystroke hold available, and the real
/// injector writing into a scripted screen. Every suite written against the
/// one-second trigger and the burst runs pinned to `.legacy`; this one is the
/// shipped configuration end to end.
final class DefaultConfigurationFlowTests: XCTestCase {
    private var harness: PipelineHarness!
    private var machine: ScreenMachine!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        try XCTSkipIf(
            CGEventSource(stateID: .combinedSessionState) == nil,
            "this environment cannot make an event source, so there is no sequence to run")
        harness = PipelineHarness(realInjector: true, configuration: .shipped)
        machine = try XCTUnwrap(harness.machine)
        harness.connectScreen()
        harness.screen.reset()
    }

    override func tearDown() {
        machine = nil
        harness = nil
        super.tearDown()
    }

    private var appliedSample: LatencySample? {
        harness.latencySamples.first { $0.outcome == .applied }
    }

    func testTheShippedSettingsAreBothOn() {
        XCTAssertTrue(harness.settings.fastBoundary)
        XCTAssertTrue(harness.settings.wholeSwap)
        XCTAssertTrue(harness.hold.isAvailable)
    }

    // MARK: - Automatic fixes

    func testAFinishedWordIsSwappedAThirdOfASecondLater() throws {
        try harness.tapType("hgsghl ")
        harness.settle(0.7)

        XCTAssertEqual(harness.screen.text, "السلام ", "before the one-second trigger could fire")
        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(machine.surface.writes, 1)
        XCTAssertEqual(harness.screen.layoutID, Fixtures.arabic)
        let sample = try XCTUnwrap(appliedSample)
        XCTAssertEqual(sample.trigger, .boundary)
        XCTAssertEqual(sample.strategy, .wholeSwap)
        XCTAssertFalse(sample.fellBack)
    }

    func testAnElementThatCannotSwapGetsTheBurstAtTheSameMoment() throws {
        machine.surface.rangeSettable = false
        try harness.tapType("hgsghl ")
        harness.settle(0.7)

        XCTAssertEqual(harness.screen.text, "السلام ")
        XCTAssertEqual(machine.surface.writes, 0)
        XCTAssertEqual(machine.backspaces, 7)
        let sample = try XCTUnwrap(appliedSample)
        XCTAssertEqual(sample.trigger, .boundary)
        XCTAssertEqual(sample.strategy, .keystrokeBurst)
        XCTAssertTrue(sample.fellBack)
    }

    func testUndoAfterASwapPutsTheTextAndLayoutBack() throws {
        try harness.tapType("hgsghl ")
        harness.settle(0.7)
        XCTAssertEqual(harness.screen.text, "السلام ")

        harness.undo()
        harness.settle()

        XCTAssertEqual(harness.undoAppliedCount, 1)
        XCTAssertEqual(harness.screen.text, "hgsghl ")
        XCTAssertEqual(harness.screen.layoutID, Fixtures.english)
        XCTAssertEqual(machine.surface.writes, 2)
        XCTAssertEqual(machine.backspaces, 0)
    }

    /// The first word, paused in and never finished with a space, is never
    /// rewritten: not during the pause, not by the one-second pass, which
    /// offers it as a card, and not by the second look. Exactly what the
    /// legacy configuration does with the same keys.
    func testAPauseInsideTheFirstWordIsNeverRewrittenAndMatchesLegacy() throws {
        func run(_ configuration: PipelineHarness.Configuration) throws
            -> (screen: String, offers: [String], verdicts: [String])
        {
            let harness = PipelineHarness(realInjector: true, configuration: configuration)
            harness.connectScreen()
            harness.screen.reset()
            harness.useShortSettledDelay()
            try harness.tapType("hgsg")
            harness.settle(0.5)
            XCTAssertEqual(harness.screen.text, "hgsg", "\(configuration): the pause inside the word")
            XCTAssertTrue(harness.decisions.isEmpty, "\(configuration): nothing evaluated yet")
            try harness.tapType("hl")
            harness.waitForTrigger(self)
            harness.waitForSettledPass(self)
            harness.settle()
            XCTAssertTrue(harness.applied.isEmpty, "\(configuration)")
            return (
                harness.screen.text, harness.offers.map(\.insertText),
                harness.decisions.map(\.verdict)
            )
        }

        let legacy = try run(.legacy)
        let shipped = try run(.shipped)
        XCTAssertEqual(shipped.screen, "hgsghl")
        XCTAssertEqual(shipped.offers, ["السلام"], "a card from the one-second pass")
        XCTAssertEqual(shipped.screen, legacy.screen)
        XCTAssertEqual(shipped.offers, legacy.offers)
        XCTAssertEqual(shipped.verdicts, legacy.verdicts)
    }

    /// Keys pressed while the correction is being written are held, then
    /// typed after it under the new layout: nothing lost, nothing inside it.
    func testTypingStraightThroughACorrectionLosesNothing() throws {
        let english = try XCTUnwrap(HarnessLayouts.layout(Fixtures.english))
        let keys = try XCTUnwrap(InverseKeymap.keys(for: "ug", layout: english, keyboardType: 0))
        machine.duringEdit = { [weak harness] in
            for key in keys { harness?.tapKey(keycode: key.keycode, flags: key.flags) }
        }
        try harness.tapType("hgsghl ")
        harness.settle(0.8)

        XCTAssertEqual(harness.screen.text, "السلام عل")
        XCTAssertEqual(harness.buffer.text, "عل", "the held keys were buffered as typing")
        XCTAssertEqual(machine.backspaces, 0)
    }

    // MARK: - Suggestions

    func testAnIdleSuggestionStillAppearsAndIsAcceptedByASwap() throws {
        try harness.tapType("lvpfh hgsghl ")
        harness.settle(0.6)
        XCTAssertTrue(harness.offers.isEmpty, "the fast pass never shows a card")
        XCTAssertTrue(harness.applied.isEmpty)

        harness.waitForTrigger(self)
        let offer = try XCTUnwrap(harness.offers.last)
        XCTAssertEqual(offer.insertText, "مدحبا السلام ")

        harness.send(.suggestionAccept)
        harness.settle()

        XCTAssertEqual(harness.screen.text, "مدحبا السلام ")
        XCTAssertEqual(machine.surface.writes, 1)
        XCTAssertEqual(machine.backspaces, 0)
    }

    func testASpellingSuggestionStillAppearsAndAcceptingItKeepsTheLayout() throws {
        harness.spelling.misspell("wierd", guesses: ["weird", "wired"])
        try harness.tapType("this is wierd ")
        harness.waitForTrigger(self)
        harness.settle(0.1)

        let offer = try XCTUnwrap(harness.offers.last)
        XCTAssertEqual(offer.kind, .spelling)
        XCTAssertTrue(harness.applied.isEmpty, "never applied unasked")

        harness.send(.suggestionAccept)
        harness.settle()

        XCTAssertEqual(harness.screen.text, "this is weird ")
        XCTAssertEqual(harness.screen.layoutID, Fixtures.english)
        XCTAssertEqual(harness.layoutSwitches, [])
        XCTAssertEqual(machine.surface.writes, 1)
        XCTAssertEqual(machine.backspaces, 0)
    }

    // MARK: - Where nothing is rewritten

    func testASuggestOnlyAppIsNeverRewrittenByTheFastPass() throws {
        harness.settings.setPolicy(.suggestOnly, for: Fixtures.app)
        harness.pipeline.apply(harness.settings.settings)
        harness.drain()
        try harness.tapType("hgsghl ")
        harness.settle(0.6)
        XCTAssertTrue(harness.offers.isEmpty)
        harness.waitForTrigger(self)
        harness.settle()

        XCTAssertTrue(harness.applied.isEmpty)
        XCTAssertEqual(harness.screen.text, "hgsghl ")
        XCTAssertEqual(machine.surfaceRequests, 0)
        XCTAssertEqual(machine.backspaces, 0)
    }

    private func assertNothingHappens(_ name: String, after setUp: () -> Void) throws {
        setUp()
        try harness.tapType("hgsghl ")
        harness.waitForTrigger(self)
        harness.settle()

        XCTAssertTrue(harness.applied.isEmpty, name)
        XCTAssertTrue(harness.offers.isEmpty, name)
        XCTAssertEqual(harness.screen.text, "hgsghl ", name)
        XCTAssertEqual(machine.surfaceRequests, 0, name)
        XCTAssertEqual(machine.backspaces, 0, name)
    }

    func testSecureInputDoesNothing() throws {
        try assertNothingHappens("secure input") {
            harness.secureInput.set(true)
            harness.pipeline.setSecureInput(true)
            harness.drain()
        }
    }

    func testAnAppSetToOffDoesNothing() throws {
        try assertNothingHappens("policy off") {
            harness.settings.setPolicy(.off, for: Fixtures.app)
            harness.pipeline.apply(harness.settings.settings)
            harness.drain()
        }
    }

    func testPausedDoesNothing() throws {
        try assertNothingHappens("paused") {
            var paused = harness.settings.settings
            paused.paused = true
            harness.pipeline.apply(paused)
            harness.drain()
        }
    }

    /// Secure input coming on stops the tap from seeing the keyboard, so
    /// whatever is held is let go at once rather than at the end of the
    /// correction.
    func testSecureInputComingOnLetsGoOfTheHold() throws {
        guard case .engaged = harness.hold.engage() else { return XCTFail("not engaged") }
        harness.tapKey(keycode: 4)
        XCTAssertFalse(harness.hold.isIdle)
        XCTAssertEqual(harness.screen.text, "", "held")

        harness.secureInput.set(true)
        harness.pipeline.setSecureInput(true)
        harness.settle(0.2)

        XCTAssertTrue(harness.hold.isIdle)
        XCTAssertEqual(harness.screen.text, "h", "delivered, under the layout in force")
    }

    // MARK: - Learning

    /// The same ten words teach the same counts under the shipped settings as
    /// under the legacy ones.
    func testATenWordSentenceTeachesTheSameCountsAsLegacy() throws {
        let sentence = [
            "kamailio ", "talks ", "to ", "freeswitch ", "over ", "sip ", "and ", "homer ",
            "captures ", "everything ",
        ]
        func run(_ configuration: PipelineHarness.Configuration) throws -> [String: Int] {
            let harness = PipelineHarness(realInjector: true, configuration: configuration)
            harness.connectScreen()
            harness.screen.reset()
            for (index, word) in sentence.enumerated() {
                try harness.tapType(word)
                if index % 3 == 2 { harness.settle(WordBoundary.quietPeriod + 0.1) }
            }
            harness.waitForTrigger(self)
            harness.settle()
            XCTAssertTrue(harness.applied.isEmpty, "English typed under English")
            XCTAssertEqual(harness.screen.text, sentence.joined())
            return Dictionary(
                uniqueKeysWithValues: harness.lexicon.pending(.english).map { ($0.word, $0.count) })
        }

        let legacy = try run(.legacy)
        let shipped = try run(.shipped)
        XCTAssertFalse(legacy.isEmpty, "precondition: the sentence teaches something")
        XCTAssertEqual(shipped, legacy)
    }
}
