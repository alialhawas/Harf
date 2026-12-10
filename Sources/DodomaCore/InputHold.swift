import Foundation

/// A keyboard event the tap held back, as plain values: CoreGraphics is not
/// allowed in this module, and a value can be re-created under whatever layout
/// is selected when it is let go.
public struct HeldInput: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case keyDown
        case keyUp
        case flagsChanged
    }

    public let kind: Kind
    public let keycode: UInt16
    /// The raw `CGEventFlags` bits, carried through untouched.
    public let flags: UInt64
    public let isAutorepeat: Bool
    public let keyboardType: UInt32

    public init(
        kind: Kind, keycode: UInt16, flags: UInt64 = 0, isAutorepeat: Bool = false,
        keyboardType: UInt32 = 0
    ) {
        self.kind = kind
        self.keycode = keycode
        self.flags = flags
        self.isAutorepeat = isAutorepeat
        self.keyboardType = keyboardType
    }
}

/// Holds the user's keystrokes back while a correction is being written, and
/// lets them go afterwards, in the order they arrived.
///
/// Without it a keystroke typed during the backspace burst reaches the
/// application between Harf's own events — the burst then deletes it, or the
/// insertion lands on the wrong side of it — and the pipeline drops it from
/// the buffer because a fix is in flight. With the one-second trigger that is
/// rare; with a pass 80 ms after a space the user is usually already typing
/// the next word, so it is the common case.
///
/// Nothing is ever dropped. Every event offered while a hold is engaged is
/// kept and posted again, in order, by `post`. Key-downs, key-ups and modifier
/// changes are all held together, so a key whose down was held never has its
/// up delivered first, and vice versa. A hold ends at the first of:
///
/// - `release`, which the pipeline calls once the edit and the layout switch
///   have finished, or at once when the apply failed;
/// - `maximumDuration` after it was engaged;
/// - `maximumEvents` held events;
/// - a chord (⌘ or ⌃): released together with everything before it, so the
///   chord is never reordered and the stale-input checks see it;
/// - `interrupt`, for what cannot be held (a click) and for the tap being
///   disabled or stopped.
///
/// Once a hold ends, events that arrive while the held ones are still being
/// posted are queued behind them rather than passed, or a fresh keystroke
/// would overtake older ones on their way back.
///
/// The tap calls `offer` on its own thread for every event, so `offer` takes
/// one lock and does no work beyond an append.
public final class InputHold: @unchecked Sendable {
    /// Long enough for a typical boundary correction — a few words of
    /// backspaces, the insertion, the layout confirmation and the apply tail —
    /// and short enough that a stuck hold costs the user under a second of
    /// delayed typing rather than lost typing.
    public static let maximumDuration: TimeInterval = 1.0
    public static let maximumEvents = 64

    public enum Disposition: Equatable {
        case pass
        case hold
    }

    /// One engagement. Releasing a ticket that is no longer current does
    /// nothing, so a late release cannot cut a newer hold short.
    public struct Ticket: Equatable, Sendable {
        public let generation: UInt64
    }

    public enum Engagement: Equatable {
        case engaged(Ticket)
        /// The tap is not set up to hold: nothing is held, and the apply runs
        /// as it always has.
        case unavailable
        /// Events from an earlier hold are still being posted. They are user
        /// input that has not reached the screen yet, so the caller must treat
        /// its verification as stale.
        case busy
    }

    /// Why a hold ended, for the log.
    public enum ReleaseCause: String, Equatable, Sendable {
        case released, timeout, count, chord, interrupted
    }

    public struct Environment {
        /// Monotonic nanoseconds.
        public var now: () -> UInt64
        /// Runs work later, in submission order, off the calling thread.
        public var async: (@escaping () -> Void) -> Void
        /// Runs work once, after a delay.
        public var after: (TimeInterval, @escaping () -> Void) -> Void
        /// Returns once everything already given to `async` has run.
        public var flush: () -> Void

        public init(
            now: @escaping () -> UInt64,
            async: @escaping (@escaping () -> Void) -> Void,
            after: @escaping (TimeInterval, @escaping () -> Void) -> Void,
            flush: @escaping () -> Void = {}
        ) {
            self.now = now
            self.async = async
            self.after = after
            self.flush = flush
        }

