import Foundation

/// 12.1.0: names for games that don't tell their own: the archive's file name without what download pages add to it
/// ("Marble-windows-v1.6.1" -> "Marble"), and the name in a Godot game's settings. Tested by tools/tests/logic.
enum GameNaming {
    private static let platforms: Set<String> = ["windows", "win", "win32", "win64", "x64", "x86", "x86_64", "amd64", "64bit", "32bit",
                                                 "64-bit", "32-bit", "pc", "linux", "mac", "macos", "osx", "web", "html5", "webgl",
                                                 "desktop", "portable", "universal"]

    /// The name without platform words and version numbers at its end. A name of nothing else stays as it is.
    static func clean(_ file: String) -> String {
        var words = file.replacingOccurrences(of: "x86_64", with: "x64")
            .components(separatedBy: CharacterSet(charactersIn: " _-+"))
            .filter { !$0.isEmpty }
        let plain = file.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        var cut = false
        while words.count > 1, let last = words.last {
            let bare = last.trimmingCharacters(in: CharacterSet(charactersIn: "()[]")).lowercased()
            guard platforms.contains(bare) || isVersion(bare) else { break }
            words.removeLast()
            cut = true
        }
        guard cut, let first = words.first, let last = words.last,
              let start = file.range(of: first), let end = file.range(of: last, options: .backwards, range: start.lowerBound..<file.endIndex)
        else { return plain }
        // The rest keeps its own spelling ("Spider-Quest"), only underscores become spaces.
        return String(file[start.lowerBound..<end.upperBound]).replacingOccurrences(of: "_", with: " ")
    }

    /// "v2", "1.6.1", "v0.9b", but not "2" or "2077", which belong to a title.
    static func isVersion(_ word: String) -> Bool {
        let marked = word.hasPrefix("v")
        let rest = marked ? word.dropFirst() : Substring(word)
        guard let first = rest.first, first.isNumber else { return false }
        let digits = rest.last.map { "abc".contains($0) } == true ? rest.dropLast() : rest
        guard digits.allSatisfy({ $0.isNumber || $0 == "." }) else { return false }
        return marked || digits.contains(".")
    }

    /// `application/config/name` in a Godot project.binary: key, length of the value, type 4 (text), length, UTF-8.
    static func godotName(in settings: Data) -> String? {
        let data = Data(settings)
        guard let key = data.range(of: Data("application/config/name".utf8)) else { return nil }
        func number(_ at: Int) -> Int? {
            guard at + 4 <= data.count else { return nil }
            return Int(data[at]) | Int(data[at + 1]) << 8 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 24
        }
        let at = key.upperBound
        guard number(at + 4) == 4, let length = number(at + 8), length > 0, length < 400, at + 12 + length <= data.count else { return nil }
        let name = String(decoding: data[(at + 12)..<(at + 12 + length)], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return name.isEmpty || name == "New Game Project" || name == "New Project" ? nil : name
    }
}
