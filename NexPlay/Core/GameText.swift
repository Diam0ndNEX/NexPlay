import Foundation

/// 12.5.0: how a text of an RPG Maker game is cut for translation. TranslationScript.swift (JavaScript, in the running game)
/// does exactly the same, so a text translated ahead of time is found again: tools/tests/translate_test.js compares both.
enum GameText {
    /// One piece: `key` is what is translated, `before` and `after` are the codes kept around it.
    struct Piece: Equatable {
        var before = ""
        var key = ""
        var after = ""
    }

    static func isForeign(_ text: String) -> Bool {
        text.unicodeScalars.contains { isForeign($0.value) }
    }

    private static func isForeign(_ v: UInt32) -> Bool {
        switch v {
        case 0x3041...0x3096, 0x30A1...0x30FA, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9D,
             0xAC00...0xD7AF, 0x1100...0x11FF, 0x0400...0x04FF: return true
        default: return false
        }
    }

    /// The language of a game from many of its texts: "ja", "zh-Hans", "zh-Hant", "ko", "ru", or nil. A Chinese translation of
    /// a Japanese game keeps a few Japanese lines, so single kana don't decide; "・" and "ー" count for nothing.
    static func language(of texts: [String]) -> String? {
        var kana = 0, han = 0, hangul = 0, cyrillic = 0, traditional = 0, simplified = 0
        for text in texts {
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x3041...0x3096, 0x30A1...0x30FA, 0xFF66...0xFF9D: kana += 1
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                    han += 1
                    if "們說這為對時來個過還沒嗎麼與會學國".unicodeScalars.contains(scalar) { traditional += 1 }
                    if "们说这为对时来个过还没吗么与会学国".unicodeScalars.contains(scalar) { simplified += 1 }
                case 0xAC00...0xD7AF, 0x1100...0x11FF: hangul += 1
                case 0x0400...0x04FF: cyrillic += 1
                default: break
                }
            }
        }
        let most = max(kana + han, hangul, cyrillic)
        guard most > 0 else { return nil }
        if hangul == most { return "ko" }
        if cyrillic == most { return "ru" }
        if kana * 8 >= han { return "ja" }
        return traditional > simplified ? "zh-Hant" : "zh-Hans"
    }

    // MARK: Cutting

    private static let codes = try? NSRegularExpression(pattern: #"\\[A-Za-z]+\[[^\]]*\]|\\[A-Za-z]+<[^>]*>|\\[A-Za-z]+|\\[{}\\$.|!<>^]"#)
    private static let ruby: Set<String> = ["r", "rb", "ruby", "f"]
    private static let opening: Set<Character> = ["「", "『", "（", "(", "“", "\""]
    private static let ending: Set<Character> = ["。", "、", "！", "？", "…", "!", "?", ".", ","]
    private static let marks: Set<Character> = ["・", "●", "■", "◆", "◇", "○", "※", "★", "☆", "→", "▼", "▶", "＊", "*", "-"]

    static func strip(_ text: String) -> String {
        guard let codes else { return trim(text) }
        return trim(codes.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: ""))
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: blanks) }
    private static let blanks = CharacterSet(charactersIn: " \t\r\n\u{3000}\u{a0}")

    /// The pieces of a text, one block of lines each, joined again with "\n". `message`: its lines flow together (a message, a
    /// description); otherwise every line stands alone. nil = it holds something only the running game knows (\V, \P, \G).
    static func pieces(_ text: String, message: Bool, names: [Int: String]) -> [Piece]? {
        let lines = text.components(separatedBy: "\n")
        var out: [Piece] = []
        var block: [String] = []
        func flush() -> Bool {
            guard !block.isEmpty else { return true }
            let joined = block.joined(separator: "\n")
            block = []
            guard let piece = piece(joined, names: names) else { return false }
            out.append(piece)
            return true
        }
        for (index, line) in lines.enumerated() {
            let bare = strip(line)
            if !message || bare.isEmpty {
                guard flush() else { return nil }
                block = [line]
                guard flush() else { return nil }
                continue
            }
            if let first = bare.first, marks.contains(first), !flush() { return nil }
            block.append(line)
            if index == 0, lines.count > 1, isSpeaker(line, bare, next: strip(lines[1])), !flush() { return nil }
        }
        return flush() ? out : nil
    }

    private static func isSpeaker(_ line: String, _ bare: String, next: String) -> Bool {
        if bare.hasPrefix("【"), let end = bare.firstIndex(of: "】"), bare.distance(from: end, to: bare.endIndex) <= 2 { return true }
        guard bare.unicodeScalars.count <= 14, let first = bare.first, let last = bare.last, let other = next.first else { return false }
        if opening.contains(first) || ending.contains(last) { return false }
        return opening.contains(other) || line.range(of: #"^\\[Cc]\[[1-9][0-9]*\].*\\[Cc]\[0\]\s*$"#, options: .regularExpression) != nil
    }

    private static func piece(_ text: String, names: [Int: String]) -> Piece? {
        let ns = text as NSString
        var piece = Piece()
        var body = ""
        var cursor = 0
        for match in codes?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            body += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let code = ns.substring(with: match.range)
            let name = String(code.dropFirst().prefix { $0.isASCII && $0.isLetter }).lowercased()
            let inside = code.last == "]" ? String(code.dropFirst(name.count + 2).dropLast()) : nil
            if let inside {
                if name == "n" {
                    guard let number = Int(inside), let known = names[number] else { return nil }
                    body += known
                    continue
                }
                if name == "v" || name == "p" { return nil }
                if ruby.contains(name), isForeign(inside) {
                    body += String(inside.prefix { $0 != "," && $0 != "|" && $0 != "、" })
                    continue
                }
            } else if name == "g", code.count == 2 { return nil }
            if trim(body).isEmpty { piece.before += code; continue }
            if code == "\\^" { piece.after += code; continue }
            // Colours, sizes and pauses inside a sentence would cut it in two; anything else moves to the front.
            if name == "c" || (name.isEmpty && code != "\\$" && code != "\\\\") { continue }
            piece.before += code
        }
        body += ns.substring(from: cursor)
        piece.key = joined(body)
        return piece
    }

    /// Lines of one sentence, cut only for the window: Japanese and Chinese without a space between them.
    static func joined(_ text: String) -> String {
        var out = ""
        for part in text.components(separatedBy: "\n") {
            let line = trim(part)
            guard let first = line.unicodeScalars.first else { continue }
            if let last = out.unicodeScalars.last, last.value < 0x2000 || first.value < 0x2000 { out += " " }
            out += line
        }
        return out
    }
}
