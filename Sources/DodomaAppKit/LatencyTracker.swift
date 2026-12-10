import DodomaCore
import Foundation
import os

/// The correction attempts in flight, and the recorder each one lands in.
///
/// Marks arrive from the pipeline queue and from the injector's queue, so the
/// open timelines sit behind a lock. Every stage is also an `OSSignposter`
/// interval or event in the `latency` category, keyed by the attempt's
/// identifier, so Instruments can lay the same stages out on a timeline.
/// Nothing here carries text or lengths: only stage names and times.
final class LatencyTracker {
    /// More open attempts than this means something forgot to finish one; the
    /// oldest is recorded as abandoned rather than kept forever.
    static let maximumOpen = 8

    let recorder: LatencyRecorder
    private let lock = NSLock()
    private var open: [UInt64: Attempt] = [:]
    private var nextID: UInt64 = 0
    private let signposter = OSSignposter(subsystem: "com.ali.dodoma", category: "latency")

    private struct Attempt {
        var timeline: LatencyTimeline
        var interval: OSSignpostIntervalState
        var stages: [LatencyStage: OSSignpostIntervalState] = [:]
    }

    init(recorder: LatencyRecorder = LatencyRecorder()) {
        self.recorder = recorder
    }

    /// Opens an attempt. `earlier` carries marks that happened before anyone
    /// knew there would be an attempt — the last key, the boundary.
    func begin(
        path: LatencyPath, trigger: LatencyTrigger, earlier: [(LatencyStage, UInt64?)] = [],
        at now: UInt64 = LatencyClock.now()
    ) -> UInt64 {
        lock.lock()
        nextID &+= 1
        if nextID == 0 { nextID = 1 }
        let id = nextID
        var timeline = LatencyTimeline(id: id, path: path, trigger: trigger)
        for (stage, time) in earlier {
            if let time { timeline.mark(stage, at: time) }
        }
        timeline.mark(trigger == .command ? .requested : .triggerFired, at: now)
        let interval = signposter.beginInterval("correction", id: OSSignpostID(id))
        open[id] = Attempt(timeline: timeline, interval: interval)

        var overflow: [Attempt] = []
        while open.count > Self.maximumOpen, let oldest = open.keys.min() {
            if let attempt = open.removeValue(forKey: oldest) { overflow.append(attempt) }
        }
        lock.unlock()

        for attempt in overflow { close(attempt, outcome: .abandoned) }
        return id
    }

    func mark(_ id: UInt64?, _ stage: LatencyStage, at time: UInt64 = LatencyClock.now()) {
        guard let id else { return }
        lock.lock()
        defer { lock.unlock() }
        guard var attempt = open[id] else { return }
        attempt.timeline.mark(stage, at: time)
        let signpostID = OSSignpostID(id)
        switch stage {
        case .detectorStart, .spellingStart, .gateQueued, .editStart:
            if attempt.stages[stage] == nil, let name = Self.intervalName(stage) {
                attempt.stages[stage] = signposter.beginInterval(name, id: signpostID)
            }
        case .detectorEnd, .spellingEnd, .gateAnswered, .editEnd:
            if let start = Self.start(of: stage), let name = Self.intervalName(start),
               let state = attempt.stages.removeValue(forKey: start)
            {
                signposter.endInterval(name, state)
            }
        case .layoutConfirmed:
            signposter.emitEvent("layout confirmed", id: signpostID)
        case .ready:
            signposter.emitEvent("ready", id: signpostID)
        case .swapChecked:
            signposter.emitEvent("swap checked", id: signpostID)
        case .swapWritten:
            signposter.emitEvent("swap written", id: signpostID)
        case .lastKey, .boundary, .requested, .triggerFired:
            break
        }
        open[id] = attempt
    }

    /// The answer to "which flip" arrives after the attempt has started.
    func setPath(_ id: UInt64?, _ path: LatencyPath) {
        guard let id else { return }
        lock.lock()
        open[id]?.timeline.path = path
        lock.unlock()
    }

    func setVerdict(_ id: UInt64?, _ source: LatencyVerdictSource) {
        guard let id else { return }
        lock.lock()
        open[id]?.timeline.verdict = source
        lock.unlock()
    }

    /// Marks the start of the edit and says what is writing it.
    func editStarted(
        _ id: UInt64?, by strategy: LatencyEditStrategy, at time: UInt64 = LatencyClock.now()
    ) {
        guard let id else { return }
        lock.lock()
        open[id]?.timeline.strategy = strategy
        lock.unlock()
        mark(id, .editStart, at: time)
    }

    /// The whole swap stepped aside; the burst is writing the edit.
    func fellBack(_ id: UInt64?) {
        guard let id else { return }
        lock.lock()
        open[id]?.timeline.strategy = .keystrokeBurst
        open[id]?.timeline.fellBack = true
        lock.unlock()
        signposter.emitEvent("whole swap fell back", id: OSSignpostID(id))
    }

    /// A detector pass run while the user typed, which is not an attempt.
    func recordSpeculation(millis: Double) {
        recorder.recordSpeculation(millis: millis)
        signposter.emitEvent("speculative detector pass")
    }

    func finish(_ id: UInt64?, _ outcome: LatencyOutcome) {
        guard let id else { return }
        lock.lock()
        let attempt = open.removeValue(forKey: id)
        lock.unlock()
        if let attempt { close(attempt, outcome: outcome) }
    }

    /// Not an attempt after all: the evaluation found nothing to fix.
    func discard(_ id: UInt64?) {
        guard let id else { return }
        lock.lock()
        let attempt = open.removeValue(forKey: id)
        lock.unlock()
        if let attempt { signposter.endInterval("correction", attempt.interval) }
    }

    func timeline(_ id: UInt64) -> LatencyTimeline? {
        lock.lock()
        defer { lock.unlock() }
        return open[id]?.timeline
    }

    func summary() -> LatencySummary { recorder.summary() }

    private func close(_ attempt: Attempt, outcome: LatencyOutcome) {
        for (stage, state) in attempt.stages {
            if let name = Self.intervalName(stage) { signposter.endInterval(name, state) }
        }
        signposter.endInterval("correction", attempt.interval)
        recorder.record(attempt.timeline, outcome: outcome)
    }

    private static func intervalName(_ start: LatencyStage) -> StaticString? {
        switch start {
        case .detectorStart: return "detector"
        case .spellingStart: return "spelling ask"
        case .gateQueued: return "accessibility gate"
        case .editStart: return "edit"
        default: return nil
        }
    }

    private static func start(of end: LatencyStage) -> LatencyStage? {
        switch end {
        case .detectorEnd: return .detectorStart
        case .spellingEnd: return .spellingStart
        case .gateAnswered: return .gateQueued
        case .editEnd: return .editStart
        default: return nil
        }
    }
}
