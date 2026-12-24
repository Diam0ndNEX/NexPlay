import SwiftUI
import UIKit
import Translation

// 8.18.0 On-device machine translation to English with Apple's Translation framework (iOS 18). After the language
// is downloaded once (iOS asks), nothing leaves the iPhone. Used by:
// - the cheat engine (names of items, switches, variables, skills, maps...),
// - RPG Maker MV/MZ games (12.5.0): when a game starts, every text of its data files (database, maps, common events,
//   troops) is translated ahead in the background, in the order the player meets it; what is on screen goes first, and a
//   message waits for its English (TranslationFeature, Core/TranslationScript.swift, Core/GameText.swift).
// Translations are kept per game in Translations/<game-uuid>/machine-en.json (original text -> English). An
// imported MTool TranslateFile.json wins over machine translations.

extension SettingsKey {
    /// Machine translation on for games without their own setting (default off).
    static let machineTranslation = "machineTranslation"
    /// Cheat engine shows English names.
    static let cheatEnglish = "cheatEnglishNames"
}

enum MachineTranslation {
    static let english = Locale.Language(identifier: "en")

    static func cacheURL(_ gameID: UUID) -> URL {
        let dir = TranslationStore.folder.appendingPathComponent(gameID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("machine-en.json")
    }

    static func load(_ gameID: UUID) -> [String: String] {
        guard let data = try? Data(contentsOf: cacheURL(gameID)),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    static func save(_ map: [String: String], gameID: UUID) {
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: cacheURL(gameID), options: .atomic)
        }
    }

    static func clear(_ gameID: UUID) {
        try? FileManager.default.removeItem(at: cacheURL(gameID))
    }

    private static func key(_ game: Game) -> String { "machineTranslation.\(game.id.uuidString)" }

    /// Per-game override, else the app setting. RPG Maker MV/MZ only.
    static func isEnabled(for game: Game) -> Bool {
        guard game.engine.isRPGMaker else { return false }
        if let value = UserDefaults.standard.object(forKey: key(game)) as? Bool { return value }
        return UserDefaults.standard.bool(forKey: SettingsKey.machineTranslation)
    }

    static func setEnabled(_ value: Bool?, for game: Game) {
        if let value { UserDefaults.standard.set(value, forKey: key(game)) } else { UserDefaults.standard.removeObject(forKey: key(game)) }
    }

    /// Text worth translating: it has letters of a script that isn't Latin (Japanese, Chinese, Korean, Cyrillic...).
    static func needsTranslation(_ text: String) -> Bool {
        text.count <= 4000 && GameText.isForeign(text)
    }

    /// The source language from a sample (12.5.0: GameText.language; many texts, so a few stray signs don't decide).
    static func guessSource(_ texts: [String]) -> Locale.Language? {
        GameText.language(of: Array(texts.prefix(4000))).map { Locale.Language(identifier: $0) }
    }

    static func languageName(_ language: Locale.Language?) -> String {
        guard let code = language?.languageCode?.identifier else { return "the game's language" }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// Whether iOS can translate from this language to English, and if it is downloaded.
    static func availability(from source: Locale.Language?) async -> LanguageAvailability.Status? {
        guard let source else { return nil }
        return await LanguageAvailability().status(from: source, to: english)
    }
}

/// Queues translation work for one `.translationTask` (a SwiftUI view must own the session).
/// 12.5.0: what the player is looking at (`urgent`) goes before the rest of the game, in small steps, and every step is
/// handed over at once (`progress`).
@MainActor
final class TranslationJobs: ObservableObject {
    private final class Job {
        let texts: [String]
        let urgent: Bool
        let progress: ([String: String], [String]) -> Void
        let done: ([String: String]) -> Void
        var index = 0
        var out: [String: String] = [:]

        init(texts: [String], urgent: Bool, progress: @escaping ([String: String], [String]) -> Void, done: @escaping ([String: String]) -> Void) {
            self.texts = texts
            self.urgent = urgent
            self.progress = progress
            self.done = done
        }
    }

    @Published var configuration: TranslationSession.Configuration?
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published var lastError: String?
    /// Ask iOS to download the language when it is missing (shows iOS's sheet).
    var mayDownload = true
    private var running = false
    private var prepared = false
    private var jobs: [Job] = []
    private var source: Locale.Language?

