import Foundation

/// Monotonic nanoseconds since boot.
///
/// Never the wall clock: an NTP step or a clock change in the middle of a
/// correction would turn a sample into a negative number or into a minute.
public enum LatencyClock {
    public static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
}

/// Which way a correction reached the screen.
public enum LatencyPath: String, Codable, CaseIterable, Sendable {
    case automatic
    case acceptedSuggestion
    case undo
    case flipSelection
    case flipTypedRun
}

/// What started the attempt.
public enum LatencyTrigger: String, Codable, CaseIterable, Sendable {
    /// The one-second quiet period.
    case idle
    /// The fast trigger: `WordBoundary.quietPeriod` after the last key, once
    /// a space has finished a word.
    case boundary
    /// The second look, `TypingSession.settledDelay` after the last key.
    case settled
    /// The user asked by name: an accept, an undo, a flip.
    case command
}

/// The points an attempt passes through. Not every path passes every one.
public enum LatencyStage: String, Codable, CaseIterable, Sendable {
    case lastKey
    case boundary
    case requested
    case triggerFired
    case detectorStart
    case detectorEnd
    case spellingStart
    case spellingEnd
    case gateQueued
    case gateAnswered
    case editStart
    /// Whole swap: every precondition held.
    case swapChecked
    /// Whole swap: the replacement was written.
    case swapWritten
    case editEnd
    case layoutConfirmed
    case ready
}

/// How the decision the fast trigger acted on was reached.
public enum LatencyVerdictSource: String, Codable, CaseIterable, Sendable {
    /// Computed while the user typed, for exactly the buffer the trigger found.
    case cached
    /// Computed when the trigger fired, because nothing cached matched.
    case computed
}

/// What wrote the edit. The stages from `editStart` to `layoutConfirmed` mean
/// the same thing whichever strategy ran, so a new one is a new case here and
/// nothing else.
public enum LatencyEditStrategy: String, Codable, CaseIterable, Sendable {
    /// Paced backspaces, then the replacement typed or pasted.
    case keystrokeBurst
    /// One verified accessibility replacement of the span. See `WholeSwap`.
    case wholeSwap
}

public enum LatencyOutcome: String, Codable, CaseIterable, Sendable {
    case applied
    /// Ended in a card rather than an edit.
    case suggested
    /// Input arrived after the decision, so acting on it would have been
    /// acting on text that had moved.
    case refusedStale
    /// A safeguard or the injector said no for any other reason.
    case refusedOther
    /// Never reached an outcome: superseded, or the pipeline stopped.
    case abandoned

    public var label: String {
        switch self {
        case .applied: return "applied"
        case .suggested: return "suggested"
        case .refusedStale: return "refused-stale"
        case .refusedOther: return "refused-other"
        case .abandoned: return "abandoned"
        }
    }
}

/// The durations one attempt is summarised by, in milliseconds. Nil where the
/// attempt did not pass both ends of the span.
public struct LatencyDurations: Equatable, Codable, Sendable {
    /// From the moment the user started waiting — the request for a command,
    /// the last key otherwise — to the end of the edit.
    public var response: Double?
    public var boundaryToEditEnd: Double?
    public var lastKeyToEditEnd: Double?
    /// From the same origin as `response` to the first destructive event.
    public var originToEditStart: Double?
    public var detector: Double?
    public var spelling: Double?
    public var gate: Double?
    public var edit: Double?
    /// Whole swap only: the preconditions, the write, the read-back.
    public var swapChecks: Double?
    public var swapWrite: Double?
    public var swapVerify: Double?
    public var layout: Double?
    /// From the end of the edit, or of the layout switch, to the pipeline
    /// buffering again.
    public var ready: Double?

    public init(
        response: Double? = nil, boundaryToEditEnd: Double? = nil, lastKeyToEditEnd: Double? = nil,
        originToEditStart: Double? = nil, detector: Double? = nil, spelling: Double? = nil,
        gate: Double? = nil, edit: Double? = nil, swapChecks: Double? = nil,
        swapWrite: Double? = nil, swapVerify: Double? = nil, layout: Double? = nil,
        ready: Double? = nil
    ) {
        self.response = response
        self.boundaryToEditEnd = boundaryToEditEnd
        self.lastKeyToEditEnd = lastKeyToEditEnd
        self.originToEditStart = originToEditStart
        self.detector = detector
        self.spelling = spelling
        self.gate = gate
        self.edit = edit
        self.swapChecks = swapChecks
        self.swapWrite = swapWrite
        self.swapVerify = swapVerify
        self.layout = layout
        self.ready = ready
    }
}

