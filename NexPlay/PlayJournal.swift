import SwiftUI
import UIKit

// 11.0.0: the play journal. Every engine adds its play time through LibraryStore.mutate, so that is the one place that
// feeds it: when a game's playSeconds grows, the added stretch becomes a journal line.
// On disk: Application Support/NexPlay/Journal.jsonl, one PlaySession per line, only ever appended to (a crash or exit(0)
// can cost at most the line being written). Core/JournalMath.swift does the arithmetic.

extension SettingsKey {
    static let dailyGoalMinutes = "dailyGoalMinutes"          // 0 = off
    static let breakReminderMinutes = "breakReminderMinutes"  // 0 = off
    static let journalEnabled = "journalEnabled"
    static let journalKeys: [String] = [dailyGoalMinutes, breakReminderMinutes, journalEnabled]
    /// Unlock dates of trophies ([id: timeIntervalSince1970]); not a setting, Reset leaves it.
    static let trophyDates = "trophyDates"
}

@MainActor
final class PlayJournal: ObservableObject {
    static let shared = PlayJournal()

    /// Oldest first, pieces of one sitting joined.
    @Published private(set) var sessions: [PlaySession] = []
    private let url = Paths.support.appendingPathComponent("Journal.jsonl")
    private let writer = DispatchQueue(label: "NexPlay.journal", qos: .utility)

    private init() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let decoder = JSONDecoder()
        let pieces = text.split(separator: "\n").compactMap { try? decoder.decode(PlaySession.self, from: Data($0.utf8)) }
        sessions = JournalMath.joined(pieces)
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: SettingsKey.journalEnabled) as? Bool ?? true }

    /// A stretch of play that ended now.
    func add(_ game: Game, seconds: Double) {
        guard isEnabled, seconds >= 5, seconds.isFinite, seconds < 86_400 else { return }
        let piece = PlaySession(gameID: game.id, name: game.name, engine: game.engine.rawValue,
                                start: Date().addingTimeInterval(-seconds), seconds: seconds)
        let tail = Array(sessions.suffix(1))
        sessions = Array(sessions.dropLast(tail.count)) + JournalMath.joined(tail + [piece])
        guard let line = try? JSONEncoder().encode(piece) else { return }
        // Written before anything else can end the app (Windows games close NexPlay with exit(0)).
        writer.sync { PlayJournal.append(line, to: url) }
    }

    nonisolated private static func append(_ line: Data, to url: URL) {
        var data = line
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func rewrite() {
        let encoder = JSONEncoder()
        var data = Data()
        for session in sessions {
            if let line = try? encoder.encode(session) {
                data.append(line)
                data.append(0x0A)
            }
        }
        let target = url
        writer.sync { try? data.write(to: target, options: .atomic) }
    }

    /// Removes a game's lines (a hidden game that is deleted leaves no trace here).
    func forget(_ gameID: UUID) {
        guard sessions.contains(where: { $0.gameID == gameID }) else { return }
        sessions.removeAll { $0.gameID == gameID }
        rewrite()
    }

    func clear() {
        sessions = []
        rewrite()
    }

    /// Adds sessions from a backup; ones already here (same id, or the same game at the same moment) are skipped.
    func merge(_ other: [PlaySession]) -> Int {
        let ids = Set(sessions.map(\.id))
        let moments = Set(sessions.map { "\($0.gameID)-\(Int($0.start.timeIntervalSince1970 / 60))" })
        let fresh = other.filter {
            !ids.contains($0.id) && !moments.contains("\($0.gameID)-\(Int($0.start.timeIntervalSince1970 / 60))")
        }
        guard !fresh.isEmpty else { return 0 }
        sessions = JournalMath.joined(sessions + fresh)
        rewrite()
        return fresh.count
    }

    func sessions(of gameID: UUID) -> [PlaySession] {
        sessions.filter { $0.gameID == gameID }
    }

    func secondsToday(excluding hidden: Set<UUID> = []) -> Double {
        let start = Calendar.current.startOfDay(for: Date())
        return sessions.reversed().prefix { $0.end > start }.reduce(0) { total, session in
            hidden.contains(session.gameID) ? total : total + min(session.seconds, session.end.timeIntervalSince(start))
        }
    }
}