    /// `progress`: after every step, the English and the texts that got none. `done`: everything, at the end.
    func translate(_ texts: [String], from source: Locale.Language?, urgent: Bool = true,
                   progress: @escaping ([String: String], [String]) -> Void = { _, _ in }, done: @escaping ([String: String]) -> Void = { _ in }) {
        var seen = Set<String>()
        let unique = texts.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { done([:]); return }
        jobs.append(Job(texts: unique, urgent: urgent, progress: progress, done: done))
        total += unique.count
        if configuration == nil || source != self.source {
            self.source = source
            prepared = false
            configuration = TranslationSession.Configuration(source: source, target: MachineTranslation.english)
        } else if !running {
            configuration?.invalidate()
        }
    }

    func cancel() {
        let pending = jobs
        jobs = []
        pending.forEach { $0.done($0.out) }
        done = 0
        total = 0
    }

    /// Called by the view's `.translationTask`. Stays a while after the last job, so the next message starts at once.
    func run(_ session: TranslationSession) async {
        running = true
        defer { running = false }
        var idle = 0
        while !Task.isCancelled {
            guard let job = jobs.first(where: { $0.urgent }) ?? jobs.first else {
                idle += 1
                if idle > 400 { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
                continue
            }
            idle = 0
            if mayDownload && !prepared {
                do {
                    try await session.prepareTranslation()
                    prepared = true
                } catch {
                    if Task.isCancelled { return }
                    lastError = "The language for translation isn't on this device yet (\(error.localizedDescription))."
                    let failed = jobs
                    jobs = []
                    failed.forEach { $0.progress([:], Array($0.texts[$0.index...])); $0.done($0.out) }
                    done = 0
                    total = 0
                    continue
                }
            }
            if !job.urgent {
                // The rest of the game gives way to the player: a short break after each step, a long one when it gets hot.
                let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                try? await Task.sleep(nanoseconds: hot ? 5_000_000_000 : 40_000_000)
                if Task.isCancelled { return }
                if jobs.contains(where: { $0.urgent }) { continue }
            }
            let chunk = Array(job.texts[job.index..<min(job.index + (job.urgent ? 12 : 30), job.texts.count)])
            let english = await translate(chunk, with: session)
            // Stopped in the middle (another language, the view went away): the step is done again by the next run.
            if Task.isCancelled && english.isEmpty { return }
            guard jobs.contains(where: { $0 === job }) else { continue }
            job.index += chunk.count
            job.out.merge(english) { _, new in new }
            done += chunk.count
            job.progress(english, chunk.filter { english[$0] == nil })
            if job.index >= job.texts.count {
                jobs.removeAll { $0 === job }
                if jobs.isEmpty { done = 0; total = 0 }
                job.done(job.out)
            }
        }
    }

    private func translate(_ chunk: [String], with session: TranslationSession) async -> [String: String] {
        var out: [String: String] = [:]
        let requests = chunk.enumerated().map { offset, text in
            TranslationSession.Request(sourceText: Self.prepare(text), clientIdentifier: String(offset))
        }
        do {
            let responses = try await session.translations(from: requests)
            for response in responses {
                guard let id = response.clientIdentifier, let at = Int(id), at < chunk.count else { continue }
                let text = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { out[chunk[at]] = text }
            }
        } catch {
            if Task.isCancelled { return out }
            // One bad line can fail a whole step: try its lines one by one.
            for text in chunk where !Task.isCancelled {
                if let response = try? await session.translate(Self.prepare(text)) {
                    let english = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !english.isEmpty { out[text] = english }
                }
            }
            if out.isEmpty { lastError = error.localizedDescription }
        }
        return out
    }

    /// Japanese and Chinese lines of one message are one sentence split for the window: joined without a space.
    private static func prepare(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var out = ""
        for line in lines where !line.isEmpty {
            if let last = out.unicodeScalars.last, let first = line.unicodeScalars.first,
               last.value < 0x3000, first.value < 0x3000 {
                out += " "
            }
            out += line
        }
        return out
    }
}

extension View {
    /// Runs `jobs` with an on-device translation session owned by this view.
    func translationJobs(_ jobs: TranslationJobs) -> some View {
        modifier(TranslationJobsModifier(jobs: jobs))
    }
}

private struct TranslationJobsModifier: ViewModifier {
    @ObservedObject var jobs: TranslationJobs

