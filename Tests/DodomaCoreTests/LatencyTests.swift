import XCTest

@testable import DodomaCore

/// The pure half of the latency instrumentation: durations from injected
/// timestamps, percentiles over known data, the ring's bound and the summary
/// `harf --latency` prints.
final class LatencyTests: XCTestCase {
    private static let ms: UInt64 = 1_000_000

    private func timeline(
        trigger: LatencyTrigger = .boundary, _ marks: [LatencyStage: UInt64]
    ) -> LatencyTimeline {
        var timeline = LatencyTimeline(id: 1, path: .automatic, trigger: trigger)
        for (stage, time) in marks { timeline.mark(stage, at: time) }
        return timeline
    }

    // MARK: - Durations

    func testDurationsAreTheDistancesBetweenTheirMarks() {
        let ms = Self.ms
        let durations = timeline([
            .lastKey: 1_000 * ms, .boundary: 1_010 * ms, .triggerFired: 1_090 * ms,
            .detectorStart: 1_091 * ms, .detectorEnd: 1_094 * ms, .gateQueued: 1_095 * ms,
            .gateAnswered: 1_120 * ms, .editStart: 1_121 * ms, .editEnd: 1_181 * ms,
            .layoutConfirmed: 1_201 * ms, .ready: 1_321 * ms,
        ]).durations

        XCTAssertEqual(durations.response, 181, "from the last key")
        XCTAssertEqual(durations.boundaryToEditEnd, 171)
        XCTAssertEqual(durations.lastKeyToEditEnd, 181)
        XCTAssertEqual(durations.originToEditStart, 121)
        XCTAssertEqual(durations.detector, 3)
        XCTAssertEqual(durations.gate, 25)
        XCTAssertEqual(durations.edit, 60)
        XCTAssertEqual(durations.layout, 20)
        XCTAssertEqual(durations.ready, 120)
        XCTAssertNil(durations.spelling, "never asked")
    }

    /// The user starts waiting at the last key — the fast trigger included,
    /// since a pause inside the next word is a wait that began at the pause —
    /// or at the request, for a command.
    func testTheOriginIsTheRequestThenTheLastKeyThenTheBoundary() {
        let ms = Self.ms
        let idle = timeline(trigger: .idle, [.lastKey: 0, .editEnd: 1_200 * ms])
        XCTAssertEqual(idle.durations.response, 1_200)
        XCTAssertNil(idle.durations.boundaryToEditEnd)

        let midWord = timeline([
            .boundary: 0, .lastKey: 400 * ms, .triggerFired: 700 * ms, .editEnd: 760 * ms,
        ])
        XCTAssertEqual(midWord.durations.response, 360)
        XCTAssertEqual(midWord.durations.boundaryToEditEnd, 760)

        var command = LatencyTimeline(id: 2, path: .undo, trigger: .command)
        command.mark(.lastKey, at: 0)
        command.mark(.requested, at: 5_000 * ms)
        command.mark(.editEnd, at: 5_040 * ms)
        XCTAssertEqual(command.durations.response, 40)
    }

    /// A spelling fix keeps the layout, so the ready time runs from the end of
    /// the edit.
    func testReadyRunsFromTheEditWhenNoLayoutWasConfirmed() {
        let ms = Self.ms
        let durations = timeline([.editEnd: 100 * ms, .ready: 220 * ms]).durations
        XCTAssertNil(durations.layout)
        XCTAssertEqual(durations.ready, 120)
    }

    func testAnEndBeforeItsStartIsNotADuration() {
        XCTAssertNil(timeline([.editStart: 10 * Self.ms, .editEnd: 5 * Self.ms]).durations.edit)
    }

    func testTheFirstMarkWinsAndARemarkReplacesIt() {
        var timeline = LatencyTimeline(id: 1, path: .flipSelection, trigger: .command)
        timeline.mark(.gateQueued, at: 10)
        timeline.mark(.gateQueued, at: 20)
        XCTAssertEqual(timeline.time(.gateQueued), 10)
        timeline.remark(.gateQueued, at: 30)
        XCTAssertEqual(timeline.time(.gateQueued), 30)
    }

    // MARK: - Percentiles