        /// A private serial queue, so posting never runs on the tap thread.
        public static func queue(label: String = "com.ali.dodoma.inputhold") -> Environment {
            let queue = DispatchQueue(label: label, qos: .userInteractive)
            return Environment(
                now: LatencyClock.now,
                async: { queue.async(execute: $0) },
                after: { delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work) },
                flush: { queue.sync {} })
        }
    }

    private enum State: Equatable {
        case idle
        case holding(generation: UInt64, since: UInt64)
        case draining
    }

    private let lock = NSLock()
    private let environment: Environment
    private let post: ([HeldInput]) -> Void
    private let onRelease: ((ReleaseCause, Int) -> Void)?
    private var state = State.idle
    private var held: [HeldInput] = []
    private var generation: UInt64 = 0
    private var available = false

    /// - Parameters:
    ///   - post: puts a batch back into the event stream, in order. Called on
    ///     the environment's queue, never under the lock and never twice at
    ///     once.
    ///   - onRelease: told why each hold ended and how many events it held.
    public init(
        environment: Environment = .queue(),
        onRelease: ((ReleaseCause, Int) -> Void)? = nil,
        post: @escaping ([HeldInput]) -> Void
    ) {
        self.environment = environment
        self.onRelease = onRelease
        self.post = post
    }

    /// Whether a hold can be engaged at all. Set by the tap, which knows
    /// whether it is running and listening for key-ups and modifier changes;
    /// holding key-downs alone would deliver their key-ups first.
    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return available
    }

    /// Making the hold unavailable lets go of anything it holds.
    public func setAvailable(_ value: Bool) {
        lock.lock()
        available = value
        lock.unlock()
        if !value { interrupt() }
    }

    /// Whether anything is held or still on its way back.
    public var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state == .idle && held.isEmpty
    }

    /// Starts holding. Called immediately before the first destructive event.
    public func engage() -> Engagement {
        lock.lock()
        guard available else {
            lock.unlock()
            return .unavailable
        }
        guard state == .idle, held.isEmpty else {
            lock.unlock()
            return .busy
        }
        generation &+= 1
        let current = generation
        state = .holding(generation: current, since: environment.now())
        lock.unlock()

        environment.after(Self.maximumDuration) { [weak self] in
            self?.end(generation: current, cause: .timeout)
        }
        return .engaged(Ticket(generation: current))
    }

    /// The tap's question, for every real keyboard event. Never called for an
    /// event Harf posted itself, injected or re-posted.
    ///
    /// - Parameter isChord: a key-down carrying ⌘ or ⌃.
    public func offer(_ input: HeldInput, isChord: Bool = false) -> Disposition {
        lock.lock()
        switch state {
        case .idle:
            lock.unlock()
            return .pass

        case .draining:
            held.append(input)
            lock.unlock()
            return .hold

        case .holding(_, let since):
            held.append(input)
            let cause: ReleaseCause?
            if isChord {
                cause = .chord
            } else if held.count >= Self.maximumEvents {
                cause = .count
            } else if environment.now() &- since >= UInt64(Self.maximumDuration * 1e9) {
                cause = .timeout
            } else {
                cause = nil
            }
            guard let cause else {
                lock.unlock()
                return .hold
            }
            let count = held.count
            state = .draining
            lock.unlock()
            startDrain(cause: cause, count: count)
            return .hold
        }
    }

    /// The edit is over, or it failed. A ticket that is no longer current
    /// does nothing.
    public func release(_ ticket: Ticket) {
        end(generation: ticket.generation, cause: .released)
    }

    /// Lets go of whatever is held, whichever hold it belongs to: something
    /// that cannot be held arrived, or the tap is going away.
    public func interrupt() {
        lock.lock()
        guard case .holding = state else {
            lock.unlock()
            return
        }
        let count = held.count
        state = .draining
        lock.unlock()
        startDrain(cause: .interrupted, count: count)
    }

    /// Waits until every event already let go has been posted. For the tap
    /// going away: a drain left to run on its own after the process has
    /// started to exit is keystrokes that never arrive. Never call it from
    /// `post`.
    public func finishDelivering() {
        environment.flush()
    }

    private func end(generation ending: UInt64, cause: ReleaseCause) {
        lock.lock()
        guard case .holding(let current, _) = state, current == ending else {
            lock.unlock()
            return
        }
        let count = held.count
        state = .draining
        lock.unlock()
        startDrain(cause: cause, count: count)
    }

    private func startDrain(cause: ReleaseCause, count: Int) {
        onRelease?(cause, count)
        environment.async { [weak self] in self?.drain() }
    }

    /// Posts batches until nothing is left, then lets the tap pass events
    /// straight through again. Runs on the environment's serial queue.
    private func drain() {
        while true {
            lock.lock()
            if held.isEmpty {
                if state == .draining { state = .idle }
                lock.unlock()
                return
            }
            let batch = held
            held.removeAll(keepingCapacity: true)
            lock.unlock()
            post(batch)
        }
    }
}
