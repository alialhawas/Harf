import DodomaCore
import XCTest

@testable import DodomaAppKit

/// The whole swap inside the real injector, and the injector inside the
/// pipeline, against a scripted screen: what is written, by which strategy,
/// and what is never touched.
final class WholeSwapFlowTests: XCTestCase {
    private var harness: PipelineHarness!
    private var machine: ScreenMachine!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(
            CGEventSource(stateID: .combinedSessionState) == nil,
            "this environment cannot make an event source, so there is no sequence to run")
        harness = PipelineHarness(realInjector: true)
        machine = try XCTUnwrap(harness.machine)
        harness.connectScreen()
    }

    override func tearDown() {
        machine = nil
        harness = nil
        super.tearDown()
    }

    private func typedFix() {
        harness.screen.reset("please send hgsghl ")
        harness.autoApply(Fixtures.fix)
        harness.settle()
    }

    // MARK: - The pipeline

    func testASwapWritesTheFixWithoutABackspace() {
        harness.enableWholeSwap()
        typedFix()

        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(machine.typed, "", "nothing typed through the keyboard either")
        XCTAssertEqual(machine.surface.writes, 1)
        XCTAssertEqual(harness.screen.text, "please send السلام ")
        XCTAssertEqual(harness.screen.layoutID, Fixtures.arabic, "the layout switch still happens")
        XCTAssertEqual(harness.applied.map(\.fix), [Fixtures.fix])
    }

    func testAFallbackRunsExactlyTheBurst() {
        harness.enableWholeSwap()
        machine.surface.rangeSettable = false
        typedFix()

        XCTAssertEqual(machine.surface.writes, 0)
        XCTAssertEqual(machine.backspaces, Fixtures.fix.deleteCount)
        XCTAssertEqual(machine.typed, Fixtures.fix.insertText)
        XCTAssertEqual(harness.screen.text, "please send السلام ")
        XCTAssertEqual(harness.applied.count, 1)
    }

    func testWithTheFlagOffTheElementIsNeverAsked() {
        typedFix()

        XCTAssertEqual(machine.surfaceRequests, 0)
        XCTAssertEqual(machine.surface.calls, 0)
        XCTAssertEqual(machine.surface.writes, 0)
        XCTAssertEqual(machine.backspaces, Fixtures.fix.deleteCount)
        XCTAssertEqual(harness.screen.text, "please send السلام ")
    }

    func testAnAppThatCannotDoItGoesStraightToTheBurstAfterwards() {
        harness.enableWholeSwap()
        machine.surface.textSettable = false
        typedFix()
        let asked = machine.surface.calls
        XCTAssertGreaterThan(asked, 0)

        typedFix()
        XCTAssertEqual(machine.surface.calls, asked, "remembered as unsupported")
        XCTAssertEqual(machine.backspaces, 2 * Fixtures.fix.deleteCount)
    }

    func testAnUnverifiedSwapIsNeitherRetriedNorBurstAndLeavesNoUndo() {
        harness.enableWholeSwap()
        machine.surface.writeLands = false
        typedFix()

        XCTAssertEqual(machine.surface.writes, 1, "written once")
        XCTAssertEqual(machine.backspaces, 0, "no fallback after a write")
        XCTAssertEqual(machine.typed, "")
        XCTAssertTrue(harness.applied.isEmpty)
        XCTAssertEqual(harness.lastDecision?.result, "failed: wholeSwapUnverified")

        harness.undo()
        harness.settle()
        XCTAssertEqual(machine.surface.writes, 1, "no undo to offer")
        XCTAssertEqual(machine.backspaces, 0)

        // And the app is never written that way again.
        machine.surface.writeLands = true
        let asked = machine.surface.calls
        typedFix()
        XCTAssertEqual(machine.surface.calls, asked)
        XCTAssertEqual(machine.backspaces, Fixtures.fix.deleteCount)
    }

    func testAnUndoGoesThroughTheSwapToo() {
        harness.enableWholeSwap()
        typedFix()
        XCTAssertEqual(harness.screen.text, "please send السلام ")

        harness.undo()
        harness.settle()
        XCTAssertEqual(harness.undoAppliedCount, 1)
        XCTAssertEqual(machine.surface.writes, 2)
        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(harness.screen.text, "please send hgsghl ")
        XCTAssertEqual(harness.screen.layoutID, Fixtures.english)
    }

    func testAnAcceptedSpellingSuggestionIsSwappedAndKeepsTheLayout() {
        harness.enableWholeSwap()
        let fix = Fix(
            deleteCount: 5, insertText: "hello ", targetLayoutID: Fixtures.english,
            sourceLayoutID: Fixtures.english, replacedText: "helo ", capsMode: .asTyped,
            kind: .spelling)
        let typed = "say " + fix.replacedText
        harness.screen.reset(typed)
        harness.offer(fix)
        harness.send(.suggestionAccept)
        harness.settle()

        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(machine.surface.writes, 1)
        XCTAssertEqual(harness.screen.text, "say hello ")
        XCTAssertEqual(harness.layoutSwitches, [], "a spelling fix keeps the layout")
    }

    func testASuggestOnlyAppKeepsTheBurstForAnAcceptedSuggestion() {
        harness.enableWholeSwap()
        harness.settings.setPolicy(.suggestOnly, for: Fixtures.app)
        harness.pipeline.apply(harness.settings.settings)
        harness.drain()
        harness.screen.reset("please send hgsghl ")
        harness.offer(Fixtures.fix)
        harness.send(.suggestionAccept)
        harness.settle()

        XCTAssertEqual(machine.surfaceRequests, 0)
        XCTAssertEqual(machine.backspaces, Fixtures.fix.deleteCount)
        XCTAssertEqual(harness.screen.text, "please send السلام ")
    }

    func testAnAppExemptFromVerificationIsNeverSwapped() throws {
        let exempt = PipelineHarness(axVerifySkip: [Fixtures.app], realInjector: true)
        let machine = try XCTUnwrap(exempt.machine)
        exempt.connectScreen()
        exempt.enableWholeSwap()
        exempt.screen.reset("please send hgsghl ")
        exempt.autoApply(Fixtures.fix)
        exempt.settle()

        XCTAssertEqual(machine.surfaceRequests, 0)
        XCTAssertEqual(machine.backspaces, Fixtures.fix.deleteCount)
    }

    /// The edit is timed under the strategy that wrote it, and a fallback is
    /// recorded as the burst it became.
    func testLatencyRecordsTheStrategyThatRan() throws {
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        harness.enableWholeSwap()
        harness.screen.reset()
        try harness.tapType("hgsghl ")
        harness.waitForTrigger(self)
        harness.settle()

        let swapped = try XCTUnwrap(harness.latencySamples.first { $0.outcome == .applied })
        XCTAssertEqual(swapped.strategy, .wholeSwap)
        XCTAssertFalse(swapped.fellBack)
        XCTAssertNotNil(swapped.durations.swapWrite)
        XCTAssertNotNil(swapped.durations.swapVerify)
        XCTAssertEqual(machine.backspaces, 0)
    }

    func testLatencyRecordsAFallbackAsTheBurst() throws {
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        harness.enableWholeSwap()
        machine.surface.rangeSettable = false
        harness.screen.reset()
        try harness.tapType("hgsghl ")
        harness.waitForTrigger(self)
        harness.settle()

        let burst = try XCTUnwrap(harness.latencySamples.first { $0.outcome == .applied })
        XCTAssertEqual(burst.strategy, .keystrokeBurst)
        XCTAssertTrue(burst.fellBack)
        XCTAssertNil(burst.durations.swapWrite)
    }

    // MARK: - The injector on its own

    private func apply(_ fix: Fix, wholeSwap: Bool = true, engine: FixEngine)
        -> (Result<FixProgress, FixFailure>, [String])
    {
        let done = expectation(description: "the sequence finished")
        var outcome: Result<FixProgress, FixFailure>!
        var seen: [String] = []
        let lock = NSLock()
        let note = { (event: String) in
            lock.lock()
            seen.append(event)
            lock.unlock()
        }
        let hooks = EditHooks(
            willStart: { note("start \($0.rawValue)"); return true },
            didEdit: { note("edit") },
            didSwitchLayout: { note("layout") },
            swapStep: { note("\($0)") },
            didFallBack: { note("fell back \($0.rawValue)") })
        engine.apply(fix, in: Fixtures.app, wholeSwap: wholeSwap, isStale: { false }, hooks: hooks) {
            outcome = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return (outcome, seen)
    }

    private func standaloneEngine() -> (FixEngine, ScreenMachine) {
        let screen = FakeScreen()
        let machine = ScreenMachine(screen: screen)
        return (FixEngine(frontmost: FrontmostAppTracker(), machine: machine.make()), machine)
    }

    func testTheInjectorReportsEachStepOfASwap() throws {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        let (outcome, seen) = apply(Fixtures.fix, engine: engine)

        let progress = try outcome.get()
        XCTAssertEqual(progress.deletedClusters, 7)
        XCTAssertEqual(progress.insertedUTF16Units, 7)
        XCTAssertFalse(progress.touchedNothing)
        XCTAssertEqual(seen, ["start wholeSwap", "checked", "written", "edit", "layout"])
        XCTAssertEqual(machine.backspaces, 0)
    }

    func testTheInjectorReportsAFallbackBeforeTheBurst() throws {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        machine.surface.rangeSettable = false
        let (outcome, seen) = apply(Fixtures.fix, engine: engine)

        _ = try outcome.get()
        XCTAssertEqual(seen, ["start wholeSwap", "fell back rangeNotSettable", "edit", "layout"])
        XCTAssertEqual(machine.backspaces, 7)
        XCTAssertEqual(engine.swapMemory.verdict(for: Fixtures.app), .unsupported)
    }

    /// With no input since the verification, a different element means an
    /// app whose elements do not compare equal between reads. The burst is
    /// what the setting being off would have done.
    func testAnotherFocusedElementFallsBackAndMarksTheApp() throws {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        machine.surfaceAnswer = .focusChanged
        let (outcome, seen) = apply(Fixtures.fix, engine: engine)

        _ = try outcome.get()
        XCTAssertTrue(seen.contains("fell back focusChanged"))
        XCTAssertEqual(machine.backspaces, 7)
        XCTAssertEqual(machine.screen.text, "السلام ")
        XCTAssertEqual(engine.swapMemory.verdict(for: Fixtures.app), .unsupported)
    }

    func testNoFocusedElementFallsBackWithoutMarkingTheApp() throws {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        machine.surfaceAnswer = .unavailable
        let (outcome, _) = apply(Fixtures.fix, engine: engine)

        _ = try outcome.get()
        XCTAssertEqual(machine.backspaces, 7)
        XCTAssertEqual(engine.swapMemory.verdict(for: Fixtures.app), .untried)
    }

    func testAPasswordFieldAtWriteTimeStopsBothStrategies() {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        machine.surface.securityAnswer = .secure
        let (outcome, _) = apply(Fixtures.fix, engine: engine)

        guard case .failure(let failure) = outcome else { return XCTFail("expected a failure") }
        XCTAssertEqual(failure.error, .secureField)
        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(machine.surface.writes, 0)
    }

    func testTheDeleteGuardStillComesFirst() {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("ab😀")
        let fix = Fix(
            deleteCount: 1, insertText: "x", targetLayoutID: Fixtures.arabic,
            sourceLayoutID: Fixtures.english, replacedText: "😀", capsMode: .asTyped)
        let (outcome, _) = apply(fix, engine: engine)

        guard case .failure(let failure) = outcome else { return XCTFail("expected a failure") }
        XCTAssertEqual(failure.error, .unsafeDelete(.ambiguousCluster))
        XCTAssertEqual(machine.surfaceRequests, 0)
    }

    func testACaretThatCannotBeRestoredFailsTheFixAndMarksTheApp() {
        let (engine, machine) = standaloneEngine()
        machine.screen.reset("hgsghl ")
        machine.surface.selectsInstead = TextSpan(location: 1, length: 6)
        machine.surface.onSelect = { machine.screen.reset("Hgsghl ") }
        let (outcome, _) = apply(Fixtures.fix, engine: engine)

        guard case .failure(let failure) = outcome else { return XCTFail("expected a failure") }
        XCTAssertEqual(failure.error, .wholeSwapCaretLost)
        XCTAssertFalse(failure.progress.touchedNothing)
        XCTAssertEqual(machine.backspaces, 0)
        XCTAssertEqual(machine.surface.writes, 0)
        XCTAssertEqual(engine.swapMemory.verdict(for: Fixtures.app), .unsafe)
    }
}