    func testNearestRankPercentilesOnKnownData() {
        let values = (1...100).map(Double.init)
        XCTAssertEqual(LatencySummary.percentile(values, 50), 50)
        XCTAssertEqual(LatencySummary.percentile(values, 95), 95)
        XCTAssertEqual(LatencySummary.percentile(values, 99), 99)
        XCTAssertEqual(LatencySummary.percentile([7], 99), 7)
        XCTAssertEqual(LatencySummary.percentile([1, 2, 3, 4], 50), 2)
        XCTAssertEqual(LatencySummary.percentile([1, 2, 3, 4], 95), 4)
    }

    func testPercentilesSortTheirInput() throws {
        let stat = try XCTUnwrap(LatencySummary.Percentiles([30, 10, 20]))
        XCTAssertEqual(stat.count, 3)
        XCTAssertEqual(stat.p50, 20)
        XCTAssertEqual(stat.p99, 30)
        XCTAssertNil(LatencySummary.Percentiles([]))
    }

    // MARK: - The recorder

    func testTheRingKeepsOnlyTheNewestSamples() {
        let recorder = LatencyRecorder(capacity: 3)
        for index in 1...5 {
            recorder.record(sample(response: Double(index)))
        }
        XCTAssertEqual(recorder.samples.map(\.durations.response), [3, 4, 5])
        XCTAssertEqual(recorder.summary().sampleCount, 3)
    }

    func testTheDefaultRingHoldsAFewHundred() {
        let recorder = LatencyRecorder()
        for _ in 0..<(LatencyRecorder.defaultCapacity + 50) {
            recorder.record(sample(response: 1))
        }
        XCTAssertEqual(recorder.samples.count, LatencyRecorder.defaultCapacity)
        XCTAssertGreaterThanOrEqual(LatencyRecorder.defaultCapacity, 100)
        XCTAssertLessThanOrEqual(LatencyRecorder.defaultCapacity, 1000)
    }

    func testTheSummaryGroupsByPathAndTriggerAndCountsOutcomes() throws {
        let recorder = LatencyRecorder()
        recorder.record(sample(trigger: .boundary, outcome: .applied, response: 80))
        recorder.record(sample(trigger: .boundary, outcome: .applied, response: 120))
        recorder.record(sample(trigger: .boundary, outcome: .refusedStale, response: nil))
        recorder.record(sample(trigger: .idle, outcome: .applied, response: 1_100))
        recorder.record(sample(path: .undo, trigger: .command, outcome: .refusedOther))

        let summary = recorder.summary()
        XCTAssertEqual(summary.sampleCount, 5)
        XCTAssertEqual(summary.outcomes["applied"], 3)
        XCTAssertEqual(summary.outcomes["refusedStale"], 1)
        XCTAssertEqual(summary.outcomes["refusedOther"], 1)
        XCTAssertEqual(summary.outcomes["abandoned"], 0)

        let boundary = try XCTUnwrap(
            summary.groups.first { $0.path == .automatic && $0.trigger == .boundary })
        XCTAssertEqual(boundary.attempts, 3)
        XCTAssertEqual(boundary.response?.count, 2, "the stale attempt never reached an edit")
        XCTAssertEqual(boundary.response?.p50, 80)
        XCTAssertEqual(boundary.response?.p99, 120)
        XCTAssertEqual(summary.groups.count, 3)
    }

    func testAnEmptySummarySaysSoPlainly() {
        let summary = LatencyRecorder().summary()
        XCTAssertTrue(summary.isEmpty)
        XCTAssertTrue(summary.groups.isEmpty)
        XCTAssertEqual(summary.rendered(), LatencySummary.emptyText)
        XCTAssertTrue(summary.rendered().contains("No correction has been timed"))
    }

    func testTheRenderedSummaryNamesEachGroupAndItsPercentiles() {
        let recorder = LatencyRecorder()
        recorder.record(sample(trigger: .boundary, outcome: .applied, response: 90))
        let text = recorder.summary().rendered()
        XCTAssertTrue(text.contains("automatic · boundary"))
        XCTAssertTrue(text.contains("response"))
        XCTAssertTrue(text.contains("p95"))
        XCTAssertTrue(text.contains("applied 1"))
        XCTAssertTrue(text.contains("refused-stale 0"))
    }

