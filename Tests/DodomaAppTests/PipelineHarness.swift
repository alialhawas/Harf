import DodomaCore
import Foundation
import XCTest

@testable import DodomaAppKit

// MARK: - Stand-ins for the three things that touch the machine

/// The injector, without the injection.
///
/// The real one posts backspaces at the window server. A test that used it
/// would delete text out of whatever window the person running the tests
/// happened to have in front of them.
final class FakeFixEngine: FixApplying {
    struct Call {
        let fix: Fix
        let bundleID: String?
        /// Whether the pipeline's abort predicate said the caret verification
        /// had gone stale by the time the engine asked.
        let staleWhenAsked: Bool
        /// Whether the pipeline asked for the whole swap to be tried.
        var wholeSwap = false
    }

    private let lock = NSLock()
    private var calls: [Call] = []

    /// What the next apply reports back. Defaults to a clean success.
    var result: Result<FixProgress, FixFailure> = .success(
        FixProgress(deletedClusters: 1, insertedUTF16Units: 1))

    /// Run on the pipeline queue while the apply is notionally in flight — i.e.
    /// with `isApplying` set. The only way to reproduce a click or a keystroke
    /// landing in the middle of a delete burst.
    var duringApply: (() -> Void)?

    /// Run after the completion handler, with the layout the fix selected.
    ///
    /// The real sequence ends in `TISSelectInputSource`, and the system
    /// announces that back to the app as a keyboard-layout change — an input,
    /// arriving a few milliseconds after every single fix. A fake that stayed
    /// silent about it would let a rule that mistakes it for the user typing
    /// pass every test in this file, which is exactly what happened once.
    var afterApply: ((Fix) -> Void)?

    /// Run when the edit itself lands — after `duringApply`, before the
    /// completion — so a screen model sees the burst's result where the
    /// application would.
    var onEdit: ((Fix) -> Void)?

    /// What the next `copySelection` reports back. Defaults to the answer an
    /// application with nothing selected gives.
    var copyResult: CopyResult = .noSelection

    /// Run on the pipeline queue after the copy is notionally in flight and
    /// before it is answered. The only way to reproduce a keystroke landing in
    /// the middle of the ⌘C round trip, which for a real copy is the better
    /// part of a second.
    var beforeCopyAnswer: (() -> Void)?

    /// What the next `replaceSelection` reports back. One inserted unit and
    /// nothing deleted, which is the shape every successful selection flip has:
    /// typing over a selection deletes nothing itself.
    var replaceResult: Result<FixProgress, FixFailure> = .success(
        FixProgress(deletedClusters: 0, insertedUTF16Units: 1))

    /// Run after the completion handler, with the layout the flip selected.
    /// The counterpart of `afterApply`, and there for the same reason: a
    /// selection flip ends in `TISSelectInputSource` too, and the system
    /// announces that back to the app as an input a few milliseconds later.
    var afterReplace: ((String) -> Void)?

    struct Replacement: Equatable {
        let text: String
        let targetLayoutID: String
        let bundleID: String?
        /// Whether the pipeline's abort predicate said the selection read had
        /// gone stale by the time the engine asked.
        let staleWhenAsked: Bool
    }

    private var replacements: [Replacement] = []
    private var copies = 0

    var applied: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var replaced: [Replacement] {
        lock.lock()
        defer { lock.unlock() }
        return replacements
    }

    var copyCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return copies
    }

    var lastFix: Fix? { applied.last?.fix }

    func apply(
        _ fix: Fix,
        in bundleID: String?,
        wholeSwap: Bool,
        isStale: @escaping () -> Bool,
        hooks: EditHooks,
        completion: @escaping (Result<FixProgress, FixFailure>) -> Void
    ) {
        // The real engine asks this after its modifier pre-flight and before
        // its staleness check; so does this one.
        guard hooks.willStart(.keystrokeBurst) else {
            completion(
                .failure(FixFailure(error: .inputSinceVerification, progress: FixProgress())))
            return
        }
        lock.lock()
        calls.append(
            Call(fix: fix, bundleID: bundleID, staleWhenAsked: isStale(), wholeSwap: wholeSwap))
        let result = self.result
        lock.unlock()
        duringApply?()
        if case .success = result {
            onEdit?(fix)
            hooks.didEdit()
            if fix.kind == .layout { hooks.didSwitchLayout() }
        }
        completion(result)
        // Only a sequence that got as far as switching the layout announces
        // one, which is the successful one — and a spelling fix never switches
        // it, so it never announces one either. `FixEngineTests` holds the real
        // engine to the same rule.
        if case .success = result, fix.kind == .layout { afterApply?(fix) }
    }

    func copySelection(in bundleID: String?, completion: @escaping (CopyResult) -> Void) {
        lock.lock()
        copies += 1
        let result = copyResult
        lock.unlock()
        beforeCopyAnswer?()
        completion(result)
    }

    func replaceSelection(
        with text: String,
        targetLayoutID: String,
        in bundleID: String?,
        isStale: @escaping () -> Bool,
        hooks: EditHooks,
        completion: @escaping (Result<FixProgress, FixFailure>) -> Void
    ) {
        guard hooks.willStart(.keystrokeBurst) else {
            completion(
                .failure(FixFailure(error: .inputSinceVerification, progress: FixProgress())))
            return
        }
        lock.lock()
        replacements.append(
            Replacement(
                text: text, targetLayoutID: targetLayoutID, bundleID: bundleID,
                staleWhenAsked: isStale()))
        let result = self.replaceResult
        lock.unlock()
        duringApply?()
        if case .success = result {
            hooks.didEdit()
            hooks.didSwitchLayout()
        }
        completion(result)
        // Only a sequence that got as far as switching the layout announces
        // one, which is the successful one.
        if case .success = result { afterReplace?(targetLayoutID) }
    }
}

