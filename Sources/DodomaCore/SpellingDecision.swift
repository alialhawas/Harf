import Foundation

/// Where spelling corrections come from.
///
/// A protocol so that the decision can be tested against a fake, and so that
/// the one real implementation — the system spell checker, which belongs on the
/// main thread — stays in the app target, where threads are decided.
public protocol SpellingSource: AnyObject {
    /// Nil when the checker considers `word` correctly spelled; otherwise its
    /// guesses, best first. An empty list means "misspelled, and no idea".
    func guesses(for word: String, language: Language) -> [String]?
}

/// Whether the last word typed is a misspelling worth offering to correct.
///
/// Runs only where the layout detector found nothing, and only ever suggests:
/// the evidence is one word, and a spell checker's first guess is wrong often
/// enough that rewriting on it unasked would be worse than the typo.
///
/// Split in two because the middle of it — asking the spell checker — has to
/// happen on another thread. `screen` is everything that can be decided from
/// the text alone, and is cheap enough to run on every evaluation; `decide`
/// takes the checker's answer and builds the fix. `decide(text:...)` joins the
/// two for callers that can ask the source directly.
public enum SpellingDecision {
    /// Shorter words are too often abbreviations, and a one-letter slip in a
    /// three-letter word lands on another real word more often than not.
    public static let minimumLetters = 4

    /// A word that passed every check the text alone can answer.
    public struct Candidate: Equatable, Sendable {
        /// As typed, capital and all.
        public let word: String
        /// The whitespace typed after it, which the fix deletes and puts back.
        public let separator: String
        /// The word starts a sentence with a capital, which the replacement
        /// has to keep.
        public let leadingCapital: Bool

        public init(word: String, separator: String, leadingCapital: Bool) {
            self.word = word
            self.separator = separator
            self.leadingCapital = leadingCapital
        }

        /// What is asked of the spell checker and compared against its
        /// guesses. Lower case, so that a sentence-initial capital does not
        /// change the answer.
        public var lookup: String { word.lowercased() }

        /// The span a fix replaces: the word and the whitespace behind the
        /// caret, so the `Fix` contract holds without an offset.
        public var replacedText: String { word + separator }
    }

    public enum Screening: Equatable, Sendable {
        case candidate(Candidate)
        case ignore(reason: String)
    }

    /// Everything that can be decided before the spell checker is asked.
    ///
    /// - Parameters:
    ///   - text: the buffer, as it stands in front of the caret.
    ///   - model: the model for `language`, with the user's lexicon attached,
    ///     so a word this person has taught it is never flagged.
    ///   - recentlyUndone: texts the user has undone or turned down here, in
    ///     the shape `TextGuards` takes them.
    public static func screen(
        text: String,
        language: Language,
        model: LanguageModel,
        policy: AppPolicy,
        recentlyUndone: Set<String> = []
    ) -> Screening {
        guard policy != .off else { return .ignore(reason: "policy off") }
        guard language == .english else { return .ignore(reason: "not English") }

        // The word has to be finished: whitespace after it, and nothing after
        // that. A word still being typed is a prefix, and a prefix is almost
        // never in the dictionary.
        guard let last = text.last, last.isWhitespace,
              let wordEnd = text.lastIndex(where: { !$0.isWhitespace })
        else { return .ignore(reason: "no completed word") }
        let separator = String(text[text.index(after: wordEnd)...])
        let wordStart =
            text[..<wordEnd].lastIndex(where: \.isWhitespace).map { text.index(after: $0) }
            ?? text.startIndex
        let word = String(text[wordStart...wordEnd])

        let guards = TextGuards.proseVetoes(word + separator, recentlyUndone: recentlyUndone)
        guard guards.isEmpty else { return .ignore(reason: "guards \(guards.summary)") }

        guard isPlainWord(word) else { return .ignore(reason: "not a plain word") }
        let letters = word.filter(\.isLetter).count
        guard letters >= minimumLetters else {
            return .ignore(reason: "letterCount \(letters) < \(minimumLetters)")
        }

        guard !word.dropFirst().contains(where: \.isUppercase) else {
            return .ignore(reason: "mixed case")
        }
        let leadingCapital = word.first?.isUppercase == true
        if leadingCapital, !startsSentence(before: text[..<wordStart]) {
            // A capital in the middle of a sentence is a name, and a name is
            // the word a spell checker is most often wrong about.
            return .ignore(reason: "capitalised mid-sentence")
        }

        guard !model.isKnownWord(word) else { return .ignore(reason: "known word") }

        return .candidate(
            Candidate(word: word, separator: separator, leadingCapital: leadingCapital))
    }