/// The marks of one correction attempt, keyed by an ephemeral identifier.
///
/// The identifier is a process-local counter and nothing else. Nothing here
/// holds text, lengths or anything derived from either, which is what lets a
/// timeline be kept, summarised and handed to another process.
public struct LatencyTimeline: Equatable, Sendable {
    public let id: UInt64
    public var path: LatencyPath
    public let trigger: LatencyTrigger
    public private(set) var marks: [LatencyStage: UInt64] = [:]
    /// Fast trigger only.
    public var verdict: LatencyVerdictSource?
    /// Set once the edit starts; the strategy that actually wrote it.
    public var strategy: LatencyEditStrategy?
    /// The whole swap stepped aside and the burst wrote the edit.
    public var fellBack = false

    public init(id: UInt64, path: LatencyPath, trigger: LatencyTrigger) {
        self.id = id
        self.path = path
        self.trigger = trigger
    }

    /// Records `stage` unless it already has a time. The first arrival is the
    /// one that matters for every start mark, and a path that passes a stage
    /// twice — a flip asks the focused element more than once — keeps its
    /// first.
    public mutating func mark(_ stage: LatencyStage, at time: UInt64) {
        if marks[stage] == nil { marks[stage] = time }
    }

    /// Records `stage`, replacing an earlier time.
    public mutating func remark(_ stage: LatencyStage, at time: UInt64) {
        marks[stage] = time
    }

    public func time(_ stage: LatencyStage) -> UInt64? { marks[stage] }

    /// Nil unless both ends were marked in order.
    public func millis(from start: LatencyStage, to end: LatencyStage) -> Double? {
        guard let from = marks[start] else { return nil }
        return Self.millis(from: from, to: marks[end])
    }

    private static func millis(from start: UInt64?, to end: UInt64?) -> Double? {
        guard let start, let end, end >= start else { return nil }
        return Double(end - start) / 1_000_000
    }

    /// When the user started waiting. See `LatencyDurations.response`. The
    /// fast trigger runs from the last key too: a word finished, the next one
    /// begun and a pause inside it is a wait that started at the pause.
    public var origin: UInt64? {
        marks[.requested] ?? marks[.lastKey] ?? marks[.boundary]
    }

    public var durations: LatencyDurations {
        let editEnd = marks[.editEnd]
        return LatencyDurations(
            response: Self.millis(from: origin, to: editEnd),
            boundaryToEditEnd: millis(from: .boundary, to: .editEnd),
            lastKeyToEditEnd: millis(from: .lastKey, to: .editEnd),
            originToEditStart: Self.millis(from: origin, to: marks[.editStart]),
            detector: millis(from: .detectorStart, to: .detectorEnd),
            spelling: millis(from: .spellingStart, to: .spellingEnd),
            gate: millis(from: .gateQueued, to: .gateAnswered),
            edit: millis(from: .editStart, to: .editEnd),
            swapChecks: millis(from: .editStart, to: .swapChecked),
            swapWrite: millis(from: .swapChecked, to: .swapWritten),
            swapVerify: millis(from: .swapWritten, to: .editEnd),
            layout: millis(from: .editEnd, to: .layoutConfirmed),
            ready: Self.millis(from: marks[.layoutConfirmed] ?? editEnd, to: marks[.ready]))
    }
}

/// One finished attempt, as the recorder keeps it.
public struct LatencySample: Equatable, Sendable {
    public let path: LatencyPath
    public let trigger: LatencyTrigger
    public let outcome: LatencyOutcome
    public let durations: LatencyDurations
    public let verdict: LatencyVerdictSource?
    public let strategy: LatencyEditStrategy?
    public let fellBack: Bool

    public init(
        path: LatencyPath, trigger: LatencyTrigger, outcome: LatencyOutcome,
        durations: LatencyDurations, verdict: LatencyVerdictSource? = nil,
        strategy: LatencyEditStrategy? = nil, fellBack: Bool = false
    ) {
        self.path = path
        self.trigger = trigger
        self.outcome = outcome
        self.durations = durations
        self.verdict = verdict
        self.strategy = strategy
        self.fellBack = fellBack
    }
}

/// The last few hundred attempts, in memory only.
///
/// A ring rather than a growing list so that leaving it on costs a fixed
/// amount whatever the uptime, and so that the summary describes recent
/// behaviour rather than an average over days. Never written anywhere: the
/// process ending is the retention policy.
///
/// Recorded from the pipeline's queue and read from the single-instance port's
/// callback, hence the lock.
public final class LatencyRecorder: @unchecked Sendable {
    public static let defaultCapacity = 256