/// The accessibility gate's answers, dictated.
final class FakeFocusOracle: FocusInspecting {
    private let lock = NSLock()
    private var answer = FocusInspection(security: .notSecure, caretRead: .unavailable)
    private var lengths: [Int?] = []
    private var invalidations = 0
    private var selection: SelectionRead = .noSelection
    private var selectionCalls = 0

    /// Run on the pipeline queue, just before the answer is handed back. The
    /// only way to reproduce a keystroke landing *during* the round trip, which
    /// is the race the input serial exists for.
    var beforeAnswering: (() -> Void)?

    /// The counterpart of `beforeAnswering` for the selection read, and there
    /// for the same reason: a real ⌘C round trip is the better part of a
    /// second, and anything the user does inside it has to be reproducible.
    var beforeSelectionAnswer: (() -> Void)?

    /// What the next `selectedText` reports back. Defaults to the answer a
    /// field with a caret and nothing highlighted gives.
    var selectionAnswer: SelectionRead {
        get {
            lock.lock()
            defer { lock.unlock() }
            return selection
        }
        set {
            lock.lock()
            selection = newValue
            lock.unlock()
        }
    }

    /// How many times the pipeline asked what was selected.
    var selectionRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return selectionCalls
    }

    func answer(_ inspection: FocusInspection) {
        lock.lock()
        answer = inspection
        lock.unlock()
    }

    func answer(caret: CaretRead, security: SecureFieldState = .notSecure) {
        answer(FocusInspection(security: security, caretRead: caret))
    }

    /// The UTF-16 lengths the pipeline asked for, one per inspection.
    var requestedLengths: [Int?] {
        lock.lock()
        defer { lock.unlock() }
        return lengths
    }

    var invalidateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return invalidations
    }

    /// When set, the caret is read from here instead of from `answer`: the
    /// `n` units before it, as the real oracle reads them.
    var caretProvider: ((Int?) -> CaretRead)?

    func inspect(
        pid: pid_t?, caretTextLength: Int?, completion: @escaping (FocusInspection) -> Void
    ) {
        lock.lock()
        lengths.append(caretTextLength)
        var answer = self.answer
        if let caretProvider {
            answer = FocusInspection(security: answer.security, caretRead: caretProvider(caretTextLength))
        }
        lock.unlock()
        beforeAnswering?()
        completion(answer)
    }

    func selectedText(pid: pid_t?, completion: @escaping (SelectionRead) -> Void) {
        lock.lock()
        selectionCalls += 1
        let answer = selection
        lock.unlock()
        beforeSelectionAnswer?()
        completion(answer)
    }

    func invalidate() {
        lock.lock()
        invalidations += 1
        lock.unlock()
    }
}

/// The spell checker, answering from a table.
///
/// The real one is the system's, which differs between machines and macOS
/// releases and has to be asked on the main thread; what is under test here is
/// the pipeline's handling of an answer, not the answer.
final class FakeSpelling: SpellingSource {
    private let lock = NSLock()
    private var table: [String: [String]] = [:]
    private var asked: [String] = []

    /// Run on the main thread, inside the ask and before it is answered. The
    /// only way to reproduce a keystroke landing between the question and the
    /// answer, which is the race the input serial exists for.
    var beforeAnswering: (() -> Void)?

    /// Words not in the table are spelled correctly.
    func misspell(_ word: String, guesses: [String]) {
        lock.lock()
        table[word] = guesses
        lock.unlock()
    }

    /// Every word the pipeline asked about, in order.
    var questions: [String] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    func guesses(for word: String, language: Language) -> [String]? {
        XCTAssertTrue(Thread.isMainThread, "the spell checker is asked off the main thread")
        lock.lock()
        asked.append(word)
        let answer = table[word]
        lock.unlock()
        beforeAnswering?()
        return answer
    }
}

/// The system-wide secure input flag, without the system.
final class FakeSecureInput: SecureInputReading {
    private let lock = NSLock()
    private var enabled = false

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func readNow() -> Bool { isEnabled }

    func set(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
    }
}

// MARK: - The harness