    /// The summary crosses the single-instance port as JSON.
    func testVerdictSourcesAndEditStrategiesAreCountedPerGroup() throws {
        let recorder = LatencyRecorder()
        var timeline = LatencyTimeline(id: 1, path: .automatic, trigger: .boundary)
        timeline.verdict = .cached
        timeline.strategy = .keystrokeBurst
        recorder.record(timeline, outcome: .applied)
        timeline.verdict = .computed
        recorder.record(timeline, outcome: .applied)
        recorder.record(timeline, outcome: .applied)

        let group = try XCTUnwrap(recorder.summary().groups.first)
        XCTAssertEqual(group.verdicts, ["cached": 1, "computed": 2])
        XCTAssertEqual(group.strategies, ["keystrokeBurst": 3])
        let text = recorder.summary().rendered()
        XCTAssertTrue(text.contains("cached 1, computed 2"), text)
        XCTAssertTrue(text.contains("keystrokeBurst 3"), text)
    }

    /// The whole swap's own stages, and the fallbacks that ended as a burst.
    func testWholeSwapStagesAndFallbacksAreRecorded() throws {
        var swapped = LatencyTimeline(id: 1, path: .automatic, trigger: .idle)
        swapped.mark(.requested, at: 0)
        swapped.mark(.editStart, at: 10_000_000)
        swapped.mark(.swapChecked, at: 12_000_000)
        swapped.mark(.swapWritten, at: 15_000_000)
        swapped.mark(.editEnd, at: 19_000_000)
        swapped.strategy = .wholeSwap
        XCTAssertEqual(swapped.durations.swapChecks, 2)
        XCTAssertEqual(swapped.durations.swapWrite, 3)
        XCTAssertEqual(swapped.durations.swapVerify, 4)
        XCTAssertEqual(swapped.durations.edit, 9)

        var fellBack = LatencyTimeline(id: 2, path: .automatic, trigger: .idle)
        fellBack.mark(.editStart, at: 0)
        fellBack.mark(.editEnd, at: 50_000_000)
        fellBack.strategy = .keystrokeBurst
        fellBack.fellBack = true
        XCTAssertNil(fellBack.durations.swapWrite)

        let recorder = LatencyRecorder()
        recorder.record(swapped, outcome: .applied)
        recorder.record(fellBack, outcome: .applied)
        let group = try XCTUnwrap(recorder.summary().groups.first)
        XCTAssertEqual(group.strategies, ["keystrokeBurst": 1, "wholeSwap": 1])
        XCTAssertEqual(group.fallbacks, 1)
        XCTAssertEqual(group.swapWrite?.count, 1)
        let text = recorder.summary().rendered()
        XCTAssertTrue(text.contains("whole swap fell back 1"), text)
        XCTAssertTrue(text.contains("swap write"), text)

        let decoded = try JSONDecoder().decode(
            LatencySummary.self, from: JSONEncoder().encode(recorder.summary()))
        XCTAssertEqual(decoded.groups.first?.fallbacks, 1)
    }

    /// Passes run while typing are summarised on their own, and bounded like
    /// the attempts.
    func testSpeculativeDetectorTimesAreKeptApart() throws {
        let recorder = LatencyRecorder(capacity: 4)
        for millis in [0.2, 0.4, 0.6, 0.8, 1.0, 1.2] { recorder.recordSpeculation(millis: millis) }
        XCTAssertEqual(recorder.speculationMillis.count, 4)
        let summary = recorder.summary()
        XCTAssertEqual(summary.sampleCount, 0, "not attempts")
        XCTAssertEqual(summary.speculation?.count, 4)
        XCTAssertEqual(summary.speculation?.p99, 1.2)
        XCTAssertTrue(summary.rendered().contains("detector while typing"))
    }

    func testTheSummaryRoundTripsThroughJSON() throws {
        let recorder = LatencyRecorder()
        recorder.recordSpeculation(millis: 0.5)
        recorder.record(sample(trigger: .idle, outcome: .applied, response: 1_050))
        let summary = recorder.summary()
        let data = try JSONEncoder().encode(summary)
        XCTAssertEqual(try JSONDecoder().decode(LatencySummary.self, from: data), summary)
    }

    func testTheMonotonicClockMovesForward() {
        let first = LatencyClock.now()
        let second = LatencyClock.now()
        XCTAssertGreaterThanOrEqual(second, first)
    }

    private func sample(
        path: LatencyPath = .automatic, trigger: LatencyTrigger = .boundary,
        outcome: LatencyOutcome = .applied, response: Double? = 1
    ) -> LatencySample {
        LatencySample(
            path: path, trigger: trigger, outcome: outcome,
            durations: LatencyDurations(response: response))
    }
}