// MARK: - Numbers for the screens

/// Everything Home and Activity show about playing, worked out once per redraw. `hidden` = games behind the privacy
/// lock: neither their names nor their time appear while it is locked.
struct PlaySummary {
    let sessions: [PlaySession]
    let perDay: [Date: Double]
    let week: [PlayDay]
    let today: Double
    let weekTotal: Double
    let streak: Int
    let bestStreak: Int

    init(_ all: [PlaySession], hidden: Set<UUID>, now: Date = Date()) {
        let calendar = Calendar.current
        sessions = hidden.isEmpty ? all : all.filter { !hidden.contains($0.gameID) }
        perDay = JournalMath.perDay(sessions, calendar: calendar)
        week = JournalMath.lastDays(7, perDay: perDay, now: now, calendar: calendar)
        today = week.last?.seconds ?? 0
        weekTotal = week.reduce(0) { $0 + $1.seconds }
        let runs = JournalMath.streak(perDay: perDay, now: now, calendar: calendar)
        streak = runs.current
        bestStreak = runs.best
    }

    static var goalSeconds: Double {
        Double(UserDefaults.standard.integer(forKey: SettingsKey.dailyGoalMinutes)) * 60
    }
}

// MARK: - Trophies

@MainActor
enum TrophyCase {
    static func facts(games: [Game], sessions: [PlaySession]) -> TrophyFacts {
        let calendar = Calendar.current
        var facts = TrophyFacts()
        facts.games = games.count
        facts.engines = Set(games.map(\.engine)).count
        facts.hours = games.reduce(0) { $0 + $1.playSeconds } / 3600
        facts.sessions = sessions.count
        facts.bestStreak = JournalMath.streak(perDay: JournalMath.perDay(sessions, calendar: calendar), now: Date(), calendar: calendar).best
        facts.completed = games.filter { $0.playStatus == .completed }.count
        facts.favorites = games.filter(\.isFavorite).count
        facts.rated = games.filter { ($0.rating ?? 0) > 0 }.count
        facts.topGameHours = (games.map(\.playSeconds).max() ?? 0) / 3600
        facts.longestSessionHours = (sessions.map(\.seconds).max() ?? 0) / 3600
        facts.started = games.filter { $0.playCount > 0 }.count
        facts.nightSessions = sessions.filter { calendar.component(.hour, from: $0.start) < 4 }.count
        var perDay: [Date: Set<UUID>] = [:]
        for session in sessions { perDay[calendar.startOfDay(for: session.start), default: []].insert(session.gameID) }
        facts.gamesInOneDay = perDay.values.map(\.count).max() ?? 0
        return facts
    }

    static func dates() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: SettingsKey.trophyDates) as? [String: Double] ?? [:]
    }

    /// Records newly unlocked trophies and returns them. The first check ever only records (an existing library would
    /// otherwise announce a dozen at once).
    @discardableResult
    static func check(games: [Game]) -> [Trophy] {
        let first = UserDefaults.standard.dictionary(forKey: SettingsKey.trophyDates) == nil
        var known = dates()
        let list = TrophyRules.all(facts(games: games, sessions: PlayJournal.shared.sessions))
        let fresh = list.filter { $0.isUnlocked && known[$0.id] == nil }
        guard first || !fresh.isEmpty else { return [] }
        for trophy in fresh { known[trophy.id] = Date().timeIntervalSince1970 }
        UserDefaults.standard.set(known, forKey: SettingsKey.trophyDates)
        return first ? [] : fresh
    }
}

// MARK: - While a game runs

/// Runs with every game (GameScreen): counts play time for the Ruby core, whose player never did (every other engine
/// counts its own), and shows the break reminder and the daily goal over the game.
@MainActor
final class SessionCare {
    static let shared = SessionCare()
    private var timer: Timer?
    private var gameID: UUID?
    private weak var store: LibraryStore?
    private var countsTime = false
    private var mark: Date?
    private var lastBreak = Date()
    private var goalShown = false
    /// Today's play time when this game began, and the time played on screen since.
    private var todayBefore: Double = 0
    private var active: Double = 0
    private var activeMark: Date?
    private var observers: [NSObjectProtocol] = []