/// A `TypingPipeline` with the three system edges replaced, plus everything a
/// test needs to drive it and to see what it did.
///
/// `start()` is deliberately not called: it registers the frontmost observer and
/// two distributed notification observers, and the tests supply those events
/// themselves. Nothing here touches the window server, the accessibility API or
/// the event tap.
final class PipelineHarness {
    let engine = FakeFixEngine()
    let oracle = FakeFocusOracle()
    let spelling = FakeSpelling()
    let secureInput = FakeSecureInput()
    let suggestionState = SuggestionState()
    let cardFrames = CardFrames()
    let frontmost = FrontmostAppTracker()
    let settings: SettingsStore
    let pipeline: TypingPipeline
    /// The keystroke hold the app shares between the tap and the pipeline.
    /// Unavailable until `enableFastBoundary()`, as it is with the tap not
    /// listening for key-ups.
    let hold: InputHold
    /// What the focused field would show: keys the "tap" let through, held
    /// keys when they are let go, and the edits the fake injector makes.
    let screen: FakeScreen
    /// The window server and the focused element under the real injector, when
    /// the harness was made with one. Nil means the fake injector is in use.
    let machine: ScreenMachine?
    private let relay = HoldRelay()

    private let suiteName: String
    private let lock = NSLock()
    private var offered: [Fix] = []
    private var appliedFixes: [AppliedFix] = []
    private var rejections = 0
    private var undoCount = 0
    private var hides = 0
    private var switches: [String] = []
    private var flipped: [Flip] = []
    private var decided: [DecisionSnapshot] = []
    private var refreshRequests = 0
    private var latest = BufferSnapshot()
    /// Fulfilled by the next flip that lands. See `awaitFlipCard`.
    private var flipWaiter: XCTestExpectation?

    /// This person's own vocabulary, in memory.
    ///
    /// Injected rather than left to the pipeline's default, which is the real
    /// file in the real Application Support directory: a test that typed
    /// learnable prose would otherwise write counts into the vocabulary of
    /// whoever ran the suite.
    let lexicon = UserLexicon(url: nil)

    /// Which scheduling and edit strategy the pipeline runs with.
    enum Configuration {
        /// `fastBoundary` and `wholeSwap` both off: the one-second trigger and
        /// the backspace burst, which is what every suite written before those
        /// two settings existed was written against, and what a user gets by
        /// switching both off. The default here, so those suites keep proving
        /// exactly what they proved; a suite about the shipped behaviour asks
        /// for `.shipped`.
        case legacy
        /// `AppSettings.defaults` as shipped — both on — with the keystroke
        /// hold available, as the tap makes it when `fastBoundary` is on.
        case shipped
    }

    /// - Parameter axVerifySkip: seeded into the settings blob before the store
    ///   reads it, because there is no setter for it — it is a hand-edited
    ///   preference by design.
    /// - Parameter realInjector: run the real `FixEngine` against `screen`
    ///   instead of `engine`, so a test can count the backspaces it posts and
    ///   the accessibility writes it makes.
    /// - Parameter configuration: see `Configuration`. Legacy unless asked.
    init(
        bundleID: String? = Fixtures.app, axVerifySkip: Set<String> = [],
        realInjector: Bool = false, configuration: Configuration = .legacy
    ) {
        let screen = FakeScreen()
        self.screen = screen
        let machine = realInjector ? ScreenMachine(screen: screen) : nil
        self.machine = machine
        suiteName = "com.ali.dodoma.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        if !axVerifySkip.isEmpty || configuration == .legacy {
            var seeded = AppSettings.defaults
            seeded.axVerifySkip = axVerifySkip
            if configuration == .legacy {
                seeded.fastBoundary = false
                seeded.wholeSwap = false
            }
            defaults.set(try! JSONEncoder().encode(seeded), forKey: SettingsStore.Key.settings)
        }
        settings = SettingsStore(defaults: defaults)
        let relay = self.relay
        hold = InputHold(
            environment: .queue(label: "\(suiteName).hold"),
            post: { batch in relay.deliver?(batch) })
        let injector: FixApplying
        if let machine {
            injector = FixEngine(frontmost: frontmost, machine: machine.make())
        } else {
            injector = engine
        }
        pipeline = TypingPipeline(
            settings: settings,
            frontmost: frontmost,
            secureInput: secureInput,
            suggestionState: suggestionState,
            cardFrames: cardFrames,
            lexicon: lexicon,
            fixEngine: injector,
            focus: oracle,
            spelling: spelling,
            hold: hold)
        relay.deliver = { [weak self] batch in self?.redeliver(batch) }

        // The layouts a flip renders through. The real cache is populated from
        // the input sources enabled on whichever machine runs the suite, so
        // without this every flip test would depend on the tester having
        // Arabic installed.
        pipeline.layoutPair = { HarnessLayouts.pair }
        // The refusal's recovery path, answering "nothing was repaired" — the
        // only honest default for a harness whose pair comes from a fixture
        // rather than from the machine's input sources, where re-reading the
        // real selection could not change anything.
        setLayoutRefresh { false }

        pipeline.onChange = { [weak self] snapshot in self?.note(snapshot: snapshot) }
        pipeline.onDecision = { [weak self] snapshot in self?.append(decision: snapshot) }
        pipeline.onSuggest = { [weak self] offer in self?.append(offer: offer.fix) }
        pipeline.onAutoApply = { [weak self] applied in self?.append(applied: applied) }
        pipeline.onRequestRejected = { [weak self] in self?.bumpRejections() }
        pipeline.onUndoApplied = { [weak self] in self?.bumpUndos() }
        pipeline.onHideSuggestion = { [weak self] in self?.bumpHides() }
        // Main thread, like the card controller that normally receives it.
        pipeline.onFlipApplied = { [weak self] flip, _ in self?.append(flip: flip) }

