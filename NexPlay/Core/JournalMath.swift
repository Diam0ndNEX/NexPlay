import Foundation

// 11.0.0: the play journal's data and arithmetic. Foundation only, so tools/tests/logic checks it on Linux.

/// One stretch of play. Written by `PlayJournal` whenever a game's play time grows.
struct PlaySession: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var gameID: UUID
    var name: String
    /// GameEngine raw value.
    var engine: String
    var start: Date
    var seconds: Double

    var end: Date { start.addingTimeInterval(seconds) }
}

/// One day of a week or month chart.
struct PlayDay: Identifiable, Hashable {
    let date: Date
    let seconds: Double
    var id: Date { date }
}

/// Play time of one game within a range.
struct PlayShare: Identifiable, Hashable {
    let id: UUID
    let name: String
    let seconds: Double
    let sessions: Int
}

enum PlayRange: String, CaseIterable, Identifiable {
    case week, month, year, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        case .all: return "All"
        }
    }

    /// The first moment of the range (nil = everything): the last 7, 30 or 365 days, today included.
    func start(now: Date, calendar: Calendar) -> Date? {
        let days: Int
        switch self {
        case .week: days = 6
        case .month: days = 29
        case .year: days = 364
        case .all: return nil
        }
        return calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now))
    }
}

enum JournalMath {
    /// Pieces of the same game this close together are one session (leaving the app for a moment).
    static let joinGap: Double = 300

    /// Joins neighbouring pieces of the same game. Input in any order, result oldest first.
    static func joined(_ pieces: [PlaySession]) -> [PlaySession] {
        var result: [PlaySession] = []
        for piece in pieces.sorted(by: { $0.start < $1.start }) {
            guard piece.seconds > 0, piece.seconds.isFinite else { continue }
            if var last = result.last, last.gameID == piece.gameID,
               piece.start.timeIntervalSince(last.end) <= joinGap {
                // Only the time played counts, not the gap.
                last.seconds += piece.seconds
                last.name = piece.name
                result[result.count - 1] = last
            } else {
                result.append(piece)
            }
        }
        return result
    }

    /// Seconds per calendar day (keyed by the day's start). A session over midnight is split.
    static func perDay(_ sessions: [PlaySession], calendar: Calendar) -> [Date: Double] {
        var days: [Date: Double] = [:]
        for session in sessions where session.seconds > 0 && session.seconds.isFinite {
            var from = session.start
            let end = session.end
            var guardCount = 0
            while from < end, guardCount < 400 {
                guardCount += 1
                let day = calendar.startOfDay(for: from)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > from else { break }
                let until = min(next, end)
                days[day, default: 0] += until.timeIntervalSince(from)
                from = until
            }
        }
        return days
    }

    /// The last `count` days, oldest first, today last. Days without play are 0.
    static func lastDays(_ count: Int, perDay: [Date: Double], now: Date, calendar: Calendar) -> [PlayDay] {
        let today = calendar.startOfDay(for: now)
        return (0..<max(0, count)).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return PlayDay(date: calendar.startOfDay(for: day), seconds: perDay[calendar.startOfDay(for: day)] ?? 0)
        }
    }

    /// Days in a row with at least a minute of play. Today counts when played; an unplayed today doesn't break it yet.
    static func streak(perDay: [Date: Double], now: Date, calendar: Calendar) -> (current: Int, best: Int) {
        let played = Set(perDay.filter { $0.value >= 60 }.keys)
        guard !played.isEmpty else { return (0, 0) }
        var best = 0
        for day in played {
            guard let before = calendar.date(byAdding: .day, value: -1, to: day), !played.contains(before) else { continue }
            best = max(best, run(from: day, step: 1, in: played, calendar: calendar))
        }
        let today = calendar.startOfDay(for: now)
        var from = today
        if !played.contains(today) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return (0, best) }
            from = yesterday
        }
        return (played.contains(from) ? run(from: from, step: -1, in: played, calendar: calendar) : 0, best)
    }

    private static func run(from day: Date, step: Int, in days: Set<Date>, calendar: Calendar) -> Int {
        var count = 0
        var current = day
        while days.contains(current) {
            count += 1
            guard let next = calendar.date(byAdding: .day, value: step, to: current) else { break }
            current = next
        }
        return count
    }

    /// 0 (none) to 4 (three hours or more), for the activity calendar.
    static func heat(_ seconds: Double) -> Int {
        if seconds < 60 { return 0 }
        if seconds < 1800 { return 1 }
        if seconds < 3600 { return 2 }
        if seconds < 10800 { return 3 }
        return 4
    }

    /// Whole weeks for the activity calendar, oldest first; each week starts on the calendar's first weekday.
    /// Days after today are nil.
    static func heatWeeks(_ weeks: Int, perDay: [Date: Double], now: Date, calendar: Calendar) -> [[PlayDay?]] {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        guard let thisWeek = calendar.date(byAdding: .day, value: -offset, to: today) else { return [] }
        return (0..<max(0, weeks)).reversed().map { back in
            (0..<7).map { index in
                guard let day = calendar.date(byAdding: .day, value: -back * 7 + index, to: thisWeek), day <= today else { return nil }
                return PlayDay(date: day, seconds: perDay[calendar.startOfDay(for: day)] ?? 0)
            }
        }
    }

    /// Sessions that reach into the range.
    static func within(_ sessions: [PlaySession], range: PlayRange, now: Date, calendar: Calendar) -> [PlaySession] {
        guard let start = range.start(now: now, calendar: calendar) else { return sessions }
        return sessions.filter { $0.end > start }
    }

    /// Play time per game, most played first.
    static func shares(_ sessions: [PlaySession]) -> [PlayShare] {
        var seconds: [UUID: Double] = [:]
        var counts: [UUID: Int] = [:]
        var names: [UUID: String] = [:]
        for session in sessions {
            seconds[session.gameID, default: 0] += session.seconds
            counts[session.gameID, default: 0] += 1
            names[session.gameID] = session.name
        }
        return seconds.map { PlayShare(id: $0.key, name: names[$0.key] ?? "", seconds: $0.value, sessions: counts[$0.key] ?? 0) }
            .sorted { $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds }
    }

    /// Seconds per hour of the day (24 values): when the player usually plays.
    static func perHour(_ sessions: [PlaySession], calendar: Calendar) -> [Double] {
        var hours = [Double](repeating: 0, count: 24)
        for session in sessions where session.seconds > 0 && session.seconds.isFinite {
            var from = session.start
            let end = session.end
            var guardCount = 0
            while from < end, guardCount < 2000 {
                guardCount += 1
                let hour = calendar.component(.hour, from: from)
                let past = Double(calendar.component(.minute, from: from) * 60 + calendar.component(.second, from: from))
                let until = min(from.addingTimeInterval(max(1, 3600 - past)), end)
                hours[min(max(hour, 0), 23)] += until.timeIntervalSince(from)
                from = until
            }
        }
        return hours
    }
}