    func begin(_ game: Game, store: LibraryStore, countsTime: Bool) {
        end()
        gameID = game.id
        self.store = store
        self.countsTime = countsTime
        mark = Date()
        lastBreak = Date()
        let goal = PlaySummary.goalSeconds
        todayBefore = PlayJournal.shared.secondsToday()
        active = 0
        activeMark = Date()
        goalShown = goal <= 0 || todayBefore >= goal
        if countsTime { store.mutate(game.id) { $0.playCount += 1; $0.lastPlayed = Date() } }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.count()
                    self?.mark = nil
                    self?.activeMark = nil
                }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.gameID != nil, self.mark == nil else { return }
                    self.mark = Date()
                    self.activeMark = Date()
                    // Time away is a break.
                    self.lastBreak = Date()
                }
            },
        ]
    }

    func end() {
        guard gameID != nil else { return }
        count()
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        gameID = nil
        mark = nil
        activeMark = nil
    }

    private func count() {
        guard countsTime, let gameID, let start = mark else { return }
        mark = Date()
        let seconds = Date().timeIntervalSince(start)
        guard seconds >= 1 else { return }
        store?.mutate(gameID) { $0.playSeconds += seconds; $0.lastPlayed = Date() }
    }

    private func tick() {
        count()
        guard mark != nil else { return }
        let minutes = UserDefaults.standard.integer(forKey: SettingsKey.breakReminderMinutes)
        if minutes > 0, Date().timeIntervalSince(lastBreak) >= Double(minutes) * 60 {
            lastBreak = Date()
            NexBanner.show("You've played for \(minutes) minutes. Time for a short break?", symbol: "cup.and.saucer.fill", seconds: 6)
        }
        if let since = activeMark {
            active += Date().timeIntervalSince(since)
            activeMark = Date()
        }
        if !goalShown, todayBefore + active >= PlaySummary.goalSeconds {
            goalShown = true
            NexBanner.show("Daily goal reached", symbol: "checkmark.seal.fill")
        }
    }
}

// MARK: - Banner

/// A short note at the top of whatever is on screen, games of every engine included. Never takes touches.
@MainActor
enum NexBanner {
    private static var current: UIView?
    /// Kept while its view is on screen.
    private static var host: UIViewController?

    static func show(_ text: String, symbol: String, seconds: Double = 3) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.filter({ !$0.isHidden && $0.alpha > 0.01 }).max(by: { $0.windowLevel < $1.windowLevel }) else { return }
        current?.removeFromSuperview()
        let controller = UIHostingController(rootView: NexBannerLabel(text: text, symbol: symbol))
        guard let view = controller.view else { return }
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        let limit = min(window.bounds.width - 32, 460)
        let size = controller.sizeThatFits(in: CGSize(width: limit, height: 200))
        let width = min(size.width, limit)
        view.frame = CGRect(x: (window.bounds.width - width) / 2, y: window.safeAreaInsets.top + 10, width: width, height: size.height)
        view.alpha = 0
        view.transform = CGAffineTransform(translationX: 0, y: -16)
        window.addSubview(view)
        current = view
        host = controller
        UIAccessibility.post(notification: .announcement, argument: text)
        UIView.animate(withDuration: 0.3) {
            view.alpha = 1
            view.transform = .identity
        }
        UIView.animate(withDuration: 0.35, delay: seconds, options: [], animations: { view.alpha = 0 }, completion: { _ in
            view.removeFromSuperview()
            if current === view {
                current = nil
                host = nil
            }
        })
    }
}

private struct NexBannerLabel: View {
    let text: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(NexColor.dark(.accentSoft))
            Text(text)
                .font(NexType.label)
                .foregroundStyle(NexColor.dark(.text))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(NexColor.dark(.surfaceRaised), in: Capsule())
        .overlay(Capsule().strokeBorder(NexColor.dark(.stroke), lineWidth: 1))
    }
}
