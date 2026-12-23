import SwiftUI

// 11.0.0: library helpers: search fields, grouping, card sizes, smart collections and the tag editor.

extension SettingsKey {
    static let libraryGrouping = "libraryGrouping"    // LibraryGrouping raw value
    static let libraryCardSize = "libraryCardSize"    // LibraryCardSize raw value
    /// Not in a Reset list: an order made by hand is the player's work, like tags.
    static let libraryCustomOrder = "libraryCustomOrder"
    static let libraryViewKeys: [String] = [libraryGrouping, libraryCardSize]
}

extension SearchFields {
    init(game: Game) {
        var flags: Set<String> = []
        if game.isFavorite { flags.insert("favorite") }
        if game.isNew { flags.insert("new") }
        flags.insert(game.playCount > 0 ? "played" : "unplayed")
        self.init(title: game.name, developer: game.developer ?? "",
                  engine: [game.engine.badge, game.engine.title, game.engine.rawValue],
                  status: game.playStatus.title, tags: game.tags ?? [], notes: game.notes ?? "",
                  rating: game.rating ?? 0, flags: flags)
    }
}

// MARK: - Grouping

enum LibraryGrouping: String, CaseIterable, Identifiable {
    case none, engine, status, letter, rating, lastPlayed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "No Groups"
        case .engine: return "Engine"
        case .status: return "Status"
        case .letter: return "First Letter"
        case .rating: return "Rating"
        case .lastPlayed: return "Last Played"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "square.grid.2x2"
        case .engine: return "cpu"
        case .status: return "flag.fill"
        case .letter: return "textformat"
        case .rating: return "star.fill"
        case .lastPlayed: return "clock.fill"
        }
    }

    /// Groups in display order; the games keep their order inside each group.
    func groups(_ games: [Game], now: Date = Date()) -> [LibraryGroup] {
        var order: [String] = []
        var rank: [String: Int] = [:]
        var lists: [String: [Game]] = [:]
        for game in games {
            let (title, position) = key(game, now: now)
            if lists[title] == nil {
                order.append(title)
                rank[title] = position
            }
            lists[title, default: []].append(game)
        }
        let sorted = order.sorted {
            let a = rank[$0] ?? 0, b = rank[$1] ?? 0
            return a == b ? $0.localizedStandardCompare($1) == .orderedAscending : a < b
        }
        return sorted.map { LibraryGroup(title: $0, games: lists[$0] ?? []) }
    }

    private func key(_ game: Game, now: Date) -> (String, Int) {
        switch self {
        case .none:
            return ("", 0)
        case .engine:
            return (game.engine.title, 0)
        case .status:
            let rank: [GameStatus] = [.playing, .onHold, .backlog, .completed, .dropped]
            return (game.playStatus.title, rank.firstIndex(of: game.playStatus) ?? 9)
        case .letter:
            guard let first = SearchQuery.fold(game.name).first(where: { $0.isLetter || $0.isNumber }) else { return ("#", 1) }
            return first.isLetter ? (String(first).uppercased(), 0) : ("#", 1)
        case .rating:
            let stars = game.rating ?? 0
            return stars > 0 ? (String(repeating: "★", count: stars), 5 - stars) : ("Not Rated", 9)
        case .lastPlayed:
            guard let last = game.lastPlayed else { return ("Never Played", 9) }
            let days = now.timeIntervalSince(last) / 86_400
            if days < 1 { return ("Last 24 Hours", 0) }
            if days < 7 { return ("This Week", 1) }
            if days < 31 { return ("This Month", 2) }
            if days < 365 { return ("This Year", 3) }
            return ("Long Ago", 4)
        }
    }
}

struct LibraryGroup: Identifiable {
    let title: String
    let games: [Game]
    var id: String { title }
}

enum LibraryCardSize: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "Small Covers"
        case .medium: return "Medium Covers"
        case .large: return "Banners"
        }
    }

    var symbol: String {
        switch self {
        case .small: return "square.grid.3x3.fill"
        case .medium: return "square.grid.2x2.fill"
        case .large: return "rectangle.grid.1x2.fill"
        }
    }

    func minimum(regular: Bool) -> CGFloat {
        switch self {
        case .small: return regular ? 118 : 100
        case .medium: return regular ? 172 : 150
        case .large: return regular ? 330 : 300
        }
    }
}

// MARK: - Smart collections

/// The rule of a collection that fills itself. The text is the library's search language (Core/SearchQuery.swift).
extension GameCollection {
    var isSmart: Bool { !(rule ?? "").isEmpty }

    /// The collection's games out of `games`: its own list (in its order), or whatever matches its rule.
    func members(of games: [Game]) -> [Game] {
        if let rule, !rule.isEmpty {
            let query = SearchQuery(rule)
            guard !query.isEmpty else { return [] }
            return games.filter { query.matches(SearchFields(game: $0)) }
        }
        let byID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return gameIDs.compactMap { byID[$0] }
    }
}

// MARK: - Stars and tags

