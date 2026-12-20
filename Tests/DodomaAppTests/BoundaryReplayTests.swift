import DodomaCore
import XCTest

@testable import DodomaAppKit

/// The synthetic replay corpus, `boundary-replay-v1.tsv`, typed in real time
/// through the pipeline and the real injector, against the scripted screen,
/// twice per case: under the shipped configuration — `fastBoundary` and
/// `wholeSwap` on — which is the run under test, and under the legacy one —
/// both off — for comparison. The shipped run is held to:
///
/// - (a) the settings change when and how, not what: every edit the fast
///   trigger makes is the one the idle evaluation makes on that identical
///   buffer, and a case ends with the same text on screen either way;
/// - (b) nothing the legacy run leaves alone is rewritten;
/// - (c) on a wrong-layout case the edit starts about a quiet period after the
///   last key, against about a second for the legacy run;
/// - (d) a pause inside the first word is not rewritten while it lasts;
/// - (e) a key typed during the correction is neither lost nor misplaced;
/// - (f) every edit is a whole swap, and no backspace is posted.
///
/// The cases run concurrently, each in its own harnesses, so the suite pays
/// for the longest case rather than for all of them.
final class BoundaryReplayTests: XCTestCase {
    struct Case {
        let name: String
        let layout: String
        let steps: [Step]
        let expect: String
        let fixes: Int
        let kind: String
    }

    enum Step {
        case type(String, gap: TimeInterval)
        case pause(TimeInterval)
        case during(Character)
        case focusOther
        case policy(AppPolicy)
        case secureOn
    }

    struct Run {
        var screen = ""
        var fixes: [Fix] = []
        /// The buffer each edit was made from, in step with `fixes`.
        var buffers: [[CapturedKey]] = []
        var offers: [String] = []
        var samples: [LatencySample] = []
        var heldKeyBuffered = false
        var backspaces = 0
    }

    static let corpusURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("DodomaCoreTests/Fixtures/boundary-replay-v1.tsv")