        // Every applied layout fix ends by switching the keyboard layout, and
        // the app hears that back. On by default, because a fix that does not announce
        // its own layout switch is not a fix any user will ever perform.
        engine.afterApply = { [weak self] fix in
            self?.noteLayoutSwitch(fix.targetLayoutID)
            self?.pipeline.inputSourceChanged(to: fix.targetLayoutID)
        }
        engine.afterReplace = { [weak self] targetLayoutID in
            self?.noteLayoutSwitch(targetLayoutID)
            self?.pipeline.inputSourceChanged(to: targetLayoutID)
        }
        // The real sequence's layout switch, announced back a moment later
        // the way the system does it.
        machine?.onLayout = { [weak self] targetLayoutID in
            self?.noteLayoutSwitch(targetLayoutID)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.005) {
                self?.pipeline.inputSourceChanged(to: targetLayoutID)
            }
        }

        if configuration == .shipped { hold.setAvailable(true) }
        pipeline.setCaptureActive(true)
        activate(bundleID)
        drain()
    }

    deinit {
        UserDefaults.standard.removeSuite(named: suiteName)
    }

    // MARK: Driving

    /// Replaces the layout pair the evaluation and the flip resolve against.
    ///
    /// `queue.sync` because the seam is read on the pipeline queue, and a test
    /// that assigned it from its own thread would be racing whatever evaluation
    /// is already in flight.
    func setLayoutPair(_ pair: @escaping () -> (english: KeyboardLayout, arabic: KeyboardLayout)?) {
        pipeline.queue.sync { pipeline.layoutPair = pair }
    }

    /// Replaces the answer the pipeline gets when it asks for the selected
    /// input source to be re-read. The request is counted either way, so a test
    /// can install its own answer and still assert how often it was asked.
    func setLayoutRefresh(_ refresh: @escaping () -> Bool) {
        pipeline.queue.sync {
            pipeline.layoutRefresh = { [weak self] in
                self?.bumpLayoutRefreshRequests()
                return refresh()
            }
        }
    }

    /// Tells the pipeline an application came to the front, the way the real
    /// frontmost observer would.
    func activate(_ bundleID: String?) {
        pipeline.frontmostChanged(
            to: FrontmostApp(bundleID: bundleID, processIdentifier: 42, localizedName: "Test"))
        drain()
    }

    func offer(_ fix: Fix, in bundleID: String? = Fixtures.app) {
        pipeline.queue.sync { pipeline.offerNow(fix, bundleID: bundleID) }
        drain()
    }

    /// Drives `fix` through the gate as an auto-apply, the way the detector
    /// would when it returns `.autoApply`.
    func autoApply(_ fix: Fix, in bundleID: String? = Fixtures.app) {
        pipeline.queue.sync { pipeline.autoApplyNow(fix, bundleID: bundleID) }
        drain()
    }

    func send(_ event: TapEvent) {
        pipeline.queue.sync { pipeline.handle(event) }
        drain()
    }

    func type(_ text: String = "x", keycode: UInt16 = 0) {
        send(.key(CapturedKey(
            keycode: keycode, producedText: text,
            timestamp: Date().timeIntervalSinceReferenceDate)))
    }

    /// - Parameter location: in display coordinates, the way `CGEvent` reports
    ///   a click and the way both card registries store their rectangles.
    func click(at location: CGPoint = .zero) {
        send(.mouseDown(at: location, primaryButton: true))
    }

    /// The user picking a layout out of the menu bar, as the pipeline's own
    /// notification observer would report it.
    func switchLayout(to sourceID: String?) {
        pipeline.inputSourceChanged(to: sourceID)
        drain()
    }

    func undo() {
        pipeline.undoLastFix()
        drain()
    }

    /// - Parameter rounds: more than the default, because the flip is the
    ///   longest chain in the pipeline: security check, selection read, the
    ///   copy that may follow it, resolve, apply, the read-back, finish, and
    ///   the layout announcement each of those hops behind the last.
    func flip(rounds: Int = 10) {
        pipeline.flipSelection()
        drain(rounds)
    }

    /// Lets everything already queued run, and everything those blocks queue in
    /// turn. Six rounds covers the ordinary chain — gate, resolve, apply,
    /// finish; the flip is longer, which is what `flip(rounds:)` is for.
    func drain(_ rounds: Int = 6) {
        for _ in 0..<rounds { pipeline.queue.sync {} }
    }

    /// Waits out the idle trigger, so the evaluation it armed has run.
    ///
    /// An expectation rather than `drain()`, and not only because the delay has
    /// to elapse: the refusal path hops to the main thread to re-read the
    /// selected input source, and the main thread is the one the test itself is
    /// sitting on. Draining the pipeline queue would prove nothing about that
    /// hop; waiting is what lets the main queue run.
    func waitForTrigger(_ test: XCTestCase, timeout: TimeInterval = 5) {
        let fired = test.expectation(description: "the idle trigger fired")
        pipeline.queue.asyncAfter(deadline: .now() + TypingSession.triggerDelay + 0.2) {
            fired.fulfill()
        }
        test.wait(for: [fired], timeout: timeout)
        drain()
    }

    /// The second pass's delay, as the tests run it.
    ///
    /// The shipped 3 seconds is a statement about human pauses, and waiting
    /// it out in every test that touches the retry would add most of a minute
    /// to the suite for no extra coverage. What the pipeline actually depends
    /// on is the ordering — the retry comes after the first evaluation, not
    /// instead of it — and this preserves that. The constant itself is pinned
    /// by `EvaluationTriggerTests`.
    static let shortSettledDelay: TimeInterval = 1.6

    /// Installs `shortSettledDelay`. `queue.sync` because the seam is read on
    /// the pipeline queue.
    func useShortSettledDelay() {
        pipeline.queue.sync { pipeline.settledDelay = Self.shortSettledDelay }
    }

    /// Waits out the second pass, measured from now rather than from the last
    /// keystroke: the caller has already waited out the first trigger, so this
    /// overshoots, which is the safe direction.
    func waitForSettledPass(_ test: XCTestCase, timeout: TimeInterval = 10) {
        let fired = test.expectation(description: "the settled pass fired")
        pipeline.queue.asyncAfter(deadline: .now() + Self.shortSettledDelay + 0.2) {
            fired.fulfill()
        }
        test.wait(for: [fired], timeout: timeout)
        drain()
    }

    /// Waits out the window in which input is ignored after an apply. Needed
    /// only by tests that do a second thing to the pipeline afterwards.
    func waitForApplyTail(_ test: XCTestCase) {
        let done = test.expectation(description: "apply tail window")
        pipeline.queue.asyncAfter(deadline: .now() + TypingPipeline.applyTailWindow + 0.05) {
            done.fulfill()
        }
        test.wait(for: [done], timeout: 5)
        drain()
    }

    // MARK: Through the tap

    /// Switches the fast path on, the way the app does: the setting, and the
    /// tap listening for everything a hold needs.
    func enableFastBoundary() {
        settings.setFastBoundary(true)
        hold.setAvailable(true)
        drain()
    }

    func enableWholeSwap() {
        settings.setWholeSwap(true)
        drain()
    }

    /// Lets a sequence on the real injector's queue finish and its tail run
    /// out. The main run loop turns meanwhile, for anything that hops there.
    func settle(_ seconds: TimeInterval = 0.5) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        drain()
    }

    /// The layout the next key is typed under, as the screen and the
    /// re-posted keys see it. Follows every switch a fix announces.
    var typingLayoutID: String {
        screen.layoutID
    }

    /// One keystroke, the way the tap delivers it: offered to the hold first,
    /// and reaching the screen and the pipeline only if it is not held.
    /// Callable from any thread, including the pipeline queue — which is
    /// where a key typed in the middle of a burst arrives from.
    func tapKey(keycode: UInt16, flags: KeyFlags = [], keyboardType: UInt32 = 0) {
        let held = HeldInput(
            kind: .keyDown, keycode: keycode, flags: CGEventFlags(flags).rawValue,
            keyboardType: keyboardType)
        guard hold.offer(held, isChord: !flags.isDisjoint(with: KeyFlags.chordModifiers)) == .pass
        else { return }
        deliver(keycode: keycode, flags: flags, keyboardType: keyboardType)
    }

    /// Presses the keys that type `text` under `keysFrom` — the selected
    /// layout when nil — through the tap, one key per `gap` seconds. What
    /// lands is whatever those keys produce under the layout selected at the
    /// time, which a fix may have changed half-way. Blocks the calling thread;
    /// never call it on the pipeline queue.
    func tapType(_ text: String, gap: TimeInterval = 0, keysFrom layoutID: String? = nil) throws {
        for character in text {
            let layout = try XCTUnwrap(HarnessLayouts.layout(layoutID ?? screen.layoutID))
            let key = try XCTUnwrap(
                InverseKeymap.keys(for: String(character), layout: layout, keyboardType: 0)?.first,
                "\(screen.layoutID) cannot type a character of the case")
            tapKey(keycode: key.keycode, flags: key.flags)
            if gap > 0 { Thread.sleep(forTimeInterval: gap) }
        }
    }

    /// A key reaching the application and the pipeline, rendered under the
    /// layout selected now — which, for a re-posted key, is the layout the
    /// fix switched to.
    private func deliver(keycode: UInt16, flags: KeyFlags, keyboardType: UInt32) {
        let produced: String
        if keycode == Keycode.delete {
            produced = ""
            screen.backspace()
        } else {
            let layout = HarnessLayouts.layout(screen.layoutID)
            produced = layout.map {
                LayoutRenderer.render(
                    [CapturedKey(keycode: keycode, flags: flags, producedText: "", keyboardType: keyboardType)],
                    layout: $0, capsMode: .asTyped)
            } ?? ""
            screen.append(produced)
        }
        let key = CapturedKey(
            keycode: keycode, flags: flags, producedText: produced, keyboardType: keyboardType,
            timestamp: Date().timeIntervalSinceReferenceDate)
        let pipeline = self.pipeline
        pipeline.queue.async { pipeline.handle(.key(key)) }
    }

    /// The hold letting go: the tap sees each event again, marked as Harf's
    /// own re-post, and passes it on as ordinary typing.
    private func redeliver(_ batch: [HeldInput]) {
        for input in batch where input.kind == .keyDown {
            deliver(
                keycode: input.keycode, flags: KeyFlags(CGEventFlags(rawValue: input.flags)),
                keyboardType: input.keyboardType)
        }
    }

    /// Makes the fake injector edit the screen and the caret check read it,
    /// so that what a run leaves behind can be compared as text.
    func connectScreen() {
        let screen = self.screen
        oracle.caretProvider = { length in
            .value(screen.suffix(utf16: length ?? 0))
        }
        engine.onEdit = { fix in screen.replaceTail(fix.deleteCount, with: fix.insertText) }
        let previous = engine.afterApply
        engine.afterApply = { fix in
            screen.select(fix.targetLayoutID)
            previous?(fix)
        }
    }

    var latencySamples: [LatencySample] {
        pipeline.latency.recorder.samples
    }

    var isFastTriggerArmed: Bool {
        pipeline.queue.sync { pipeline.isFastTriggerArmed }
    }

    var hasSpeculativeVerdict: Bool {
        pipeline.queue.sync { pipeline.hasSpeculativeVerdict }
    }

    var speculativeVerdictIsCurrent: Bool {
        pipeline.queue.sync { pipeline.speculativeVerdictIsCurrent }
    }

    // MARK: Observing

    var offers: [Fix] {
        lock.lock()
        defer { lock.unlock() }
        return offered
    }

    var applied: [AppliedFix] {
        lock.lock()
        defer { lock.unlock() }
        return appliedFixes
    }

    var rejectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return rejections
    }

    var undoAppliedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return undoCount
    }

    var hideCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return hides
    }

    /// Every decision the pipeline published, in order — including the
    /// `skipped` ones, which are the only trace an evaluation that did nothing
    /// leaves behind.
    var decisions: [DecisionSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return decided
    }

    var lastDecision: DecisionSnapshot? { decisions.last }

    /// How many times a refused evaluation asked for the selected input source
    /// to be re-read.
    var layoutRefreshRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return refreshRequests
    }

    /// The flips published to the card, in order.
    var flips: [Flip] {
        lock.lock()
        defer { lock.unlock() }
        return flipped
    }

    /// The first flip published to the card, waiting for it if it has not
    /// arrived yet.
    ///
    /// `onFlipApplied` lands on the main thread, which is the thread the test
    /// itself is running on: draining the pipeline queue proves nothing about
    /// it, and reading `flips` straight after a flip would always find it
    /// empty. Waiting on an expectation is what lets the main queue run.
    func awaitFlipCard(_ test: XCTestCase, timeout: TimeInterval = 1) -> Flip? {
        lock.lock()
        if let first = flipped.first {
            lock.unlock()
            return first
        }
        let waiting = test.expectation(description: "a flip was published to the card")
        // Registered under the same lock the callback takes, so a flip landing
        // between the check above and here cannot go unnoticed.
        flipWaiter = waiting
        lock.unlock()

        test.wait(for: [waiting], timeout: timeout)
        return flips.first
    }

    /// The buffer as of the last snapshot the pipeline published.
    var buffer: BufferSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    private func note(snapshot: BufferSnapshot) {
        lock.lock()
        latest = snapshot
        lock.unlock()
    }

    /// The layout switches the applies announced, in order.
    var layoutSwitches: [String] {
        lock.lock()
        defer { lock.unlock() }
        return switches
    }

    private func noteLayoutSwitch(_ sourceID: String) {
        lock.lock()
        switches.append(sourceID)
        lock.unlock()
    }

    var isEvaluationArmed: Bool {
        pipeline.queue.sync { pipeline.isEvaluationArmed }
    }

    private func append(offer fix: Fix) {
        lock.lock()
        offered.append(fix)
        lock.unlock()
    }

    private func append(applied: AppliedFix) {
        lock.lock()
        appliedFixes.append(applied)
        lock.unlock()
    }

    private func append(decision: DecisionSnapshot) {
        lock.lock()
        decided.append(decision)
        lock.unlock()
    }

    private func bumpLayoutRefreshRequests() {
        lock.lock()
        refreshRequests += 1
        lock.unlock()
    }

    private func append(flip: Flip) {
        lock.lock()
        flipped.append(flip)
        let waiting = flipWaiter
        flipWaiter = nil
        lock.unlock()
        waiting?.fulfill()
    }

    private func bumpRejections() {
        lock.lock()
        rejections += 1
        lock.unlock()
    }

    private func bumpUndos() {
        lock.lock()
        undoCount += 1
        lock.unlock()
    }

    private func bumpHides() {
        lock.lock()
        hides += 1
        lock.unlock()
    }
}