/// Five stars to tap; tapping the current rating again clears it.
struct StarRating: View {
    let rating: Int
    var size: CGFloat = 22
    var set: ((Int?) -> Void)?

    var body: some View {
        HStack(spacing: size * 0.18) {
            ForEach(1...5, id: \.self) { star in
                let filled = star <= rating
                Image(systemName: filled ? "star.fill" : "star")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(filled ? Color(red: 1, green: 0.8, blue: 0.25) : NexColor.textSoft.opacity(0.6))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard let set else { return }
                        NexHaptics.selection()
                        NexMotion.run(NexMotion.bouncy) { set(star == rating ? nil : star) }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rating")
        .accessibilityValue(rating == 0 ? "Not rated" : "\(rating) of 5 stars")
        .accessibilityAdjustableAction { direction in
            guard let set else { return }
            let next = min(5, max(0, rating + (direction == .increment ? 1 : -1)))
            set(next == 0 ? nil : next)
        }
    }
}

enum GameTags {
    /// Trimmed, without doubles, at most 12.
    static func clean(_ tags: [String]) -> [String]? {
        var seen = Set<String>()
        let list = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(SearchQuery.fold($0)).inserted }
        return list.isEmpty ? nil : Array(list.prefix(12)).map { String($0.prefix(24)) }
    }

    /// Every tag in the library, most used first.
    static func all(_ games: [Game]) -> [String] {
        var counts: [String: Int] = [:]
        for tag in games.flatMap({ $0.tags ?? [] }) { counts[tag, default: 0] += 1 }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
    }
}

/// Add and remove tags of one or more games.
struct TagEditor: View {
    let title: String
    let suggestions: [String]
    @State var tags: [String]
    let done: ([String]) -> Void
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        TextField("New tag", text: $text)
                            .font(NexType.body)
                            .submitLabel(.done)
                            .onSubmit(add)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(NexColor.surfaceRaised, in: Capsule())
                        Button("Add", action: add)
                            .buttonStyle(NexGlassButtonStyle(fullWidth: false))
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if tags.isEmpty {
                        Text("Tags group games your way: a genre, a mood, \u{201C}with friends\u{201D}. Search finds them with tag:name.")
                            .font(NexType.caption)
                            .foregroundStyle(NexColor.textSoft)
                    } else {
                        NexChipFlow(spacing: 8) {
                            ForEach(tags, id: \.self) { tag in
                                TagChip(text: tag, symbol: "xmark", filled: true) { tags.removeAll { $0 == tag } }
                                    .accessibilityHint("Removes the tag")
                            }
                        }
                    }
                    let open = suggestions.filter { !tags.contains($0) }
                    if !open.isEmpty {
                        NexMenuEyebrow(text: "In your library")
                        NexChipFlow(spacing: 8) {
                            ForEach(open.prefix(30), id: \.self) { tag in
                                TagChip(text: tag, symbol: "plus", filled: false) { tags.append(tag) }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(NexColor.ground.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        add()
                        done(tags)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func add() {
        guard let cleaned = GameTags.clean(tags + [text]) else { return }
        tags = cleaned
        text = ""
    }
}

struct TagChip: View {
    let text: String
    var symbol: String?
    var filled = false
    var action: (() -> Void)?

    var body: some View {
        Button {
            NexHaptics.selection()
            NexMotion.run(NexMotion.snappy) { action?() }
        } label: {
            HStack(spacing: 6) {
                Text(text).font(NexType.captionStrong).lineLimit(1)
                if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).opacity(0.7) }
            }
            .foregroundStyle(filled ? NexColor.onAccent : NexColor.text)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(filled ? NexColor.accent : NexColor.surfaceRaised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(action == nil)
    }
}

// MARK: - Arrange by Hand (11.1.0)

/// Every game in a list to drag into an order of one's own; Library › Sort › My Order shows it.
struct ArrangeGamesView: View {
    @State private var games: [Game]
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(games: [Game], saved: @escaping () -> Void) {
        _games = State(initialValue: games)
        self.saved = saved
    }

    var body: some View {
        NavigationStack {
            NexList {
                Section {
                    ForEach(games) { game in
                        HStack(spacing: 12) {
                            CoverView(game: game, compact: true).frame(width: 42, height: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(game.name).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                                Text(game.engine.badge).font(NexType.caption).foregroundStyle(NexColor.textSoft)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .contextMenu {
                            Button { move(game, toTop: true) } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                            Button { move(game, toTop: false) } label: { Label("Move to Bottom", systemImage: "arrow.down.to.line") }
                        }
                    }
                    .onMove { from, to in games.move(fromOffsets: from, toOffset: to) }
                } footer: {
                    Text("Drag the handles. Games you add later appear at the top.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .background(NexColor.ground.ignoresSafeArea())
            .navigationTitle("My Order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        GameOrder.save(games.map(\.id))
                        saved()
                        NexHaptics.success()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func move(_ game: Game, toTop: Bool) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        withAnimation {
            let item = games.remove(at: index)
            games.insert(item, at: toTop ? 0 : games.count)
        }
    }
}
