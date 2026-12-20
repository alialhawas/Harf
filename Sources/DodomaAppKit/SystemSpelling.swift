import AppKit
import DodomaCore

/// The system spell checker, as a `SpellingSource`.
///
/// On-device: `NSSpellChecker` talks to the local spelling service and asks
/// nothing of the network. The language is always passed explicitly — never
/// left to automatic identification, which would read a misspelt English word
/// as some other language it happens to resemble and call it correct.
///
/// Main thread only. `NSSpellChecker.shared` is an AppKit object and its
/// documentation makes no promise about any other thread, so the pipeline asks
/// from the main queue and carries the answer back to its own.
final class SystemSpelling: SpellingSource {
    func guesses(for word: String, language: Language) -> [String]? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard language == .english else { return nil }
        let code = "en"
        let checker = NSSpellChecker.shared
        guard checker.availableLanguages.contains(code) else { return nil }

        let misspelled = checker.checkSpelling(
            of: word, startingAt: 0, language: code, wrap: false,
            inSpellDocumentWithTag: 0, wordCount: nil)
        guard misspelled.location != NSNotFound else { return nil }

        let range = NSRange(location: 0, length: (word as NSString).length)
        return checker.guesses(
            forWordRange: range, in: word, language: code, inSpellDocumentWithTag: 0) ?? []
    }
}