// MARK: - The screen and the tap

/// Passes the hold's batches to the harness once it exists.
final class HoldRelay {
    var deliver: (([HeldInput]) -> Void)?
}

/// The text of the focused field, as keys and edits leave it, and the layout
/// keys are typed under.
final class FakeScreen {
    private let lock = NSLock()
    private var content = ""
    private var layout = Fixtures.english

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return content
    }

    var layoutID: String {
        lock.lock()
        defer { lock.unlock() }
        return layout
    }

    func select(_ layoutID: String) {
        lock.lock()
        layout = layoutID
        lock.unlock()
    }

    func append(_ text: String) {
        lock.lock()
        content += text
        lock.unlock()
    }

    func backspace() {
        lock.lock()
        if !content.isEmpty { content.removeLast() }
        lock.unlock()
    }

    /// Deletes `count` grapheme clusters before the caret and types `text`.
    func replaceTail(_ count: Int, with text: String) {
        lock.lock()
        content = String(content.dropLast(count)) + text
        lock.unlock()
    }

    var utf16Count: Int {
        lock.lock()
        defer { lock.unlock() }
        return content.utf16.count
    }

    func string(utf16 span: TextSpan) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let units = Array(content.utf16)
        guard span.location >= 0, span.length >= 0, span.end <= units.count else { return nil }
        return String(decoding: units[span.location..<span.end], as: UTF16.self)
    }

    func replace(utf16 span: TextSpan, with text: String) {
        lock.lock()
        var units = Array(content.utf16)
        units.replaceSubrange(span.location..<span.end, with: Array(text.utf16))
        content = String(decoding: units, as: UTF16.self)
        lock.unlock()
    }

    func suffix(utf16 length: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        let units = Array(content.utf16)
        return String(decoding: units.suffix(length), as: UTF16.self)
    }

    func reset(_ text: String = "", layout layoutID: String = Fixtures.english) {
        lock.lock()
        content = text
        layout = layoutID
        lock.unlock()
    }
}

