import Foundation

/// A span of a text element, in UTF-16 units — the unit the accessibility API
/// counts in. Never grapheme clusters: `Fix.deleteCount` is clusters, and the
/// two only agree on plain ASCII.
public struct TextSpan: Equatable, Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public var end: Int { location + length }
    public var isCaret: Bool { length == 0 }

    public static func caret(at location: Int) -> TextSpan {
        TextSpan(location: location, length: 0)
    }
}

/// The accessibility attributes the whole swap needs to be able to write.
public enum TextSurfaceAttribute: String, Sendable {
    case selectedRange
    case selectedText
}

/// The focused text element, as far as the whole swap is concerned.
///
/// A protocol so that the sequence and every decision in it can be driven
/// from tests; the real element sits behind it in the app target, where each
/// call is one bounded accessibility round trip. Every read answers nil when
/// the element would not say, which is never the same as an empty answer.
public protocol TextSurface: AnyObject {
    /// Read fresh for each swap; never cached past one.
    var security: SecureFieldState { get }
    func selectedRange() -> TextSpan?
    func string(in span: TextSpan) -> String?
    func isSettable(_ attribute: TextSurfaceAttribute) -> Bool
    /// True when the element accepted the write; says nothing about whether
    /// it did what was asked, which is what the read-backs are for.
    func setSelectedRange(_ span: TextSpan) -> Bool
    func setSelectedText(_ text: String) -> Bool
}

/// "The whole word swapped at once": a fix written as one accessibility
/// replacement of the span behind the caret, instead of a backspace burst and
/// typed insertion.
///
/// The rule the whole sequence is built around is when falling back to the
/// burst is still safe. Until the replacement is written, every failure
/// leaves the text exactly as it was — the caret at most moved and put back,
/// and confirmed back — so the burst may run as if this had never been tried.
/// From the moment the replacement is written, nothing more is tried: the
/// edit may or may not have landed, and a retry, a burst or a compensating
/// edit counted against text nobody has seen is how a correction turns into
/// damage.
public enum WholeSwap {
    /// Why the swap stepped aside for the burst. Nothing was written.
    public enum Fallback: String, Equatable, Sendable {
        /// The app reported no focused element at all.
        case noElement
        /// The focused element is not the one the caret was verified in.
        /// With no input since the verification, that is an app whose
        /// elements do not compare equal from one read to the next.
        case focusChanged
        /// The element would not say whether it is a password field.
        case securityUnknown
        /// The element would not say where the caret is.
        case noCaret
        /// Something is selected: replacing it is not what the fix describes.
        case selectionPresent
        /// The caret is closer to the start of the text than the fix is long.
        case spanOutOfRange
        /// The text behind the caret could not be read.
        case textUnreadable
        /// The text behind the caret is not the text the fix replaces.
        case textMismatch
        case rangeNotSettable
        case textNotSettable
        /// The checks took longer than the gate's deadline.
        case deadline
        /// The span could not be selected, and the caret was put back.
        case selectionNotConfirmed

