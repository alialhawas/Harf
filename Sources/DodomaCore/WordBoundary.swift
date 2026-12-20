import Foundation

/// When a keystroke finishes a word, for the boundary pass behind
/// `AppSettings.fastBoundary`.
///
/// A boundary is evidence the idle trigger cannot have: the user has said the
/// word is done, so it can be looked at without waiting out a second of
/// silence that exists only to tell a finished word from a pause inside one.
public enum WordBoundary {
    /// The quiet period the fast trigger waits out after the last keystroke,
    /// once the buffer holds a word a space has finished.
    ///
    /// The product owner's chosen value, not a measurement. Shorter than the
    /// idle trigger's second because a finished word is already evidence the
    /// idle trigger has to wait for; long enough that it is a pause rather
    /// than the gap between two letters, so one pass runs per pause rather
    /// than one per keystroke.
    public static let quietPeriod: TimeInterval = 0.300

    /// Whether `key` completes a token the buffer had open.
    ///
    /// Only a space does. Tab and Return clear the buffer, so there is nothing
    /// left to evaluate; punctuation is not a boundary, because a full stop, a
    /// slash or a colon inside a URL, a path or an identifier finishes nothing.
    /// A second space is not a new boundary: the token was already finished by
    /// the first.
    ///
    /// - Parameters:
    ///   - action: what the reset policy did with the key. Only an append can
    ///     be a boundary.
    ///   - previousText: what the newest buffered key produced *before* this
    ///     one was handled, or nil for an empty buffer.
    ///   - performedReset: a reset the same input performed. The idle-timeout
    ///     reset that precedes an append drops the token the space would have
    ///     completed.
    public static func completesToken(
        _ key: CapturedKey, action: BufferAction?, previousText: String?,
        performedReset: ResetReason?
    ) -> Bool {
        guard action == .append, performedReset == nil else { return false }
        guard Segmenter.whitespaceTexts.contains(key.producedText) else { return false }
        guard let previousText, !previousText.isEmpty else { return false }
        return !Segmenter.whitespaceTexts.contains(previousText)
    }
}
