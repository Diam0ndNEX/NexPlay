import Foundation

// 11.0.0: the library's search language. Foundation only (tools/tests/logic).
//   zelda            words found in the title, developer, tags, notes or engine
//   engine:mz        also mv, godot, renpy, pc ...
//   status:playing   backlog, playing, onhold, completed, dropped
//   tag:rpg          a tag that starts like this
//   rating:4         four stars or more
//   is:favorite      also new, unplayed, played, modded
//   -word            leaves out what matches

/// What the search looks at. Built from a `Game` by `SearchFields.init(game:)` in LibraryTools.swift.
struct SearchFields {
    var title: String
    var developer = ""
    var engine: [String] = []
    var status = ""
    var tags: [String] = []
    var notes = ""
    var rating = 0
    var flags: Set<String> = []
}

struct SearchQuery: Equatable {
    enum Term: Equatable {
        case word(String)
        case engine(String)
        case status(String)
        case tag(String)
        case rating(Int)
        case flag(String)
    }

    struct Part: Equatable {
        let term: Term
        let excluded: Bool
    }

    let parts: [Part]
    var isEmpty: Bool { parts.isEmpty }

    init(_ text: String) {
        parts = SearchQuery.split(text).compactMap { raw in
            var token = raw
            var excluded = false
            if token.hasPrefix("-"), token.count > 1 {
                excluded = true
                token.removeFirst()
            }
            guard let term = SearchQuery.term(token) else { return nil }
            return Part(term: term, excluded: excluded)
        }
    }

    /// Words, keeping "quoted phrases" together (also after a colon: tag:"visual novel").
    static func split(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" || character == "\u{201C}" || character == "\u{201D}" {
                quoted.toggle()
            } else if character.isWhitespace && !quoted {
                if !current.isEmpty { tokens.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func term(_ token: String) -> Term? {
        let folded = fold(token)
        if let colon = folded.firstIndex(of: ":") {
            let key = String(folded[..<colon])
            let value = String(folded[folded.index(after: colon)...])
            let known = ["engine", "status", "tag", "rating", "stars", "is"].contains(key)
            // A filter still being typed ("status:") doesn't empty the list.
            if known && value.isEmpty { return nil }
            switch key {
            case "engine": return .engine(squash(value))
            case "status": return .status(squash(value))
            case "tag": return .tag(value)
            case "rating", "stars": return Int(value.filter(\.isNumber)).map { .rating($0) }
            case "is": return .flag(squash(value))
            default: break
            }
        }
        return folded.isEmpty ? nil : .word(folded)
    }

    func matches(_ fields: SearchFields) -> Bool {
        parts.allSatisfy { part in SearchQuery.matches(part.term, fields) != part.excluded }
    }

    private static func matches(_ term: Term, _ fields: SearchFields) -> Bool {
        switch term {
        case .word(let word):
            let places = [fields.title, fields.developer, fields.notes] + fields.engine + fields.tags
            return places.contains { fold($0).contains(word) }
        case .engine(let value):
            return fields.engine.contains { squash(fold($0)).hasPrefix(value) }
        case .status(let value):
            return squash(fold(fields.status)).hasPrefix(value)
        case .tag(let value):
            return fields.tags.contains { fold($0).hasPrefix(value) }
        case .rating(let stars):
            return fields.rating >= stars
        case .flag(let value):
            return fields.flags.contains { $0.hasPrefix(value) }
        }
    }

    /// Lower case without accents, so "pokemon" finds "Pokémon".
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func squash(_ text: String) -> String {
        text.filter { $0.isLetter || $0.isNumber }
    }
}

/// Finds things by a few typed letters (the command palette): "kpr" finds "Karryn's Prison".
enum FuzzyMatch {
    /// Higher is better, nil = no match.
    static func score(_ query: String, in text: String) -> Int? {
        let needle = Array(SearchQuery.fold(query).filter { !$0.isWhitespace })
        guard !needle.isEmpty else { return 0 }
        let hay = Array(SearchQuery.fold(text))
        let joined = String(hay)
        let plain = SearchQuery.fold(query).trimmingCharacters(in: .whitespaces)
        if joined == plain { return 1000 }
        if joined.hasPrefix(plain) { return 800 - min(hay.count, 200) }
        if joined.contains(" " + plain) { return 650 - min(hay.count, 200) }
        if joined.contains(plain) { return 500 - min(hay.count, 200) }
        var index = 0
        var score = 0
        var last = -2
        for (position, character) in hay.enumerated() where index < needle.count {
            guard character == needle[index] else { continue }
            let wordStart = position == 0 || !(hay[position - 1].isLetter || hay[position - 1].isNumber)
            score += wordStart ? 12 : (position == last + 1 ? 6 : 1)
            last = position
            index += 1
        }
        guard index == needle.count else { return nil }
        // Letters scattered through a long text aren't a match worth showing.
        guard score >= needle.count * 5 else { return nil }
        return min(score, 250)
    }
}
