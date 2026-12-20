import Foundation
import XCTest

@testable import DodomaCore

/// The hold that keeps the user's keystrokes out of a correction's burst,
/// driven with a hand-cranked clock and queue so every ordering is exact.
final class InputHoldTests: XCTestCase {
    /// Work and timers are collected and run when the test says so.
    private final class Crank {
        var now: UInt64 = 0
        var pending: [() -> Void] = []
        var timers: [(TimeInterval, () -> Void)] = []

        var environment: InputHold.Environment {
            InputHold.Environment(
                now: { [unowned self] in self.now },
                async: { [unowned self] work in self.pending.append(work) },
                after: { [unowned self] delay, work in self.timers.append((delay, work)) })
        }

        func run() {
            while !pending.isEmpty { pending.removeFirst()() }
        }

        func fireTimers() {
            let due = timers
            timers.removeAll()
            for (_, work) in due { work() }
            run()
        }
    }

    private var crank: Crank!
    private var posted: [HeldInput] = []
    private var releases: [(InputHold.ReleaseCause, Int)] = []
    private var hold: InputHold!

    override func setUp() {
        super.setUp()
        crank = Crank()
        posted = []
        releases = []
        hold = InputHold(
            environment: crank.environment,
            onRelease: { [unowned self] cause, count in self.releases.append((cause, count)) },
            post: { [unowned self] batch in self.posted.append(contentsOf: batch) })
        hold.setAvailable(true)
    }

    private func key(_ keycode: UInt16, _ kind: HeldInput.Kind = .keyDown) -> HeldInput {
        HeldInput(kind: kind, keycode: keycode)
    }

    private func engage() throws -> InputHold.Ticket {
        guard case .engaged(let ticket) = hold.engage() else {
            XCTFail("the hold did not engage")
            throw XCTSkip("no ticket")
        }
        return ticket
    }

    // MARK: - Passing and holding

    func testNothingIsHeldWhenNotEngaged() {
        XCTAssertEqual(hold.offer(key(4)), .pass)
        crank.run()
        XCTAssertTrue(posted.isEmpty)
    }

    func testHeldEventsComeBackInArrivalOrderOnRelease() throws {
        let ticket = try engage()
        let typed = [
            key(56, .flagsChanged), key(4), key(4, .keyUp), key(56, .flagsChanged), key(34),
            key(34, .keyUp),
        ]
        for input in typed { XCTAssertEqual(hold.offer(input), .hold) }
        crank.run()
        XCTAssertTrue(posted.isEmpty, "nothing goes back before the release")

        hold.release(ticket)
        crank.run()

        XCTAssertEqual(posted, typed)
        XCTAssertEqual(releases.first?.0, .released)
        XCTAssertEqual(releases.first?.1, typed.count)
        XCTAssertTrue(hold.isIdle)
        XCTAssertEqual(hold.offer(key(5)), .pass, "and the stream flows straight through again")
    }

    /// A key whose down was held never has its up delivered first: the up is
    /// held too, behind it.
    func testAKeyUpNeverOvertakesItsKeyDown() throws {
        let ticket = try engage()
        XCTAssertEqual(hold.offer(key(4, .keyDown)), .hold)
        XCTAssertEqual(hold.offer(key(4, .keyUp)), .hold)
        hold.release(ticket)
        crank.run()
        XCTAssertEqual(posted.map(\.kind), [.keyDown, .keyUp])
    }

    // MARK: - Bounds

    func testTheEventBoundReleasesEverythingInOrder() throws {
        _ = try engage()
        for index in 0..<InputHold.maximumEvents {
            XCTAssertEqual(hold.offer(key(UInt16(index % 50))), .hold)
        }
        crank.run()
        XCTAssertEqual(posted.count, InputHold.maximumEvents)
        XCTAssertEqual(posted.map(\.keycode), (0..<InputHold.maximumEvents).map { UInt16($0 % 50) })
        XCTAssertEqual(releases.first?.0, .count)
        XCTAssertEqual(hold.offer(key(9)), .pass, "a bound ends the hold for the rest of the apply")
    }

    func testTheDurationTimerReleasesAHoldNobodyReleased() throws {
        _ = try engage()
        XCTAssertEqual(crank.timers.first?.0, InputHold.maximumDuration)
        XCTAssertEqual(hold.offer(key(4)), .hold)

        crank.fireTimers()

        XCTAssertEqual(posted, [key(4)])
        XCTAssertEqual(releases.first?.0, .timeout)
    }

    /// The timer is the backstop; the clock is read on every offer too, so a
    /// late timer cannot stretch the hold.
    func testAnOfferPastTheDurationReleasesAtOnce() throws {
        _ = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        crank.now += UInt64(InputHold.maximumDuration * 1e9)
        XCTAssertEqual(hold.offer(key(5)), .hold, "held, and released together with the rest")
        crank.run()
        XCTAssertEqual(posted, [key(4), key(5)])
        XCTAssertEqual(releases.first?.0, .timeout)
    }

    func testTheMaximumDurationIsUnderASecondAndAHalf() {
        XCTAssertLessThanOrEqual(InputHold.maximumDuration, 1.5)
        XCTAssertGreaterThan(InputHold.maximumDuration, 0.25)
    }

    // MARK: - Chords, clicks and failures