    public let capacity: Int
    private let lock = NSLock()
    private var ring: [LatencySample] = []
    /// Where the next sample goes once the ring is full.
    private var next = 0
    /// Detector durations of the passes run while the user types, in
    /// milliseconds. Kept apart from the attempts: most of them are never
    /// acted on, and they would swamp every other figure.
    private var speculative: [Double] = []
    private var nextSpeculative = 0

    public init(capacity: Int = LatencyRecorder.defaultCapacity) {
        self.capacity = max(1, capacity)
        ring.reserveCapacity(self.capacity)
    }

    public func record(_ timeline: LatencyTimeline, outcome: LatencyOutcome) {
        record(
            LatencySample(
                path: timeline.path, trigger: timeline.trigger, outcome: outcome,
                durations: timeline.durations, verdict: timeline.verdict,
                strategy: timeline.strategy, fellBack: timeline.fellBack))
    }

    public func recordSpeculation(millis: Double) {
        lock.lock()
        if speculative.count < capacity {
            speculative.append(millis)
        } else {
            speculative[nextSpeculative] = millis
            nextSpeculative = (nextSpeculative + 1) % capacity
        }
        lock.unlock()
    }

    public var speculationMillis: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return speculative
    }

    public func record(_ sample: LatencySample) {
        lock.lock()
        if ring.count < capacity {
            ring.append(sample)
        } else {
            ring[next] = sample
            next = (next + 1) % capacity
        }
        lock.unlock()
    }

    /// Oldest first.
    public var samples: [LatencySample] {
        lock.lock()
        defer { lock.unlock() }
        guard ring.count == capacity else { return ring }
        return Array(ring[next...] + ring[..<next])
    }

    public func summary() -> LatencySummary {
        LatencySummary(samples: samples, capacity: capacity, speculation: speculationMillis)
    }
}

/// Percentiles per path and trigger, and how the attempts ended. Codable
/// because it crosses the single-instance port to `harf --latency`.
public struct LatencySummary: Codable, Equatable, Sendable {
    public struct Percentiles: Codable, Equatable, Sendable {
        public var count: Int
        public var p50: Double
        public var p95: Double
        public var p99: Double

        public init(count: Int, p50: Double, p95: Double, p99: Double) {
            self.count = count
            self.p50 = p50
            self.p95 = p95
            self.p99 = p99
        }