        /// Whether the element simply cannot do this, as opposed to this one
        /// attempt meeting a moment it could not work with. Remembered for the
        /// app, so later fixes go straight to the burst.
        public var meansUnsupported: Bool {
            switch self {
            case .focusChanged, .securityUnknown, .noCaret, .textUnreadable, .rangeNotSettable,
                 .textNotSettable,
                 .selectionNotConfirmed:
                return true
            case .noElement, .selectionPresent, .spanOutOfRange, .textMismatch, .deadline:
                return false
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Written and verified. `collapsed` when the app left the replacement
        /// selected and the caret was moved to its end.
        case applied(collapsed: Bool)
        /// Nothing written; the burst may run.
        case fellBack(Fallback)
        /// Input moved the serial before anything was written. Nothing written.
        case abandonedStale
        /// A password field. Nothing is written by any strategy.
        case refusedSecure
        /// The span was selected, or may have been, and the caret could not
        /// be confirmed back where it was. Nothing was written, but the caret
        /// is no longer known, so neither strategy may continue.
        case caretNotRestored
        /// The replacement was written and could not be confirmed. It may or
        /// may not have landed.
        case unverified
    }

    /// The points the sequence passes, for latency stages.
    public enum Step: Equatable, Sendable {
        /// Every precondition held.
        case checked
        /// The replacement was written.
        case written
    }

    /// The span `text` occupies immediately behind a caret at `caret`, or nil
    /// when the caret is not that far in.
    public static func span(behindCaret caret: Int, replacing text: String) -> TextSpan? {
        let length = text.utf16.count
        guard caret >= 0, length > 0, caret >= length else { return nil }
        return TextSpan(location: caret - length, length: length)
    }

    /// Where the caret belongs once `text` replaced a span starting at
    /// `start`.
    public static func caretAfter(inserting text: String, at start: Int) -> TextSpan {
        .caret(at: start + text.utf16.count)
    }

    // MARK: - The decisions, one per step

    public enum Preflight: Equatable, Sendable {
        case proceed(caret: TextSpan, span: TextSpan)
        case stop(Outcome)
    }

    /// Step (a): everything that must hold before anything is touched.
    ///
    /// Every read is a closure, asked in order, so that a password field is
    /// recognised before anything else about it is read.
    public static func preflight(
        security: SecureFieldState,
        selection: () -> TextSpan?,
        replacedText: String,
        textBehindCaret: (TextSpan) -> String?,
        rangeSettable: () -> Bool,
        textSettable: () -> Bool,
        isStale: () -> Bool,
        deadlineExpired: () -> Bool
    ) -> Preflight {
        guard security != .secure else { return .stop(.refusedSecure) }
        // An element that will not say whether it is a password field is not
        // one to write into by a path that bypasses the keyboard.
        guard security == .notSecure else { return .stop(.fellBack(.securityUnknown)) }
        guard let selection = selection() else { return .stop(.fellBack(.noCaret)) }
        guard selection.isCaret else { return .stop(.fellBack(.selectionPresent)) }
        guard let span = span(behindCaret: selection.location, replacing: replacedText) else {
            return .stop(.fellBack(.spanOutOfRange))
        }
        guard let behind = textBehindCaret(span) else { return .stop(.fellBack(.textUnreadable)) }
        // UTF-16 for UTF-16, no normalisation, for the reason
        // `CaretVerification` gives.
        guard Array(behind.utf16) == Array(replacedText.utf16) else {
            return .stop(.fellBack(.textMismatch))
        }
        guard rangeSettable() else { return .stop(.fellBack(.rangeNotSettable)) }
        guard textSettable() else { return .stop(.fellBack(.textNotSettable)) }
        guard !isStale() else { return .stop(.abandonedStale) }
        guard !deadlineExpired() else { return .stop(.fellBack(.deadline)) }
        return .proceed(caret: selection, span: span)
    }

    /// Step (b), the read-back after selecting the span.
    public static func selectionConfirmed(readBack: TextSpan?, span: TextSpan) -> Bool {
        readBack == span
    }

    /// Step (b), after putting the caret back: may the burst still run?
    ///
    /// Only when a fresh read shows the caret exactly where it was and the
    /// text behind it exactly what it was. Anything else — including an
    /// unreadable answer — means the screen is no longer the one the fix was
    /// counted against.
    public static func restored(
        readBack: TextSpan?, textBehind: String?, caret: TextSpan, replacedText: String
    ) -> Bool {
        guard readBack == caret, let textBehind else { return false }
        return Array(textBehind.utf16) == Array(replacedText.utf16)
    }

    public enum Verification: Equatable, Sendable {
        case verified
        /// The text is right and the app left it selected: collapse to its
        /// end, then confirm the caret.
        case collapse(to: TextSpan)
        case unverified
    }

    /// Step (d).
    public static func verify(
        written: String?, selection: TextSpan?, start: Int, insertText: String
    ) -> Verification {
        guard let written, Array(written.utf16) == Array(insertText.utf16), let selection else {
            return .unverified
        }
        let caret = caretAfter(inserting: insertText, at: start)
        if selection == caret { return .verified }
        if selection == TextSpan(location: start, length: insertText.utf16.count) {
            return .collapse(to: caret)
        }
        return .unverified
    }

    // MARK: - The sequence

    /// Runs steps (a) to (d) against `surface`. The layout switch, step (e),
    /// is the caller's: it is the same whichever strategy wrote the text.
    ///
    /// - Parameters:
    ///   - isStale: true once input has arrived since the caller's
    ///     verification. Asked before the selection and again before the
    ///     write.
    ///   - deadlineExpired: asked once the checks are done, before anything is
    ///     touched; checks that ran past it fall back rather than write late.
    ///   - step: told when the checks pass and when the replacement is written.
    public static func run(
        replacing replacedText: String,
        with insertText: String,
        on surface: TextSurface,
        isStale: () -> Bool,
        deadlineExpired: () -> Bool,
        step: (Step) -> Void = { _ in }
    ) -> Outcome {
        let preflight = preflight(
            security: surface.security,
            selection: { surface.selectedRange() },
            replacedText: replacedText,
            textBehindCaret: { surface.string(in: $0) },
            rangeSettable: { surface.isSettable(.selectedRange) },
            textSettable: { surface.isSettable(.selectedText) },
            isStale: isStale,
            deadlineExpired: deadlineExpired)
        guard case .proceed(let caret, let span) = preflight else {
            if case .stop(let outcome) = preflight { return outcome }
            return .fellBack(.noCaret)
        }
        step(.checked)

        // (b) Select exactly the span, and see that it is selected.
        let selected =
            surface.setSelectedRange(span)
            && selectionConfirmed(readBack: surface.selectedRange(), span: span)
        let staleSinceChecks = selected && isStale()
        guard selected, !staleSinceChecks else {
            // Put the caret back, and only call the screen untouched if a
            // fresh read agrees.
            _ = surface.setSelectedRange(caret)
            guard
                restored(
                    readBack: surface.selectedRange(), textBehind: surface.string(in: span),
                    caret: caret, replacedText: replacedText)
            else { return .caretNotRestored }
            return staleSinceChecks ? .abandonedStale : .fellBack(.selectionNotConfirmed)
        }

        // (c) The write. Past this line nothing is retried and nothing falls
        // back: whether the element said yes or no, the text may have changed.
        _ = surface.setSelectedText(insertText)
        step(.written)

        // (d) Read it back.
        let insertedSpan = TextSpan(location: span.location, length: insertText.utf16.count)
        switch verify(
            written: surface.string(in: insertedSpan), selection: surface.selectedRange(),
            start: span.location, insertText: insertText)
        {
        case .verified:
            return .applied(collapsed: false)
        case .collapse(let end):
            guard surface.setSelectedRange(end), surface.selectedRange() == end else {
                return .unverified
            }
            return .applied(collapsed: true)
        case .unverified:
            return .unverified
        }
    }
}

/// Which apps the whole swap has already learned about this session.
///
/// In memory only, keyed by bundle identifier, and never forgotten while the
/// process runs: an app whose element could not do it falls straight to the
/// burst without paying the round trips again, and an app where a written
/// replacement could not be verified is never written that way again.
public final class WholeSwapMemory: @unchecked Sendable {
    public enum Verdict: Equatable, Sendable {
        case untried
        case unsupported
        case unsafe
    }

    private let lock = NSLock()
    private var verdicts: [String: Verdict] = [:]

    public init() {}

    public func verdict(for bundleID: String?) -> Verdict {
        guard let bundleID else { return .untried }
        lock.lock()
        defer { lock.unlock() }
        return verdicts[bundleID] ?? .untried
    }

    /// Whether to try the swap at all in this app.
    public func mayTry(_ bundleID: String?) -> Bool {
        bundleID != nil && verdict(for: bundleID) == .untried
    }

    /// Records what an attempt showed. `unsafe` is never downgraded.
    public func note(_ outcome: WholeSwap.Outcome, for bundleID: String?) {
        guard let bundleID else { return }
        let verdict: Verdict
        switch outcome {
        case .fellBack(let reason) where reason.meansUnsupported:
            verdict = .unsupported
        case .unverified, .caretNotRestored:
            verdict = .unsafe
        default:
            return
        }
        lock.lock()
        if verdicts[bundleID] != .unsafe { verdicts[bundleID] = verdict }
        lock.unlock()
    }
}