    func body(content: Content) -> some View {
        content.translationTask(jobs.configuration) { session in
            await jobs.run(session)
        }
    }
}

/// A view that only owns a translation session (the player adds it, invisible, for translation while playing).
struct TranslationHostView: View {
    @ObservedObject var jobs: TranslationJobs

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationJobs(jobs)
    }
}

// MARK: - Game text

/// Every text an RPG Maker MV/MZ game shows from its data files, cut into the pieces the page asks for (GameText.swift).
enum GameTextExtractor {
    static func dataFolder(for game: Game) -> URL? {
        let entry = Paths.entryDirectory(for: game)
        for name in ["data", "Data", "DATA"] {
            let url = entry.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url }
        }
        return nil
    }

    /// In the order the player meets them: menus and names, the first map, common events, then the other maps.
    static func collect(for game: Game) -> [String] {
        guard let folder = dataFolder(for: game),
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        var names: [Int: String] = [:]
        func add(_ value: Any?, message: Bool = false) {
            guard let text = value as? String, !text.isEmpty, MachineTranslation.needsTranslation(text),
                  let pieces = GameText.pieces(text, message: message, names: names) else { return }
            for piece in pieces where GameText.isForeign(piece.key) && seen.insert(piece.key).inserted { result.append(piece.key) }
        }
        func json(_ name: String) -> Any? {
            guard let file = files.first(where: { $0.lowercased() == name }),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        func objects(_ name: String) -> [[String: Any]] {
            (json(name) as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        }
        func map(_ name: String) {
            guard let o = json(name) as? [String: Any] else { return }
            add(o["displayName"])
            for event in (o["events"] as? [Any]) ?? [] {
                for page in ((event as? [String: Any])?["pages"] as? [Any]) ?? [] { events((page as? [String: Any])?["list"], add: add) }
            }
        }
        for actor in objects("actors.json") {
            if let id = actor["id"] as? Int, let name = actor["name"] as? String { names[id] = name }
        }
        var first = ""
        if let o = json("system.json") as? [String: Any] {
            if let start = o["startMapId"] as? Int { first = String(format: "map%03d.json", start) }
            add(o["gameTitle"]); add(o["currencyUnit"])
            if let terms = o["terms"] as? [String: Any] {
                for k in ["commands", "basic", "params"] { (terms[k] as? [Any])?.forEach { add($0) } }
                (terms["messages"] as? [String: Any])?.values.forEach { add($0) }
            }
            for k in ["elements", "skillTypes", "weaponTypes", "armorTypes", "equipTypes"] { (o[k] as? [Any])?.forEach { add($0) } }
        }
        for o in objects("actors.json") { add(o["name"]); add(o["nickname"]); add(o["profile"]); add(o["profile"], message: true) }
        if !first.isEmpty { map(first) }
        for name in ["items.json", "skills.json", "weapons.json", "armors.json"] {
            for o in objects(name) { add(o["name"]); add(o["description"], message: true); add(o["message1"]); add(o["message2"]) }
        }
        for name in ["classes.json", "enemies.json", "states.json"] {
            for o in objects(name) { add(o["name"]); for k in ["message1", "message2", "message3", "message4"] { add(o[k]) } }
        }
        for o in objects("commonevents.json") { events(o["list"], add: add) }
        for file in files.map({ $0.lowercased() }).sorted() where file.hasPrefix("map") && file.hasSuffix(".json") && file != "mapinfos.json" && file != first {
            autoreleasepool { map(file) }
        }
        for o in objects("troops.json") {
            for page in (o["pages"] as? [Any]) ?? [] { events((page as? [String: Any])?["list"], add: add) }
        }
        return result
    }

    /// Show Text (101 + 401 lines) and Scroll Text (105 + 405) become one text each, lines joined with "\n" like
    /// Game_Message.allText(); choices (102), names (320, 324, 325) and MZ's speaker name are single texts.
    private static func events(_ value: Any?, add: (Any?, Bool) -> Void) {
        guard let list = value as? [[String: Any]] else { return }
        var block: [String] = []
        var blockCode = 0
        func flush() {
            if !block.isEmpty { add(block.joined(separator: "\n"), true) }
            block = []
            blockCode = 0
        }
        for command in list {
            let code = command["code"] as? Int ?? 0
            let params = command["parameters"] as? [Any] ?? []
            if (code == 401 || code == 405), blockCode == code || block.isEmpty {
                blockCode = code
                block.append(params.first as? String ?? "")
                continue
            }
            flush()
            switch code {
            case 101:
                if params.count > 4 { add(params[4], false) }
            case 102:
                (params.first as? [Any])?.forEach { add($0, false) }
            case 320, 324, 325:
                if params.count > 1 { add(params[1], false) }
            default:
                break
            }
        }
        flush()
    }
}