// MARK: - The real injector, against the screen

/// The focused element as the whole swap sees it, over `FakeScreen`.
///
/// The caret sits at the end of the text unless a selection was set, which is
/// where typing leaves it. Every answer can be dictated, to drive each of the
/// swap's fallbacks from the pipeline.
final class ScreenSurface: TextSurface {
    private let screen: FakeScreen
    private let lock = NSLock()
    private var selection: TextSpan?
    private var callCount = 0
    private var writeCount = 0

    var securityAnswer: SecureFieldState = .notSecure
    var rangeSettable = true
    var textSettable = true
    /// False: the element accepts the write and changes nothing.
    var writeLands = true
    /// Run on the first write, before it lands.
    var onWrite: (() -> Void)?
    /// What the element selects, once, when asked to select a span.
    var selectsInstead: TextSpan?
    /// Run after a span is selected.
    var onSelect: (() -> Void)?

    init(screen: FakeScreen) {
        self.screen = screen
    }

    /// Every question and every write, of any kind.
    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCount
    }

    var writes: Int {
        lock.lock()
        defer { lock.unlock() }
        return writeCount
    }

    private func count() {
        lock.lock()
        callCount += 1
        lock.unlock()
    }

    var security: SecureFieldState {
        count()
        return securityAnswer
    }

    func selectedRange() -> TextSpan? {
        count()
        lock.lock()
        defer { lock.unlock() }
        return selection ?? .caret(at: screen.utf16Count)
    }

    func string(in span: TextSpan) -> String? {
        count()
        return screen.string(utf16: span)
    }

    func isSettable(_ attribute: TextSurfaceAttribute) -> Bool {
        count()
        switch attribute {
        case .selectedRange: return rangeSettable
        case .selectedText: return textSettable
        }
    }

    func setSelectedRange(_ span: TextSpan) -> Bool {
        count()
        guard rangeSettable else { return false }
        lock.lock()
        if !span.isCaret, let instead = selectsInstead {
            selection = instead
            selectsInstead = nil
        } else {
            selection = span == .caret(at: screen.utf16Count) ? nil : span
        }
        lock.unlock()
        if !span.isCaret { onSelect?() }
        return true
    }

    func setSelectedText(_ text: String) -> Bool {
        count()
        lock.lock()
        writeCount += 1
        let first = writeCount == 1
        let target = selection ?? .caret(at: screen.utf16Count)
        lock.unlock()
        if first { onWrite?() }
        guard writeLands else { return true }
        screen.replace(utf16: target, with: text)
        let caret = TextSpan.caret(at: target.location + text.utf16.count)
        lock.lock()
        selection = caret == .caret(at: screen.utf16Count) ? nil : caret
        lock.unlock()
        return true
    }
}

