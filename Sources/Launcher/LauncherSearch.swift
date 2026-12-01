import Foundation

/// Type-to-search ranking for launcher items on the current page.
public enum LauncherSearch {
    /// How well `name` matches `query`. Lower is better; `nil` means no match.
    ///
    /// 0. name starts with the query ("saf" → "Safari")
    /// 1. a word starts with the query ("set" → "System Settings")
    /// 2. word initials start with the query ("vsc" → "Visual Studio Code")
    /// 3. the query appears anywhere ("note" → "OneNote")
    public static func matchScore(query: String, name: String) -> Int? {
        let q = normalize(query)
        guard !q.isEmpty else { return nil }
        let n = normalize(name)
        if n.hasPrefix(q) { return 0 }

        let words = splitWords(name).map(normalize)
        if words.contains(where: { $0.hasPrefix(q) }) { return 1 }

        let initials = String(words.compactMap(\.first))
        if q.count >= 2, initials.hasPrefix(q) { return 2 }

        if n.contains(q) { return 3 }
        return nil
    }

    /// Index of the best match in `names`, preferring better scores, then shorter names, then earlier items.
    public static func bestMatchIndex(query: String, names: [String]) -> Int? {
        var best: (index: Int, score: Int, length: Int)?
        for (index, name) in names.enumerated() {
            guard let score = matchScore(query: query, name: name) else { continue }
            if let current = best, (current.score, current.length) <= (score, name.count) {
                continue
            }
            best = (index, score, name.count)
        }
        return best?.index
    }

    /// Scores an item against `query`. Display-name matches always outrank shortcut destination/domain matches.
    public static func matchScore(query: String, item: OrbitalItem) -> Int? {
        if let nameScore = matchScore(query: query, name: item.displayName) {
            return nameScore
        }
        if case .shortcut(let shortcut) = item.kind,
           let destScore = matchScore(query: query, name: shortcut.searchDestination) {
            return 4 + destScore
        }
        return nil
    }

    /// Index of the best matching item, checking display names first and shortcut destinations second.
    public static func bestMatchIndex(query: String, items: [OrbitalItem]) -> Int? {
        var best: (index: Int, score: Int, length: Int)?
        for (index, item) in items.enumerated() {
            guard let score = matchScore(query: query, item: item) else { continue }
            let length = item.displayName.count
            if let current = best, (current.score, current.length) <= (score, length) {
                continue
            }
            best = (index, score, length)
        }
        return best?.index
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Splits on non-alphanumerics and camel-case boundaries ("OneNote" → ["One", "Note"]).
    static func splitWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""
                previous = nil
                continue
            }
            if let previous, previous.isLowercase, character.isUppercase, !current.isEmpty {
                words.append(current)
                current = ""
            }
            current.append(character)
            previous = character
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
