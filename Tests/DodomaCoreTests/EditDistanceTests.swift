import XCTest

@testable import DodomaCore

/// The distance the spelling check uses to decide whether a guess is close
/// enough to be the word the user meant.
final class EditDistanceTests: XCTestCase {
    func testIdenticalWordsAreZeroApart() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("weird", "weird"), 0)
        XCTAssertEqual(EditDistance.damerauLevenshtein("", ""), 0)
    }

    func testOneSubstitution() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("wierd", "wiard"), 1)
    }

    func testOneInsertion() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("spelng", "speling"), 1)
        XCTAssertEqual(EditDistance.damerauLevenshtein("", "a"), 1)
    }

    func testOneDeletion() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("helllo", "hello"), 1)
        XCTAssertEqual(EditDistance.damerauLevenshtein("a", ""), 1)
    }

    /// The edit plain Levenshtein counts as two, and the commonest typo there
    /// is: two fingers landing in the wrong order.
    func testOneAdjacentTranspositionIsOneEdit() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("wierd", "weird"), 1)
        XCTAssertEqual(EditDistance.damerauLevenshtein("teh", "the"), 1)
        XCTAssertEqual(EditDistance.damerauLevenshtein("ab", "ba"), 1)
    }

    func testTwoEdits() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("wierd", "word"), 2)
        XCTAssertEqual(EditDistance.damerauLevenshtein("recieve", "relieved"), 2)
        XCTAssertEqual(EditDistance.damerauLevenshtein("abcd", "badc"), 2, "two transpositions")
    }

    /// The distance itself is exact about case; `isOneEdit` is the comparison
    /// that is not.
    func testTheDistanceCountsCaseAndTheOneEditTestIgnoresIt() {
        XCTAssertEqual(EditDistance.damerauLevenshtein("Wierd", "weird"), 2)
        XCTAssertTrue(EditDistance.isOneEdit("Wierd", "weird"))
        XCTAssertTrue(EditDistance.isOneEdit("TEH", "the"))
    }

    /// Differing only in case is not a correction.
    func testOneEditMeansExactlyOne() {
        XCTAssertFalse(EditDistance.isOneEdit("weird", "weird"))
        XCTAssertFalse(EditDistance.isOneEdit("Weird", "weird"))
        XCTAssertFalse(EditDistance.isOneEdit("wierd", "word"))
        XCTAssertTrue(EditDistance.isOneEdit("wierd", "weird"))
    }
}
