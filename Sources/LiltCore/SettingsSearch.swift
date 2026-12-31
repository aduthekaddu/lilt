import Foundation

/// Finds a setting by what somebody types to find it.
public enum SettingsSearch {
    /// How well `query` names something, from 0, or nil when it does not. Every word of the query has to be there: in the
    /// title, in the other words people may look for, or in the name of the page. The start of a word is enough, and one
    /// wrong letter is forgiven in a longer one.
    public static func rank(_ query: String, title: String, words: String, page: String) -> Int? {
        let asked = Self.words(in: query)
        guard !asked.isEmpty else { return nil }
        let places = [Self.words(in: title), Self.words(in: words), Self.words(in: page)]
        var rank = 0
        for word in asked {
            guard let place = places.firstIndex(where: { $0.contains { $0.hasPrefix(word) } }) ?? misspelled(word, in: places) else { return nil }
            rank += place
        }
        // What starts as the query does comes before what only has it somewhere.
        return rank * 2 + (places[0].first?.hasPrefix(asked[0]) == true ? 0 : 1)
    }

    /// After everything that is spelled right.
    private static func misspelled(_ word: String, in places: [[String]]) -> Int? {
        guard word.count >= 4 else { return nil }
        return places.firstIndex { $0.contains { isOneSlipAway(Array(word), from: Array($0)) } }.map { $0 + places.count }
    }

    /// Lower case, without accents, and split where a word ends.
    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// One letter too many, too few, wrong, or swapped with the next, against the start of `word`.
    private static func isOneSlipAway(_ typed: [Character], from word: [Character]) -> Bool {
        guard let slip = zip(typed, word).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else {
            // Everything typed is there, or one letter more than there is.
            return typed.count <= word.count + 1
        }
        let typedRest = typed[(slip + 1)...], wordRest = word[(slip + 1)...]
        return wordRest.starts(with: typedRest)
            || word[slip...].starts(with: typedRest)
            || (wordRest.starts(with: typed[slip...]))
            || (slip + 1 < typed.count && slip + 1 < word.count && typed[slip] == word[slip + 1] && typed[slip + 1] == word[slip]
                && word[(slip + 2)...].starts(with: typed[(slip + 2)...]))
    }
}
