import Foundation

/// Edit distance between two words, counted in characters.
public enum EditDistance {
    /// Damerau–Levenshtein distance in its optimal-string-alignment form: the
    /// fewest substitutions, insertions, deletions and transpositions of two
    /// adjacent characters that turn `a` into `b`, where no substring is
    /// edited twice.
    ///
    /// That restriction is what separates it from the unrestricted distance,
    /// and the two only disagree at distance 3 or more (`ca` → `abc`), which
    /// nothing here asks about. Case-sensitive; see `isOneEdit` for the
    /// comparison spelling uses.
    public static func damerauLevenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a)
        let b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previousPrevious = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, previousPrevious[j - 2] + 1)
                }
                current[j] = best
            }
            (previousPrevious, previous, current) = (previous, current, previousPrevious)
        }
        return previous[b.count]
    }

    /// Whether `a` and `b` are exactly one edit apart, ignoring case.
    ///
    /// Exactly one, not "at most one": two words that differ only in case are
    /// the same word, and offering one for the other is not a correction.
    public static func isOneEdit(_ a: String, _ b: String) -> Bool {
        damerauLevenshtein(a.lowercased(), b.lowercased()) == 1
    }
}
