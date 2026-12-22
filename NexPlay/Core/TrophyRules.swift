import Foundation

// 11.0.0: trophies for playing (Activity). The rules are plain numbers over the library and the journal; Foundation
// only (tools/tests/logic).

struct TrophyFacts: Equatable {
    var games = 0
    var engines = 0
    var hours: Double = 0
    var sessions = 0
    var bestStreak = 0
    var completed = 0
    var favorites = 0
    var rated = 0
    /// Hours in the most played game.
    var topGameHours: Double = 0
    var longestSessionHours: Double = 0
    /// Different games started at least once.
    var started = 0
    /// Sessions that began between midnight and 4:00.
    var nightSessions = 0
    /// Most different games played on one day.
    var gamesInOneDay = 0
}

struct Trophy: Identifiable, Hashable {
    enum Tier: Int, Comparable {
        case bronze, silver, gold
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }

        var title: String {
            switch self {
            case .bronze: return "Bronze"
            case .silver: return "Silver"
            case .gold: return "Gold"
            }
        }
    }

    let id: String
    let title: String
    let detail: String
    let symbol: String
    let tier: Tier
    let have: Double
    let need: Double

    var isUnlocked: Bool { have >= need }
    var fraction: Double { need > 0 ? min(1, max(0, have / need)) : 1 }
    var progressText: String {
        let shown = min(have, need)
        let number: (Double) -> String = { $0 == $0.rounded(.down) ? String(Int($0)) : String(format: "%.1f", $0) }
        return "\(number((shown * 10).rounded(.down) / 10)) / \(number(need))"
    }
}

enum TrophyRules {
    static func all(_ f: TrophyFacts) -> [Trophy] {
        func t(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ tier: Trophy.Tier, _ have: Double, _ need: Double) -> Trophy {
            Trophy(id: id, title: title, detail: detail, symbol: symbol, tier: tier, have: have, need: need)
        }
        return [
            t("first", "Press Start", "Start your first game", "play.fill", .bronze, Double(f.started), 1),
            t("games10", "Collector", "10 games in the library", "square.stack.fill", .bronze, Double(f.games), 10),
            t("games50", "Curator", "50 games in the library", "books.vertical.fill", .silver, Double(f.games), 50),
            t("games150", "Archivist", "150 games in the library", "building.columns.fill", .gold, Double(f.games), 150),
            t("engines4", "Polyglot", "Games of 4 different engines", "cpu", .bronze, Double(f.engines), 4),
            t("engines8", "Engine Room", "Games of 8 different engines", "gearshape.2.fill", .gold, Double(f.engines), 8),
            t("hours10", "Warmed Up", "10 hours played", "clock.fill", .bronze, f.hours, 10),
            t("hours50", "Regular", "50 hours played", "clock.badge.checkmark.fill", .silver, f.hours, 50),
            t("hours250", "Dedicated", "250 hours played", "hourglass", .gold, f.hours, 250),
            t("streak3", "Three in a Row", "Play 3 days in a row", "flame.fill", .bronze, Double(f.bestStreak), 3),
            t("streak7", "Full Week", "Play 7 days in a row", "flame.circle.fill", .silver, Double(f.bestStreak), 7),
            t("streak30", "Unbroken", "Play 30 days in a row", "calendar", .gold, Double(f.bestStreak), 30),
            t("done1", "The End", "Mark a game as completed", "flag.checkered", .bronze, Double(f.completed), 1),
            t("done10", "Finisher", "10 games completed", "checkmark.seal.fill", .silver, Double(f.completed), 10),
            t("done25", "Completionist", "25 games completed", "crown.fill", .gold, Double(f.completed), 25),
            t("started10", "Sampler", "Start 10 different games", "dice.fill", .bronze, Double(f.started), 10),
            t("started40", "Explorer", "Start 40 different games", "map.fill", .silver, Double(f.started), 40),
            t("top20", "Devoted", "20 hours in one game", "heart.circle.fill", .silver, f.topGameHours, 20),
            t("top100", "One True Game", "100 hours in one game", "star.circle.fill", .gold, f.topGameHours, 100),
            t("long2", "Just One More Turn", "A 2-hour session", "sofa.fill", .bronze, f.longestSessionHours, 2),
            t("long5", "Marathon", "A 5-hour session", "figure.run", .silver, f.longestSessionHours, 5),
            t("night", "Night Owl", "Start 5 sessions after midnight", "moon.stars.fill", .bronze, Double(f.nightSessions), 5),
            t("day4", "Variety Show", "Play 4 different games in one day", "theatermasks.fill", .silver, Double(f.gamesInOneDay), 4),
            t("rated10", "Critic", "Rate 10 games", "star.leadinghalf.filled", .bronze, Double(f.rated), 10),
        ]
    }
}