/// `FixEngine.Machine` writing into `FakeScreen`: backspaces delete, unicode
/// key-downs type, the layout switch selects, and the whole swap finds
/// `surface`. Counts what was posted, so a test can say "no backspace".
final class ScreenMachine {
    let screen: FakeScreen
    let surface: ScreenSurface
    private let lock = NSLock()
    private var backspaceCount = 0
    private var typedText = ""
    private var surfaceAsks = 0
    private var editStarted = false

    var bundleID: String? = Fixtures.app
    /// What asking for the focused element answers. Nil: `surface`.
    var surfaceAnswer: FocusedSurface?
    /// Run on the first destructive event of each sequence, whichever
    /// strategy writes it.
    var duringEdit: (() -> Void)?
    var onLayout: ((String) -> Void)?

    init(screen: FakeScreen) {
        self.screen = screen
        surface = ScreenSurface(screen: screen)
        surface.onWrite = { [weak self] in self?.startEdit() }
    }

    var backspaces: Int {
        lock.lock()
        defer { lock.unlock() }
        return backspaceCount
    }

    var typed: String {
        lock.lock()
        defer { lock.unlock() }
        return typedText
    }

    /// How often the engine asked for the focused element at all.
    var surfaceRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return surfaceAsks
    }

    private func startEdit() {
        lock.lock()
        let first = !editStarted
        editStarted = true
        lock.unlock()
        if first { duringEdit?() }
    }

    private func post(_ event: CGEvent) {
        guard event.type == .keyDown else { return }
        if event.getIntegerValueField(.keyboardEventKeycode) == Int64(Keycode.delete) {
            startEdit()
            lock.lock()
            backspaceCount += 1
            lock.unlock()
            screen.backspace()
            return
        }
        var length = 0
        var units = [UniChar](repeating: 0, count: 128)
        event.keyboardGetUnicodeString(
            maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        let text = String(decoding: units.prefix(length), as: UTF16.self)
        lock.lock()
        typedText += text
        lock.unlock()
        screen.append(text)
    }

    func make() -> FixEngine.Machine {
        FixEngine.Machine(
            post: { [weak self] in self?.post($0) },
            // Asked first thing in every sequence, so it marks where one
            // begins.
            modifierFlags: { [weak self] in
                self?.lock.lock()
                self?.editStarted = false
                self?.lock.unlock()
                return []
            },
            cachedBundleID: { [weak self] in self?.bundleID },
            currentBundleID: { [weak self] in self?.bundleID },
            selectLayout: { [weak self] layoutID in
                self?.screen.select(layoutID)
                self?.onLayout?(layoutID)
                return nil
            },
            focusedSurface: { [weak self] in
                guard let self else { return .unavailable }
                self.lock.lock()
                self.surfaceAsks += 1
                self.lock.unlock()
                return self.surfaceAnswer ?? .surface(self.surface)
            })
    }
}