        /// Nil for no values.
        public init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            self.init(
                count: sorted.count,
                p50: LatencySummary.percentile(sorted, 50),
                p95: LatencySummary.percentile(sorted, 95),
                p99: LatencySummary.percentile(sorted, 99))
        }
    }

    public struct Group: Codable, Equatable, Sendable {
        public var path: LatencyPath
        public var trigger: LatencyTrigger
        public var attempts: Int
        /// Keyed by `LatencyOutcome.rawValue`.
        public var outcomes: [String: Int]
        public var response: Percentiles?
        public var originToEditStart: Percentiles?
        public var detector: Percentiles?
        public var spelling: Percentiles?
        public var gate: Percentiles?
        public var edit: Percentiles?
        public var swapWrite: Percentiles?
        public var swapVerify: Percentiles?
        public var layout: Percentiles?
        public var ready: Percentiles?
        /// Keyed by `LatencyVerdictSource.rawValue`; fast trigger only.
        public var verdicts: [String: Int]
        /// Keyed by `LatencyEditStrategy.rawValue`.
        public var strategies: [String: Int]
        /// Attempts where the whole swap stepped aside for the burst.
        public var fallbacks: Int
    }

    public var groups: [Group]
    /// Detector time of the passes run while typing.
    public var speculation: Percentiles?
    /// Keyed by `LatencyOutcome.rawValue`.
    public var outcomes: [String: Int]
    public var sampleCount: Int
    public var capacity: Int

    public var isEmpty: Bool { sampleCount == 0 && speculation == nil }

    public init(samples: [LatencySample], capacity: Int, speculation: [Double] = []) {
        self.capacity = capacity
        sampleCount = samples.count
        outcomes = Self.count(samples)
        self.speculation = Percentiles(speculation)

        var groups: [Group] = []
        for path in LatencyPath.allCases {
            for trigger in LatencyTrigger.allCases {
                let members = samples.filter { $0.path == path && $0.trigger == trigger }
                guard !members.isEmpty else { continue }
                func stat(_ value: (LatencyDurations) -> Double?) -> Percentiles? {
                    Percentiles(members.compactMap { value($0.durations) })
                }
                groups.append(
                    Group(
                        path: path, trigger: trigger, attempts: members.count,
                        outcomes: Self.count(members),
                        response: stat(\.response),
                        originToEditStart: stat(\.originToEditStart),
                        detector: stat(\.detector),
                        spelling: stat(\.spelling),
                        gate: stat(\.gate),
                        edit: stat(\.edit),
                        swapWrite: stat(\.swapWrite),
                        swapVerify: stat(\.swapVerify),
                        layout: stat(\.layout),
                        ready: stat(\.ready),
                        verdicts: Self.tally(members.compactMap(\.verdict?.rawValue)),
                        strategies: Self.tally(members.compactMap(\.strategy?.rawValue)),
                        fallbacks: members.filter(\.fellBack).count))
            }
        }
        self.groups = groups
    }

    private static func tally(_ keys: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for key in keys { counts[key, default: 0] += 1 }
        return counts
    }

    private static func count(_ samples: [LatencySample]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for outcome in LatencyOutcome.allCases { counts[outcome.rawValue] = 0 }
        for sample in samples { counts[sample.outcome.rawValue, default: 0] += 1 }
        return counts
    }

    /// Nearest-rank percentile of an ascending list. The smallest value that
    /// at least `p` percent of the list is at or below, so it is always a value
    /// that was actually measured.
    public static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    // MARK: - Rendering

    public static let emptyText =
        "No correction has been timed since Harf started. Samples are kept in memory only, "
        + "so a restart clears them."

    /// What `harf --latency` prints.
    public func rendered() -> String {
        guard !isEmpty else { return Self.emptyText }
        var lines: [String] = [
            "Correction latency: the last \(sampleCount) attempts (kept in memory, at most "
                + "\(capacity); a restart clears them)",
            "",
            "  response runs from the last key (idle, settled, boundary) or the request",
            "  (command) to the end of the edit; boundary is the fast trigger. Times in ms.",
            "",
        ]
        for group in groups {
            lines.append(
                "  \(group.path.rawValue) · \(group.trigger.rawValue)   \(group.attempts) "
                    + "attempt\(group.attempts == 1 ? "" : "s")   "
                    + Self.outcomeLine(group.outcomes))
            let rows: [(String, Percentiles?)] = [
                ("response", group.response),
                ("to edit start", group.originToEditStart),
                ("detector", group.detector),
                ("spelling ask", group.spelling),
                ("accessibility", group.gate),
                ("edit", group.edit),
                ("swap write", group.swapWrite),
                ("swap verify", group.swapVerify),
                ("layout switch", group.layout),
                ("ready again", group.ready),
            ]
            for (name, stat) in rows {
                guard let stat else { continue }
                lines.append(Self.row(name, stat))
            }
            if !group.verdicts.isEmpty {
                lines.append(
                    "      verdict       "
                        + LatencyVerdictSource.allCases
                        .map { "\($0.rawValue) \(group.verdicts[$0.rawValue] ?? 0)" }
                        .joined(separator: ", "))
            }
            if !group.strategies.isEmpty {
                lines.append(
                    "      edit by       "
                        + group.strategies.sorted { $0.key < $1.key }
                        .map { "\($0.key) \($0.value)" }
                        .joined(separator: ", ")
                        + (group.fallbacks > 0 ? " (whole swap fell back \(group.fallbacks))" : ""))
            }
            lines.append("")
        }
        if let speculation {
            lines.append("  detector while typing (with fastBoundary on)")
            lines.append(Self.row("detector", speculation))
            lines.append("")
        }
        lines.append("  outcomes  " + Self.outcomeLine(outcomes))
        return lines.joined(separator: "\n")
    }

    private static func row(_ name: String, _ stat: Percentiles) -> String {
        "      \(name.padding(toLength: 14, withPad: " ", startingAt: 0))"
            + "p50 \(format(stat.p50))  p95 \(format(stat.p95))  "
            + "p99 \(format(stat.p99))   n=\(stat.count)"
    }

    private static func outcomeLine(_ counts: [String: Int]) -> String {
        LatencyOutcome.allCases
            .map { "\($0.label) \(counts[$0.rawValue] ?? 0)" }
            .joined(separator: ", ")
    }

    private static func format(_ millis: Double) -> String {
        String(format: "%7.1f", millis)
    }
}