    /// A chord lets go of everything held, itself last, so it is never
    /// reordered — and the stale checks see it as soon as it reaches the
    /// pipeline.
    func testAChordReleasesEverythingHeldWithItselfLast() throws {
        _ = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        XCTAssertEqual(hold.offer(key(55, .flagsChanged)), .hold)
        XCTAssertEqual(hold.offer(key(6), isChord: true), .hold)
        crank.run()
        XCTAssertEqual(posted.map(\.keycode), [4, 55, 6])
        XCTAssertEqual(releases.first?.0, .chord)
        XCTAssertEqual(hold.offer(key(6, .keyUp)), .pass)
    }

    func testAnInterruptLetsGoOfEverything() throws {
        _ = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.interrupt()
        crank.run()
        XCTAssertEqual(posted, [key(4)])
        XCTAssertEqual(releases.first?.0, .interrupted)
    }

    /// The tap going away — stopped, or restarted without holding — is an
    /// interrupt: what it took out of the stream goes back.
    func testBecomingUnavailableReleasesWhatIsHeld() throws {
        _ = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.setAvailable(false)
        crank.run()
        XCTAssertEqual(posted, [key(4)])
        XCTAssertEqual(hold.engage(), .unavailable)
    }

    func testAnUnavailableHoldNeverEngages() {
        hold.setAvailable(false)
        XCTAssertEqual(hold.engage(), .unavailable)
        XCTAssertEqual(hold.offer(key(4)), .pass)
    }

    /// A release for an engagement that has already ended — the timer beat
    /// it — must not cut the next one short.
    func testAStaleTicketDoesNothing() throws {
        let first = try engage()
        crank.fireTimers()
        XCTAssertTrue(hold.isIdle)

        _ = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.release(first)
        crank.run()
        XCTAssertTrue(posted.isEmpty, "the second hold is still on")
    }

    func testReleasingTwiceIsHarmless() throws {
        let ticket = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.release(ticket)
        hold.release(ticket)
        crank.run()
        XCTAssertEqual(posted, [key(4)])
        XCTAssertEqual(releases.count, 1)
    }

    // MARK: - While letting go

    /// Between the release and the last held event going back, a fresh
    /// keystroke would overtake the old ones if it were passed. It queues
    /// behind them instead.
    func testInputArrivingWhileDrainingQueuesBehindTheHeldEvents() throws {
        let ticket = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.release(ticket)
        XCTAssertEqual(hold.offer(key(5)), .hold, "still draining")
        crank.run()
        XCTAssertEqual(posted, [key(4), key(5)])
        XCTAssertEqual(hold.offer(key(6)), .pass)
    }

    /// Keys still on their way back are input no verification has seen, so
    /// an apply that starts meanwhile has to be told.
    func testEngagingWhileDrainingIsRefused() throws {
        let ticket = try engage()
        XCTAssertEqual(hold.offer(key(4)), .hold)
        hold.release(ticket)
        XCTAssertEqual(hold.engage(), .busy)
        crank.run()
        if case .engaged = hold.engage() {} else { XCTFail("idle again once drained") }
    }

    /// A hold released with nothing in it posts nothing and is idle at once.
    func testAnEmptyHoldReleasesCleanly() throws {
        let ticket = try engage()
        hold.release(ticket)
        crank.run()
        XCTAssertTrue(posted.isEmpty)
        XCTAssertTrue(hold.isIdle)
    }

    /// With the real queue: the batch arrives off the caller's thread, in
    /// order.
    /// What the tap's teardown waits on: once it returns, everything held
    /// has been posted, so an exiting process cannot take keystrokes with it.
    func testFinishingDeliveryWaitsForTheDrain() {
        let lock = NSLock()
        var received: [HeldInput] = []
        let real = InputHold(environment: .queue(label: "test.inputhold.finish")) { batch in
            Thread.sleep(forTimeInterval: 0.05)
            lock.lock()
            received.append(contentsOf: batch)
            lock.unlock()
        }
        real.setAvailable(true)
        guard case .engaged = real.engage() else { return XCTFail("not engaged") }
        for keycode: UInt16 in [1, 2, 3] { XCTAssertEqual(real.offer(key(keycode)), .hold) }

        real.setAvailable(false)
        real.finishDelivering()

        lock.lock()
        XCTAssertEqual(received.map(\.keycode), [1, 2, 3])
        lock.unlock()
        XCTAssertTrue(real.isIdle)
    }

    func testTheDefaultEnvironmentPostsOffTheCallingThread() throws {
        let done = expectation(description: "posted")
        let lock = NSLock()
        var received: [HeldInput] = []
        let real = InputHold(environment: .queue(label: "test.inputhold")) { batch in
            lock.lock()
            received.append(contentsOf: batch)
            let count = received.count
            lock.unlock()
            if count == 3 { done.fulfill() }
        }
        real.setAvailable(true)
        guard case .engaged(let ticket) = real.engage() else { return XCTFail("not engaged") }
        for keycode: UInt16 in [1, 2, 3] { XCTAssertEqual(real.offer(key(keycode)), .hold) }
        real.release(ticket)
        wait(for: [done], timeout: 2)
        lock.lock()
        XCTAssertEqual(received.map(\.keycode), [1, 2, 3])
        lock.unlock()
    }
}