// MARK: - Layouts

/// The committed `uchr` snapshot, as the flip paths need it.
///
/// `DodomaCoreTests` loads the same file through `LayoutFixtures`, but one test
/// target cannot import another and the JSON is a resource of that target's
/// bundle, so it is read off the source tree here. `#filePath` is what makes
/// that work under both `swift test` and Xcode, whose working directories
/// differ.
enum HarnessLayouts {
    static let url =
        URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/DodomaAppTests
        .deletingLastPathComponent()  // Tests
        .appendingPathComponent("DodomaCoreTests/Fixtures/layout-tables.json")

    /// Nil when the snapshot is missing or malformed. Tests that need it say
    /// so once, rather than failing with a decoding error each.
    static let pair: (english: KeyboardLayout, arabic: KeyboardLayout)? = {
        guard
            let data = try? Data(contentsOf: url),
            let fixtures = try? JSONDecoder().decode([LayoutFixture].self, from: data),
            let english = fixtures.first(where: { $0.sourceID == Fixtures.english })?.makeLayout(),
            let arabic = fixtures.first(where: { $0.sourceID == Fixtures.arabic })?.makeLayout()
        else { return nil }
        return (english, arabic)
    }()

    static func layout(_ sourceID: String) -> KeyboardLayout? {
        guard let pair else { return nil }
        if sourceID == pair.english.sourceID { return pair.english }
        if sourceID == pair.arabic.sourceID { return pair.arabic }
        return nil
    }
}

// MARK: - Fixtures

enum Fixtures {
    static let app = "com.apple.TextEdit"
    static let otherApp = "com.tinyspeck.slackmacgap"

    static let english = "com.apple.keylayout.ABC"
    static let arabic = "com.apple.keylayout.Arabic"

    /// `hgsghl ` → `السلام `, the canonical fix, trailing separator and all.
    static let fix = Fix(
        deleteCount: 7,
        insertText: "السلام ",
        targetLayoutID: arabic,
        sourceLayoutID: english,
        replacedText: "hgsghl ",
        capsMode: .asTyped)

    /// A second, different fix, for the tests about replacement.
    static let otherFix = Fix(
        deleteCount: 4,
        insertText: "ودك ",
        targetLayoutID: arabic,
        sourceLayoutID: english,
        replacedText: "l,;a",
        capsMode: .asTyped)

    /// A caret read that matches `fix`: the typed text is what is on screen.
    static let caretBeforeFix = CaretRead.value("please send hgsghl ")
    /// A caret read that matches the *inverse* of `fix`: the correction is on
    /// screen, which is what an undo verifies against.
    static let caretAfterFix = CaretRead.value("please send السلام ")
}

extension CGEventFlags {
    /// The inverse of the tap's conversion, for keys the harness types.
    init(_ flags: KeyFlags) {
        var result: CGEventFlags = []
        if flags.contains(.shift) { result.insert(.maskShift) }
        if flags.contains(.control) { result.insert(.maskControl) }
        if flags.contains(.option) { result.insert(.maskAlternate) }
        if flags.contains(.command) { result.insert(.maskCommand) }
        if flags.contains(.capsLock) { result.insert(.maskAlphaShift) }
        if flags.contains(.fn) { result.insert(.maskSecondaryFn) }
        self = result
    }
}