    static func loadCorpus() throws -> [Case] {
        let text = try String(contentsOf: corpusURL, encoding: .utf8)
        return try text.split(separator: "\n").compactMap { line -> Case? in
            guard !line.hasPrefix("#"), !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                return nil
            }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 6, let fixes = Int(columns[4]) else {
                throw NSError(domain: "corpus", code: 1, userInfo: [NSLocalizedDescriptionKey: String(line)])
            }
            return Case(
                name: columns[0],
                layout: columns[1] == "ar" ? Fixtures.arabic : Fixtures.english,
                steps: try columns[2].components(separatedBy: " ; ").map(parse),
                expect: columns[3].replacingOccurrences(of: "_", with: " "),
                fixes: fixes, kind: columns[5])
        }
    }

    private static func parse(_ step: String) throws -> Step {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw NSError(domain: "corpus", code: 2) }
        switch parts[0] {
        case "type":
            guard let at = parts[1].lastIndex(of: "@"), let ms = Double(parts[1][parts[1].index(after: at)...])
            else { throw NSError(domain: "corpus", code: 3) }
            return .type(
                String(parts[1][..<at]).replacingOccurrences(of: "_", with: " "), gap: ms / 1000)
        case "pause":
            return .pause((Double(parts[1]) ?? 0) / 1000)
        case "during":
            return .during(Character(parts[1]))
        case "focus":
            return .focusOther
        case "policy":
            return .policy(parts[1] == "off" ? .off : .suggestOnly)
        case "secure":
            return .secureOn
        default:
            throw NSError(domain: "corpus", code: 4, userInfo: [NSLocalizedDescriptionKey: step])
        }
    }

    /// Long enough after the last key for the idle evaluation and its apply.
    static let settle: TimeInterval = TypingSession.triggerDelay + 0.6

    /// Replays one case on a harness made on the main thread, which an app
    /// switch reads the selected input source on. Blocks the calling thread,
    /// which must not be the main one: the spelling ask, the learned-word card
    /// and the app switch hop there.
    static func replay(_ replayCase: Case, on harness: PipelineHarness) throws -> Run {
        let machine = try XCTUnwrap(harness.machine, "the replay runs the real injector")
        harness.connectScreen()
        harness.screen.reset(layout: replayCase.layout)
        let box = RunBox(Run())
        let during = DuringBox()
        // At the first destructive event of each edit: what the buffer held
        // when the edit was decided, and then the key the case types into it.
        machine.duringEdit = { [weak harness] in
            guard let harness else { return }
            let pipeline = harness.pipeline
            box.noteBuffer(pipeline.queue.sync { pipeline.bufferKeys })
            during.type?()
        }

        for step in replayCase.steps {
            switch step {
            case .type(let text, let gap):
                // A trace is keys pressed, not text: the same keys after a
                // fix has switched the layout produce the other language.
                try harness.tapType(text, gap: gap, keysFrom: replayCase.layout)
            case .pause(let seconds):
                Thread.sleep(forTimeInterval: seconds)
            case .during(let character):
                let layout = try XCTUnwrap(HarnessLayouts.layout(replayCase.layout))
                let key = try XCTUnwrap(
                    InverseKeymap.keys(for: String(character), layout: layout, keyboardType: 0)?.first)
                var typed = false
                during.type = { [weak harness] in
                    guard !typed else { return }
                    typed = true
                    harness?.tapKey(keycode: key.keycode, flags: key.flags)
                }
            case .focusOther:
                DispatchQueue.main.sync { harness.activate(Fixtures.otherApp) }
            case .policy(let policy):
                harness.settings.setPolicy(policy, for: Fixtures.app)
                harness.pipeline.apply(harness.settings.settings)
                harness.drain()
            case .secureOn:
                harness.secureInput.set(true)
                harness.pipeline.setSecureInput(true)
                harness.drain()
            }
        }
        Thread.sleep(forTimeInterval: settle)
        harness.drain()

        var run = box.run
        run.fixes = harness.applied.map(\.fix)
        run.backspaces = machine.backspaces
        run.screen = harness.screen.text
        run.offers = harness.offers.map(\.insertText)
        run.samples = harness.latencySamples
        run.heldKeyBuffered = !harness.buffer.text.isEmpty
        return run
    }

    final class RunBox {
        private let lock = NSLock()
        private var value: Run

        init(_ run: Run) { value = run }

        var run: Run {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func noteBuffer(_ buffer: [CapturedKey]) {
            lock.lock()
            value.buffers.append(buffer)
            lock.unlock()
        }
    }

    /// The key a case types in the middle of a correction, once set.
    final class DuringBox {
        var type: (() -> Void)?
    }

    /// What the idle evaluation decides about `keys`, judged from scratch.
    static func idleDecision(on keys: [CapturedKey]) throws -> Decision? {
        let pair = try XCTUnwrap(HarnessLayouts.pair)
        let session = TypingSession(frontmostBundleID: Fixtures.app)
        var clock = Date().timeIntervalSinceReferenceDate
        for key in keys {
            clock += 0.01
            _ = session.handle(
                .key(
                    CapturedKey(
                        keycode: key.keycode, flags: key.flags, producedText: key.producedText,
                        keyboardType: key.keyboardType, timestamp: clock)))
        }
        let detector = Detector(englishLayout: pair.english, arabicLayout: pair.arabic)
        let settings = AppSettings.defaults
        return session.evaluate(
            detector: detector, policy: .normal, aggressiveness: settings.aggressiveness,
            confidentScore: settings.confidentScore, trailingTokenSettled: false)?.decision
    }

    func testTheCorpusReplaysTheSameWithTheFlagOnAndOff() throws {
        try XCTSkipIf(HarnessLayouts.pair == nil, "the committed layout tables are missing")
        let corpus = try Self.loadCorpus()
        XCTAssertGreaterThanOrEqual(corpus.count, 15)

        let started = Date()
        let lock = NSLock()
        var results: [String: (legacy: Run, shipped: Run)] = [:]
        var failures: [String] = []
        let done = expectation(description: "every case replayed")
        done.expectedFulfillmentCount = corpus.count
        for replayCase in corpus {
            let harnesses = (
                legacy: PipelineHarness(realInjector: true, configuration: .legacy),
                shipped: PipelineHarness(realInjector: true, configuration: .shipped))
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let shipped = try Self.replay(replayCase, on: harnesses.shipped)
                    let legacy = try Self.replay(replayCase, on: harnesses.legacy)
                    lock.lock()
                    results[replayCase.name] = (legacy, shipped)
                    lock.unlock()
                } catch {
                    lock.lock()
                    failures.append("\(replayCase.name): \(error)")
                    lock.unlock()
                }
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 90)
        print("boundary replay: \(corpus.count) cases in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
        XCTAssertEqual(failures, [])

        for replayCase in corpus {
            guard let (legacy, shipped) = results[replayCase.name] else {
                XCTFail("\(replayCase.name) did not finish")
                continue
            }
            check(replayCase, off: legacy, on: shipped)
        }
    }

    private func check(_ replayCase: Case, off: Run, on: Run) {
        let name = replayCase.name
        let typesDuringBurst = replayCase.steps.contains {
            if case .during = $0 { return true }
            return false
        }

        XCTAssertEqual(on.screen, replayCase.expect, "\(name): the text left on screen")
        XCTAssertEqual(on.fixes.count, replayCase.fixes, "\(name): corrections under the shipped settings")

        // (a) Same buffer, same decision, same edit.
        for (fix, buffer) in zip(on.fixes, on.buffers) {
            let decision = try? Self.idleDecision(on: buffer)
            XCTAssertEqual(decision, .autoApply(fix), "\(name): the idle pass on that buffer")
        }
        if !typesDuringBurst {
            XCTAssertEqual(on.screen, off.screen, "\(name): the settings change when, not what")
            XCTAssertEqual(on.offers, off.offers, "\(name): the same cards, from the idle pass")
        }

        // (b) Nothing the legacy run leaves alone is rewritten.
        if off.fixes.isEmpty || replayCase.kind == "none" {
            XCTAssertTrue(on.fixes.isEmpty, "\(name): rewritten only under the shipped settings")
        }

        // (c) Boundary to edit start.
        if replayCase.kind == "wrong" {
            let quiet = WordBoundary.quietPeriod * 1000
            let fast = on.samples.first { $0.outcome == .applied }
            XCTAssertEqual(fast?.trigger, .boundary, "\(name): the fast trigger made the edit")
            if let toEdit = fast?.durations.originToEditStart {
                XCTAssertGreaterThanOrEqual(toEdit, quiet, name)
                XCTAssertLessThan(toEdit, quiet + 300, "\(name): a quiet period plus overhead")
            }
            let idle = off.samples.first { $0.outcome == .applied }
            XCTAssertEqual(idle?.trigger, .idle, name)
            if let toEdit = idle?.durations.originToEditStart {
                XCTAssertGreaterThanOrEqual(
                    toEdit, TypingSession.triggerDelay * 1000, "\(name): a second under the legacy settings")
            }
        }

        // (d) The first edit comes after the first word is
        // finished, never during the pause inside it.
        if name == "pause-inside-first-word" {
            XCTAssertEqual(on.fixes.first?.replacedText, "hgsghl ", name)
        }

        // (e) The key typed mid-correction is on screen after the correction
        // and in the buffer, not lost and not inside it.
        if typesDuringBurst {
            XCTAssertTrue(on.heldKeyBuffered, "\(name): the held key was buffered as typing")
        }

        // (f) Written in one step every time, by the strategy the timeline
        // says wrote it.
        XCTAssertEqual(on.buffers.count, on.fixes.count, "\(name): one buffer per edit")
        XCTAssertEqual(on.backspaces, 0, "\(name): every edit was a whole swap")
        for sample in on.samples where sample.outcome == .applied {
            XCTAssertEqual(sample.strategy, .wholeSwap, "\(name): the strategy that ran")
        }
    }
}
