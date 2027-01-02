import Foundation

/// 12.6.0: reads NexPlay's logs and says what went wrong in plain words, for the Logs screen and the logs ZIP
/// (`problems.txt`). Foundation only: tools/tests/logic/main.swift tests it.
struct LogDigest {
    enum Level: Int, Comparable {
        case info, warning, error
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// One logged line, with the indented lines under it (a crash's call stack).
    struct Entry: Equatable {
        let id: Int
        /// As written ("HH:mm:ss" in a game log, date and time in the app log), empty when the line has none.
        let time: String
        let text: String
        let level: Level
    }

    struct Problem: Equatable {
        /// Stable id of the kind, e.g. "graphics".
        let kind: String
        let title: String
        let advice: String
        let level: Level
        var count: Int
        var lastTime: String
        var example: String
    }

    let entries: [Entry]
    /// Worst first, then the most frequent.
    let problems: [Problem]

    var errorCount: Int { entries.filter { $0.level == .error }.count }
    var warningCount: Int { entries.filter { $0.level == .warning }.count }

    private struct Rule {
        let kind: String
        let level: Level
        /// Any of these, in the lower-cased line.
        let words: [String]
        let title: String
        let advice: String
    }

    /// The first rule that matches a line wins, so the specific ones come first.
    private static let rules: [Rule] = [
        Rule(kind: "crash", level: .error, words: ["crash:", "did not end cleanly", "system crash report"],
             title: "NexPlay closed unexpectedly", advice: "Send the logs ZIP; it has the crash report."),
        Rule(kind: "freeze", level: .error, words: ["freeze: the main thread has not answered", "has not served uikit", "system hang report"],
             title: "NexPlay stopped responding", advice: "Note what you tapped last and send the logs ZIP."),
        Rule(kind: "processStopped", level: .error, words: ["web content process stopped", "the game was stopped 3 times"],
             title: "iOS stopped the game", advice: "Usually memory. Close other apps; turn off options that load all pictures."),
        Rule(kind: "graphicsLost", level: .warning, words: ["context lost", "graphics reset"],
             title: "iOS reset the graphics", advice: "NexPlay repairs the picture; if it stays black use Restart Picture."),
        Rule(kind: "graphicsStart", level: .error, words: ["failed to initialize graphics", "no graphics yet", "could not create a webgl"],
             title: "The graphics could not start", advice: "Close NexPlay completely and open it again."),
        Rule(kind: "memory", level: .error, words: ["out of memory", "out-of-memory", "memory warning"],
             title: "Memory ran out", advice: "Close other apps before playing."),
        Rule(kind: "audio", level: .warning, words: ["restarting the sound", "sound didn't", "audio: interrupted", "failed to load audio"],
             title: "The sound had trouble", advice: "Game Panel > Repair Sound."),
        Rule(kind: "saveFailed", level: .error,
             words: ["save state failed", "save migration failed", "couldn't be saved", "could not rescue saves", "library.json could not", "backup of"],
             title: "Something could not be saved", advice: "Make a backup of your saves and send the logs ZIP."),
        Rule(kind: "missing", level: .warning, words: ["failed to load:", "file not found", "start page could not be served"],
             title: "The game asked for files that are missing", advice: "Import the game again, or check that its files are complete."),
        Rule(kind: "script", level: .error,
             words: ["game error screen:", "error: ", "unhandled rejection:", "uncaught", "traceback", "script error"],
             title: "The game reported script errors", advice: "If the game stops, turn off mods and plugins you added."),
        Rule(kind: "jit", level: .warning, words: ["jit: pairing import failed", "jit: own connection failed", "jit: helper", "jit failed"],
             title: "JIT could not be turned on", advice: "Check LocalDevVPN and the pairing file (Settings > JIT & Performance)."),
        Rule(kind: "network", level: .warning, words: ["download failed", "download: connection lost", "sync failed", "local server could not start"],
             title: "A download or connection failed", advice: "Check the connection and try again."),
        Rule(kind: "import", level: .error, words: ["import failed"],
             title: "An import failed", advice: "Check that the archive opens and the device has free space."),
    ]

