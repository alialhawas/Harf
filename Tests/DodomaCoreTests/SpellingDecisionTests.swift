import XCTest

@testable import DodomaCore

/// A spell checker that answers from a table and remembers what it was asked.
private final class TableSpelling: SpellingSource {
    var table: [String: [String]] = [:]
    private(set) var asked: [String] = []

    init(_ table: [String: [String]] = [:]) {
        self.table = table
    }

    func guesses(for word: String, language: Language) -> [String]? {
        asked.append(word)
        return table[word]
    }
}

/// Whether the last word typed is offered a spelling correction, and what the
/// correction looks like.
///
/// Every word used here was checked against the shipped English list: the
/// misspellings are not in it, the corrections are.
final class SpellingDecisionTests: XCTestCase {
    private static let layout = "com.apple.keylayout.ABC"

    private var lexicon: UserLexicon!
    private var model: LanguageModel!
    private var source: TableSpelling!

    override func setUp() {
        super.setUp()
        lexicon = UserLexicon(url: nil)
        // Its own instance rather than the shared one: the lexicon is attached
        // to the model, and the shared model is shared with every other test.
        model = LanguageModel(language: .english)
        model.lexicon = lexicon
        source = TableSpelling(["wierd": ["weird", "wired"], "freind": ["friend"]])
    }

    override func tearDown() {
        source = nil
        model = nil
        lexicon = nil
        super.tearDown()
    }

    private func decide(
        _ text: String,
        language: Language = .english,
        policy: AppPolicy = .normal,
        recentlyUndone: Set<String> = []
    ) -> Decision {
        SpellingDecision.decide(
            text: text, language: language, model: model, source: source, policy: policy,
            layoutID: Self.layout, recentlyUndone: recentlyUndone)
    }

    private func reason(_ decision: Decision) -> String? {
        if case .ignore(let reason) = decision { return reason }
        return nil
    }

    // MARK: - The correction

    /// The canonical case: the word and the space behind the caret go, the
    /// correction and the same space come back, and the `Fix` contract holds.
    func testAMisspeltWordIsOfferedItsCorrectionWithTheSpaceKept() throws {
        let decision = decide("this is wierd ")

        guard case .suggest(let fix) = decision else {
            return XCTFail("expected a suggestion, got \(decision)")
        }
        XCTAssertEqual(fix.replacedText, "wierd ")
        XCTAssertEqual(fix.insertText, "weird ")
        XCTAssertEqual(fix.deleteCount, 6)
        XCTAssertEqual(fix.deleteCount, fix.replacedText.count, "the Fix contract, point 2")
        XCTAssertEqual(fix.kind, .spelling)
        XCTAssertEqual(fix.targetLayoutID, Self.layout)
        XCTAssertEqual(fix.sourceLayoutID, Self.layout)
        XCTAssertNil(TextGuards.deleteRefusal(deleting: fix.deleteCount, of: fix.replacedText))
        XCTAssertEqual(source.asked, ["wierd"])
    }

    /// Whatever whitespace was typed after the word is what is put back.
    func testSeveralTrailingSpacesAreAllDeletedAndAllPutBack() {
        guard case .suggest(let fix) = decide("so wierd   ") else { return XCTFail() }
        XCTAssertEqual(fix.replacedText, "wierd   ")
        XCTAssertEqual(fix.insertText, "weird   ")
        XCTAssertEqual(fix.deleteCount, 8)
    }

    func testAnInternalApostropheIsStillAWord() {
        source.table["freind's"] = ["friend's"]
        guard case .suggest(let fix) = decide("my freind's ") else { return XCTFail() }
        XCTAssertEqual(fix.replacedText, "freind's ")
        XCTAssertEqual(fix.insertText, "friend's ")
    }

    // MARK: - Capitals

    func testACapitalAtTheStartOfTheBufferIsKept() {
        guard case .suggest(let fix) = decide("Wierd ") else { return XCTFail() }
        XCTAssertEqual(fix.replacedText, "Wierd ")
        XCTAssertEqual(fix.insertText, "Weird ")
        XCTAssertEqual(source.asked, ["wierd"], "asked in lower case")
    }

    func testACapitalAfterAFullStopIsKept() {
        for text in ["It rained. Freind ", "Really? Freind ", "Stop! Freind "] {
            guard case .suggest(let fix) = decide(text) else { return XCTFail(text) }
            XCTAssertEqual(fix.insertText, "Friend ", text)
        }
    }

    /// Anywhere else a capital is a name, and names are what a spell checker is
    /// most often wrong about.
    func testACapitalisedWordMidSentenceIsLeftAlone() {
        XCTAssertEqual(reason(decide("I met Wierd ")), "capitalised mid-sentence")
        XCTAssertTrue(source.asked.isEmpty)
    }

    func testCapitalsAfterTheFirstLetterAreLeftAlone() {
        XCTAssertEqual(reason(decide("WIERD ")), "mixed case")
        XCTAssertEqual(reason(decide("this is wiErd ")), "guards identifierCase")
        XCTAssertTrue(source.asked.isEmpty)
    }

    // MARK: - What is never asked about

    func testAShortWordIsLeftAlone() {
        source.table["teh"] = ["the"]
        XCTAssertEqual(reason(decide("teh ")), "letterCount 3 < 4")
        XCTAssertTrue(source.asked.isEmpty)
    }

    func testAKnownWordIsNotAskedAbout() {
        XCTAssertEqual(reason(decide("this is weird ")), "known word")
        XCTAssertTrue(source.asked.isEmpty)
    }