    /// The verdict, given what the spell checker said about `candidate`.
    ///
    /// The guess taken is the first, in the checker's own order, that is one
    /// edit from the word, is a single plain word, and is itself a word the
    /// model knows. The last condition is what keeps the checker's more
    /// adventurous guesses — rare words, proper nouns it happens to know — off
    /// the card.
    ///
    /// - Parameter layoutID: the layout the word was typed under, which is
    ///   both ends of the fix: nothing about a spelling correction moves it.
    public static func decide(
        candidate: Candidate,
        guesses: [String]?,
        model: LanguageModel,
        layoutID: String
    ) -> Decision {
        guard let guesses else { return .ignore(reason: "spelled correctly") }
        guard
            let guess = guesses.first(where: {
                isPlainWord($0)
                    && EditDistance.isOneEdit($0, candidate.lookup)
                    && model.isKnownWord($0)
            })
        else { return .ignore(reason: "no known guess one edit away") }

        let replacement = candidate.leadingCapital ? capitalisingFirst(guess) : guess
        let replaced = candidate.replacedText
        let fix = Fix(
            deleteCount: replaced.count,
            insertText: replacement + candidate.separator,
            targetLayoutID: layoutID,
            sourceLayoutID: layoutID,
            replacedText: replaced,
            capsMode: .asTyped,
            kind: .spelling)

        if let refusal = TextGuards.deleteRefusal(deleting: fix.deleteCount, of: replaced) {
            return .ignore(reason: "delete refused: \(refusal.rawValue)")
        }
        return .suggest(fix)
    }

    /// `screen`, the source, and `decide`, in one call.
    public static func decide(
        text: String,
        language: Language,
        model: LanguageModel,
        source: SpellingSource,
        policy: AppPolicy,
        layoutID: String,
        recentlyUndone: Set<String> = []
    ) -> Decision {
        switch screen(
            text: text, language: language, model: model, policy: policy,
            recentlyUndone: recentlyUndone)
        {
        case .ignore(let reason):
            return .ignore(reason: reason)
        case .candidate(let candidate):
            return decide(
                candidate: candidate,
                guesses: source.guesses(for: candidate.lookup, language: language),
                model: model,
                layoutID: layoutID)
        }
    }

    // MARK: - Shape

    /// ASCII letters, with an apostrophe allowed between two of them.
    ///
    /// ASCII on purpose, on both sides of the fix: an accented letter can
    /// arrive decomposed, and a cluster of two scalars is one the delete burst
    /// refuses to count — so a correction to `café` could be applied and then
    /// never undone.
    static func isPlainWord(_ word: String) -> Bool {
        guard let first = word.first, let last = word.last,
              isASCIILetter(first), isASCIILetter(last)
        else { return false }
        return word.allSatisfy { isASCIILetter($0) || $0 == "'" }
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        guard character.isASCII, let scalar = character.unicodeScalars.first else { return false }
        return ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    /// Start of the buffer, or the end of a sentence followed by whitespace.
    /// The buffer starting is the best evidence there is: it is reset by a
    /// click, a Return and an application switch, which is where most
    /// sentences begin.
    private static func startsSentence(before prefix: Substring) -> Bool {
        guard let previous = prefix.last(where: { !$0.isWhitespace }) else { return true }
        return [".", "!", "?"].contains(previous)
    }

    private static func capitalisingFirst(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + word.dropFirst()
    }
}