    /// "script" words are too wide for these: they are NexPlay's own notes, not the game's errors.
    private static let notScript = ["console.log:", "console.info:", "console.debug:"]

    private static func rule(for lower: String) -> Rule? {
        for rule in rules where rule.words.contains(where: { lower.contains($0) }) {
            if rule.kind == "script", notScript.contains(where: { lower.hasPrefix($0) }) { continue }
            // "jit: helper prepare: ..." is only a problem when it says so.
            if rule.kind == "jit", lower.hasPrefix("jit: helper"), !lower.contains("fail"), !lower.contains("error") { continue }
            return rule
        }
        return nil
    }

    private static func plainLevel(_ lower: String) -> Level {
        if lower.hasPrefix("console.error:") { return .error }
        if lower.hasPrefix("console.warn:") { return .warning }
        if notScript.contains(where: { lower.hasPrefix($0) }) { return .info }
        if lower.contains("failed") || lower.contains("couldn't") || lower.contains("could not") { return .warning }
        return .info
    }

    /// Splits "2027-01-02 19:15:00  text" and "19:15:00  text" into time and text.
    static func split(_ line: Substring) -> (time: String, text: String) {
        guard let gap = line.range(of: "  ") else { return ("", String(line)) }
        let head = line[line.startIndex..<gap.lowerBound]
        let looksLikeTime = head.count >= 8 && head.count <= 19 && head.contains(":")
            && head.allSatisfy { $0.isNumber || $0 == ":" || $0 == "-" || $0 == " " }
        return looksLikeTime ? (String(head), String(line[gap.upperBound...])) : ("", String(line))
    }

    init(text: String) {
        var raw: [(time: String, text: String)] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("    "), !raw.isEmpty {
                // A crash stack can be 40 lines; they belong to the line above.
                raw[raw.count - 1].text += "\n" + line
            } else {
                raw.append(LogDigest.split(line))
            }
        }
        var list: [Entry] = []
        var found: [String: Problem] = [:]
        list.reserveCapacity(raw.count)
        for (index, item) in raw.enumerated() {
            let first = item.text.split(separator: "\n").first.map(String.init) ?? item.text
            let lower = first.lowercased()
            if let rule = LogDigest.rule(for: lower) {
                list.append(Entry(id: index, time: item.time, text: item.text, level: rule.level))
                var problem = found[rule.kind] ?? Problem(kind: rule.kind, title: rule.title, advice: rule.advice,
                                                          level: rule.level, count: 0, lastTime: "", example: "")
                problem.count += 1
                problem.lastTime = item.time
                problem.example = String(first.prefix(300))
                found[rule.kind] = problem
            } else {
                list.append(Entry(id: index, time: item.time, text: item.text, level: LogDigest.plainLevel(lower)))
            }
        }
        entries = list
        problems = found.values.sorted {
            if $0.level != $1.level { return $0.level > $1.level }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.kind < $1.kind
        }
    }

    /// Lines for the Logs screen: at or above `level`, containing `search`; the newest `limit`.
    func filtered(level: Level = .info, search: String = "", limit: Int = 2000) -> [Entry] {
        let wanted = search.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = entries.filter { $0.level >= level && (wanted.isEmpty || $0.text.lowercased().contains(wanted)) }
        return matches.count > limit ? Array(matches.suffix(limit)) : matches
    }

    /// The text of problems.txt in the logs ZIP.
    static func report(_ logs: [(name: String, text: String)]) -> String {
        var out: [String] = []
        for log in logs {
            let digest = LogDigest(text: log.text)
            guard !digest.problems.isEmpty else { continue }
            out.append("== \(log.name)")
            for problem in digest.problems {
                out.append("\(problem.level == .error ? "ERROR" : "warning") \(problem.count)x \(problem.title) (last \(problem.lastTime))")
                out.append("    \(problem.example)")
            }
        }
        return out.isEmpty ? "No known problems in the logs." : out.joined(separator: "\n")
    }
}