    /// The shipped list's affix stripping applies: a known stem with a plural
    /// is known.
    func testAnInflectedKnownWordIsNotAskedAbout() {
        XCTAssertEqual(reason(decide("my friends ")), "known word")
    }

    /// A word this person taught Harf is theirs, whatever the spell checker
    /// thinks of it.
    func testAWordTheLexiconKnowsIsNeverFlagged() {
        source.table["kamailio"] = ["kamala"]
        lexicon.add("kamailio", language: .english)

        XCTAssertEqual(reason(decide("restart kamailio ")), "known word")
        XCTAssertTrue(source.asked.isEmpty)
    }

    func testAWordStillBeingTypedIsLeftAlone() {
        XCTAssertEqual(reason(decide("this is wierd")), "no completed word")
        XCTAssertEqual(reason(decide("")), "no completed word")
        XCTAssertEqual(reason(decide("   ")), "no completed word")
    }

    func testArabicIsOutOfScope() {
        XCTAssertEqual(reason(decide("wierd ", language: .arabic)), "not English")
        XCTAssertTrue(source.asked.isEmpty)
    }

    func testAnythingButPlainLettersIsLeftAlone() {
        for text in ["so wíerd ", "so 'wierd ", "so wierd' ", "so wierd, ", "so wi-erd "] {
            XCTAssertEqual(reason(decide(text)), "not a plain word", text)
        }
        XCTAssertTrue(source.asked.isEmpty)
    }

    // MARK: - Guards

    func testAPathOrAnAddressBlocksIt() {
        XCTAssertEqual(reason(decide("see wierd.com/x ")), "guards urlOrPath")
        XCTAssertEqual(reason(decide("mail wierd@freind ")), "guards urlOrPath")
    }

    func testAdjacentDigitsBlockIt() {
        XCTAssertEqual(reason(decide("this is wierd2 ")), "guards digitsAdjacent")
    }

    func testAnIdentifierBlocksIt() {
        XCTAssertEqual(reason(decide("call wierdFreind ")), "guards identifierCase")
        XCTAssertEqual(reason(decide("set wierd_freind ")), "guards urlOrPath,identifierCase")
    }

    func testMixedScriptBlocksIt() {
        XCTAssertEqual(reason(decide("this is wierdكلمة ")), "guards mixedScriptToken")
    }

    /// Undone, or turned down: either way the user has answered for this word.
    /// Matched as `TextGuards` matches it, ignoring the separator.
    func testARecentlyUndoneWordIsNotOfferedAgain() {
        XCTAssertEqual(
            reason(decide("this is wierd ", recentlyUndone: ["wierd "])), "guards recentlyUndone")
        XCTAssertEqual(
            reason(decide("this is wierd  ", recentlyUndone: ["Wierd"])), "guards recentlyUndone")
        XCTAssertTrue(source.asked.isEmpty)
    }

    /// The two guards that weigh layout evidence must not veto: the word is
    /// one short token and it reads as English, which is what every spelling
    /// mistake looks like.
    func testTheLayoutOnlyGuardsDoNotVeto() {
        XCTAssertEqual(
            TextGuards.evaluate("wierd ", currentModel: model).vetoes, [.shortSingleToken],
            "precondition: the layout path would see a short single token")
        XCTAssertTrue(TextGuards.proseVetoes("wierd ").isEmpty)
        XCTAssertTrue(TextGuards.proseVetoes("this is weird ").isEmpty, "coverage is not a veto")
        guard case .suggest = decide("wierd ") else { return XCTFail() }
    }

    // MARK: - The checker's answer

    func testAWordTheCheckerAcceptsIsLeftAlone() {
        source.table = [:]
        XCTAssertEqual(reason(decide("this is wierd ")), "spelled correctly")
        XCTAssertEqual(source.asked, ["wierd"])
    }

    /// Too far, not one word, or not a word the model knows: none of them
    /// will do, and nothing is offered.
    func testNoGuessOneEditAwayThatTheModelKnowsMeansNothing() {
        source.table["wierd"] = ["weirdo", "wizard", "wi erd", "wi-erd", "wierds", "Wierd"]
        XCTAssertEqual(reason(decide("this is wierd ")), "no known guess one edit away")

        source.table["wierd"] = []
        XCTAssertEqual(reason(decide("this is wierd ")), "no known guess one edit away")
    }

    /// The checker's order decides among guesses that all qualify, and a guess
    /// that does not qualify is passed over for the next.
    func testTheCheckersOrderIsRespected() {
        source.table["wierd"] = ["wired", "weird"]
        guard case .suggest(let first) = decide("so wierd ") else { return XCTFail() }
        XCTAssertEqual(first.insertText, "wired ")

        source.table["wierd"] = ["weirdo", "weird", "wired"]
        guard case .suggest(let second) = decide("so wierd ") else { return XCTFail() }
        XCTAssertEqual(second.insertText, "weird ")
    }

    // MARK: - Policy

    func testPolicyOffIsIgnoredBeforeAnythingIsAsked() {
        XCTAssertEqual(reason(decide("this is wierd ", policy: .off)), "policy off")
        XCTAssertTrue(source.asked.isEmpty)
    }

    func testSuggestOnlyStillSuggests() {
        guard case .suggest = decide("this is wierd ", policy: .suggestOnly) else {
            return XCTFail()
        }
    }

    /// One word and a spell checker's guess is never enough to rewrite
    /// anything unasked, at any policy.
    func testSpellingNeverAutoApplies() {
        let texts = ["this is wierd ", "Wierd ", "my freind ", "so wierd   "]
        for policy in AppPolicy.allCases {
            for text in texts {
                XCTAssertFalse(decide(text, policy: policy).isAuto, "\(policy) \(text)")
            }
        }
    }
}
