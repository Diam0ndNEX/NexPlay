import AppIntents
import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

// 11.0.0: Shortcuts, Siri and Spotlight. Hidden games never leave NexPlay: not in the Shortcuts picker, not in
// Spotlight. The library is read from disk here, because iOS runs these without NexPlay's screens.

extension SettingsKey {
    /// Games in iOS search. Off until the player turns it on: titles would show outside the app.
    static let spotlightGames = "spotlightGames"
}

enum LibraryFile {
    /// library.json without hidden games and games of hidden collections.
    static func visibleGames() -> [Game] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: Paths.support.appendingPathComponent("library.json")),
              let games = try? decoder.decode([Game].self, from: data) else { return [] }
        var hidden = Set((UserDefaults.standard.stringArray(forKey: SettingsKey.hiddenGames) ?? []).compactMap { UUID(uuidString: $0) })
        if let data = try? Data(contentsOf: Paths.support.appendingPathComponent("Collections.json")),
           let collections = try? JSONDecoder().decode([GameCollection].self, from: data) {
            hidden.formUnion(collections.filter(\.isHidden).flatMap(\.gameIDs))
        }
        return games.filter { !hidden.contains($0.id) }
    }
}

struct GameEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Game"
    static let defaultQuery = GameEntityQuery()

    let id: UUID
    let name: String
    let engine: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(engine)")
    }

    init(_ game: Game) {
        id = game.id
        name = game.name
        engine = game.engine.title
    }
}

struct GameEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [GameEntity] {
        LibraryFile.visibleGames().filter { identifiers.contains($0.id) }.map { GameEntity($0) }
    }

    func entities(matching string: String) async throws -> [GameEntity] {
        LibraryFile.visibleGames()
            .compactMap { game in FuzzyMatch.score(string, in: game.name).map { (game, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(20).map { GameEntity($0.0) }
    }

    func suggestedEntities() async throws -> [GameEntity] {
        LibraryFile.visibleGames().sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(30).map { GameEntity($0) }
    }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case nothing(LocalizedStringResource)
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothing(let text): return text
        }
    }
}

@MainActor
enum IntentBridge {
    /// NexPlay may still be starting: waits up to 6 seconds for its state.
    static func play(_ id: UUID) async {
        for _ in 0..<60 {
            if let state = AppState.current {
                state.pendingPlay = id
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        AppLog.log("shortcuts: NexPlay didn't start in time")
    }
}

struct PlayGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Game"
    static let description = IntentDescription("Starts a game from your NexPlay library.")
    static let openAppWhenRun = true

    @Parameter(title: "Game") var game: GameEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$game)") }

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        await IntentBridge.play(game.id)
        return .result()
    }
}

struct ResumeLastGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Last Game"
    static let description = IntentDescription("Starts the game you played last.")
    static let openAppWhenRun = true

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        guard let last = LibraryFile.visibleGames().filter({ $0.lastPlayed != nil }).max(by: { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }) else {
            throw IntentFailure.nothing("You haven't played anything in NexPlay yet.")
        }
        await IntentBridge.play(last.id)
        return .result()
    }
}

struct SurpriseGameIntent: AppIntent {
    static let title: LocalizedStringResource = "Surprise Me"
    static let description = IntentDescription("Starts a random game you haven't finished.")
    static let openAppWhenRun = true

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        guard let pick = LibraryFile.visibleGames().filter({ $0.playStatus != .completed && $0.playStatus != .dropped }).randomElement() else {
            throw IntentFailure.nothing("There is no unfinished game in your library.")
        }
        await IntentBridge.play(pick.id)
        return .result()
    }
}

struct PlayTimeTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Time Today"
    static let description = IntentDescription("How many minutes you played in NexPlay today.")

    init() {}

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let minutes = Int(PlayJournal.shared.secondsToday() / 60)
        return .result(value: minutes, dialog: "You played \(minutes) minutes today.")
    }
}

struct NexPlayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumeLastGameIntent(), phrases: ["Resume my game in \(.applicationName)", "Continue playing in \(.applicationName)"],
                    shortTitle: "Resume Last Game", systemImageName: "play.fill")
        AppShortcut(intent: PlayGameIntent(), phrases: ["Play a game in \(.applicationName)", "Play \(\.$game) in \(.applicationName)"],
                    shortTitle: "Play Game", systemImageName: "gamecontroller.fill")
        AppShortcut(intent: SurpriseGameIntent(), phrases: ["Surprise me in \(.applicationName)"],
                    shortTitle: "Surprise Me", systemImageName: "dice.fill")
        AppShortcut(intent: PlayTimeTodayIntent(), phrases: ["How long did I play in \(.applicationName) today"],
                    shortTitle: "Play Time Today", systemImageName: "clock.fill")
    }
}

// MARK: - Spotlight

@MainActor
enum SpotlightIndex {
    private static let domain = "nexplay.games"
    private static var last: [String]?

    static var isOn: Bool { UserDefaults.standard.bool(forKey: SettingsKey.spotlightGames) }

    static func update(_ games: [Game], hidden: Set<UUID>) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let shown = isOn ? games.filter { !hidden.contains($0.id) } : []
        let stamp = shown.map { "\($0.id)\($0.name)" }
        guard stamp != last else { return }
        let first = last == nil
        last = stamp
        // Nothing was ever indexed and nothing is to be.
        if shown.isEmpty && first && !isOn && !UserDefaults.standard.bool(forKey: "spotlightUsed") { return }
        UserDefaults.standard.set(true, forKey: "spotlightUsed")
        let items = shown.map { game -> CSSearchableItem in
            let set = CSSearchableItemAttributeSet(contentType: .item)
            set.title = game.name
            set.contentDescription = game.engine.title
            set.keywords = ["game", "NexPlay", game.engine.badge]
            set.thumbnailData = CoverCache.cached(for: game)?.jpegData(compressionQuality: 0.7)
            return CSSearchableItem(uniqueIdentifier: game.id.uuidString, domainIdentifier: domain, attributeSet: set)
        }
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            guard !items.isEmpty else { return }
            CSSearchableIndex.default().indexSearchableItems(items) { error in
                if let error { AppLog.log("spotlight: \(error.localizedDescription)") }
            }
        }
    }

    static func gameID(_ activity: NSUserActivity) -> UUID? {
        (activity.userInfo?[CSSearchableItemActivityIdentifier] as? String).flatMap { UUID(uuidString: $0) }
    }
}
