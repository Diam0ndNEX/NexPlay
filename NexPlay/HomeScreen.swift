import SwiftUI

// 11.0.0: Home, led by the games' own art. A paged hero (what to continue, what is being played, favourites), the week
// at a glance, and shelves the player can reorder and switch off. LibraryView owns navigation and actions; Home only
// shows a `HomeModel` it is given.

extension SettingsKey {
    /// Order and visibility of Home's shelves: HomeSection raw values, a leading "-" = hidden.
    static let homeSections = "homeSections"
    static let homeKeys: [String] = [homeSections]
}

enum HomeSection: String, CaseIterable, Identifiable {
    case week, recent, playing, favorites, collections, added, forgotten, unplayed, setup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: return "This Week"
        case .recent: return "Recently Played"
        case .playing: return "Now Playing"
        case .favorites: return "Favorites"
        case .collections: return "Collections"
        case .added: return "Recently Added"
        case .forgotten: return "Pick It Up Again"
        case .unplayed: return "Never Started"
        case .setup: return "Needs Setup"
        }
    }

    var detail: String {
        switch self {
        case .week: return "Play time per day, streak and daily goal"
        case .recent: return "The last games you opened"
        case .playing: return "Games whose status is Playing"
        case .favorites: return "Games with a heart"
        case .collections: return "Your collections as tiles"
        case .added: return "The newest imports"
        case .forgotten: return "Played for a while, untouched for a month"
        case .unplayed: return "Imported and never opened"
        case .setup: return "Games that need a runtime or JIT first"
        }
    }

    var symbol: String {
        switch self {
        case .week: return "chart.bar.fill"
        case .recent: return "clock.fill"
        case .playing: return "play.circle.fill"
        case .favorites: return "heart.fill"
        case .collections: return "folder.fill"
        case .added: return "sparkles"
        case .forgotten: return "arrow.uturn.backward.circle.fill"
        case .unplayed: return "shippingbox.fill"
        case .setup: return "exclamationmark.triangle.fill"
        }
    }

    struct Choice: Identifiable, Equatable {
        let section: HomeSection
        var shown: Bool
        var id: String { section.rawValue }
    }

    /// The saved order; sections added in later versions go to the end.
    static func choices(_ raw: String) -> [Choice] {
        var list: [Choice] = []
        for part in raw.split(separator: ",") {
            let hidden = part.hasPrefix("-")
            let name = String(hidden ? part.dropFirst() : part)
            guard let section = HomeSection(rawValue: name), !list.contains(where: { $0.section == section }) else { continue }
            list.append(Choice(section: section, shown: !hidden))
        }
        for section in allCases where !list.contains(where: { $0.section == section }) {
            list.append(Choice(section: section, shown: true))
        }
        return list
    }

    static func encode(_ choices: [Choice]) -> String {
        choices.map { ($0.shown ? "" : "-") + $0.section.rawValue }.joined(separator: ",")
    }
}

/// What Home shows, worked out once per redraw.
struct HomeModel {
    struct Shelf: Identifiable {
        let section: HomeSection
        let games: [Game]
        var id: String { section.rawValue }
    }

    let hero: [Game]
    let shelves: [Shelf]
    let setupReasons: [UUID: String]
    let count: Int

    /// `games` = what may be shown (hidden ones already left out).
    @MainActor
    init(games: [Game], sections: String, showHero: Bool, now: Date = Date()) {
        let played = games.filter { $0.lastPlayed != nil }.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        var reasons: [UUID: String] = [:]
        for game in games {
            if let reason = GameReadiness.setupReason(for: game) { reasons[game.id] = reason }
        }
        var picks: [Game] = []
        func pick(_ list: [Game], _ limit: Int) {
            for game in list where picks.count < limit && !picks.contains(where: { $0.id == game.id }) { picks.append(game) }
        }
        if showHero {
            pick(Array(played.filter { $0.playStatus != .dropped && $0.playStatus != .completed }.prefix(3)), 3)
            pick(played.filter { $0.playStatus == .playing }, 4)
            pick(played.filter(\.isFavorite), 5)
            // A new library: the newest games lead.
            if picks.isEmpty { pick(games.sorted { $0.addedAt > $1.addedAt }, 3) }
        }
        let lead = picks.first?.id
        let month: Double = 30 * 86_400
        var result: [Shelf] = []
        for choice in HomeSection.choices(sections) where choice.shown {
            let list: [Game]
            switch choice.section {
            case .week, .collections:
                list = []
            case .recent:
                list = Array(played.filter { $0.id != lead }.prefix(12))
            case .playing:
                list = games.filter { $0.playStatus == .playing }.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
            case .favorites:
                list = games.filter(\.isFavorite).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            case .added:
                list = Array(games.sorted { $0.addedAt > $1.addedAt }.prefix(12))
            case .forgotten:
                list = Array(played.filter { game in
                    game.playSeconds >= 1800 && game.playStatus != .completed && game.playStatus != .dropped
                        && now.timeIntervalSince(game.lastPlayed ?? now) > month
                }.sorted { $0.playSeconds > $1.playSeconds }.prefix(12))
            case .unplayed:
                // A library that was only just filled doesn't need the same games twice.
                let never = games.filter { $0.playCount == 0 && $0.lastPlayed == nil }
                list = never.count == games.count ? [] : Array(never.sorted { $0.addedAt < $1.addedAt }.prefix(12))
            case .setup:
                list = games.filter { reasons[$0.id] != nil }
            }
            if !list.isEmpty || choice.section == .week || choice.section == .collections {
                result.append(Shelf(section: choice.section, games: list))
            }
        }
        hero = picks
        shelves = result
        setupReasons = reasons
        count = games.count
    }

    /// Every game on screen once, in order (controller navigation).
    var order: [Game] {
        var seen = Set<UUID>()
        return (hero + shelves.flatMap(\.games)).filter { seen.insert($0.id).inserted }
    }
}

/// A collection as Home shows it.
struct HomeCollection: Identifiable {
    let collection: GameCollection
    let games: [Game]
    var id: UUID { collection.id }
}

struct HomeActions {
    var play: (Game) -> Void
    var open: (Game) -> Void
    var search: () -> Void
    var library: () -> Void
    var activity: () -> Void
    var setup: () -> Void
    var surprise: () -> Void
    var edit: () -> Void
    /// Shows or hides the games behind the privacy lock.
    var lock: () -> Void
    var collection: (UUID) -> Void
}

struct NexHomeView<Menu: View>: View {
    let model: HomeModel
    let summary: PlaySummary
    let collections: [HomeCollection]
    let regular: Bool
    let focusID: UUID?
    /// nil = nothing is hidden, so there is no lock button.
    let unlocked: Bool?
    let actions: HomeActions
    @ViewBuilder let menu: (Game) -> Menu

    @State private var heroID: UUID?
    @State private var tint: Color?
    @State private var scrolled = false
    /// In light mode iOS draws a dark clock, which the picture would swallow.
    @Environment(\.colorScheme) private var scheme

    private var current: Game? { model.hero.first { $0.id == heroID } ?? model.hero.first }
    private var cover: CGFloat { regular ? 156 : 124 }
    private var side: CGFloat { regular ? 28 : 18 }

    var body: some View {
        GeometryReader { geometry in
            page(top: geometry.safeAreaInsets.top, width: geometry.size.width)
        }
        .modifier(ArtTintReader(game: current, tint: $tint))
    }

    private func page(top: CGFloat, width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy, and every row below has a fixed height: a lazy column of sideways lazy rows that measure
                // themselves kept laying out for ever on iPhone (11.0.0 test run, Home froze while scrolling).
                VStack(alignment: .leading, spacing: 28) {
                    if model.hero.isEmpty {
                        Color.clear.frame(height: 40)
                    } else {
                        hero(top: top, width: width)
                    }
                    quickActions
                    if !model.setupReasons.isEmpty { setupCard }
                    ForEach(model.shelves) { shelf in section(shelf) }
                    footer
                }
                .padding(.bottom, NexMetrics.tabBarClearance + 60)
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: model.hero.isEmpty ? [] : .top)
            .background(alignment: .top) { glow }
            // The status bar stays readable over what scrolls under it.
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 30 } action: { _, now in scrolled = now }
            .overlay(alignment: .top) { NexTopScrim(inset: top, below: scrolled ? 74 : 6, shown: scrolled || (scheme == .light && !model.hero.isEmpty)) }
            // Pinned above the page, not inside the hero: there the hero took the taps meant for Search and Edit
            // (11.0.0 test run), and now both stay in reach while scrolling.
            .overlay(alignment: .top) { header.padding(.top, 6) }
            .onChange(of: focusID) { _, id in
                guard let id else { return }
                if model.hero.contains(where: { $0.id == id }) { heroID = id }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// The hero's colour spills down the page.
    private var glow: some View {
        LinearGradient(colors: [(tint ?? .clear).opacity(0.34), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: 760)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    /// The header is over the page's ground, not over the hero's picture.
    private var plainHeader: Bool { model.hero.isEmpty || scrolled }

    private var header: some View {
        HStack(spacing: 10) {
            Text("NexPlay")
                .nexDisplay(28)
                .foregroundStyle(plainHeader ? NexColor.text : Color.white)
                .shadow(color: .black.opacity(plainHeader ? 0 : 0.5), radius: 6)
            Spacer()
            if let unlocked {
                Button { actions.lock() } label: { Image(systemName: unlocked ? "lock.open" : "lock") }
                    .buttonStyle(NexGlassIconButtonStyle(size: 42))
                    .accessibilityLabel(unlocked ? "Hide hidden games" : "Show hidden games")
            }
            Button { actions.search() } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(NexGlassIconButtonStyle(size: 42))
                .accessibilityLabel("Search everything")
            Button { actions.edit() } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(NexGlassIconButtonStyle(size: 42))
                .accessibilityLabel("Edit Home")
        }
        .padding(.horizontal, side)
        .padding(.bottom, 8)
        // A solid touch area, so nothing under the bar gets its taps.
        .background(Color.black.opacity(0.001))
    }

    // MARK: Hero

    private var heroHeight: CGFloat { regular ? 560 : 500 }

    private func hero(top: CGFloat, width: CGFloat) -> some View {
        ZStack(alignment: .top) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(model.hero) { game in
                        HeroCard(game: game, isFirst: game.id == model.hero.first?.id, side: side, regular: regular,
                                 setup: model.setupReasons[game.id], play: { actions.play(game) }, open: { actions.open(game) })
                            .frame(width: width, height: heroHeight)
                            .contextMenu { menu(game) }
                            .id(game.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $heroID)
            .scrollIndicators(.hidden)
            .frame(height: heroHeight)
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
                .allowsHitTesting(false)
        }
        .frame(height: heroHeight)
        .overlay(alignment: .bottom) {
            if model.hero.count > 1 {
                HStack(spacing: 6) {
                    ForEach(model.hero) { game in
                        let on = game.id == current?.id
                        Capsule()
                            .fill(on ? Color.white : Color.white.opacity(0.35))
                            .frame(width: on ? 20 : 7, height: 7)
                    }
                }
                .nexAnimation(NexMotion.snappy, value: heroID)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: Rows

    private var quickActions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                quick("All \(model.count) Games", "square.grid.2x2.fill", actions.library)
                quick("Surprise Me", "dice.fill", actions.surprise)
                quick("Activity", "chart.bar.fill", actions.activity)
            }
            .padding(.horizontal, side)
        }
        .scrollIndicators(.hidden)
    }

    private func quick(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            NexHaptics.tap()
            action()
        } label: { Label(title, systemImage: symbol) }
            .buttonStyle(NexGlassButtonStyle(fullWidth: false))
    }

    private var setupCard: some View {
        let count = model.setupReasons.count
        return Button { actions.setup() } label: {
            HStack(spacing: 14) {
                Image(systemName: "checklist")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(NexColor.warning.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(count) game\(count == 1 ? " needs" : "s need") setup").font(NexType.heading).foregroundStyle(NexColor.text)
                    Text("Open Setup Center for the pairing file, JIT and runtimes.")
                        .font(NexType.caption).foregroundStyle(NexColor.textSoft).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(NexColor.textSoft)
            }
            .nexCard(padding: 14)
        }
        .buttonStyle(PressScaleStyle())
        .padding(.horizontal, side)
    }

    @ViewBuilder private func section(_ shelf: HomeModel.Shelf) -> some View {
        switch shelf.section {
        case .week:
            VStack(alignment: .leading, spacing: 12) {
                title(.week, count: nil)
                Button { actions.activity() } label: { WeekCard(summary: summary) }
                    .buttonStyle(PressScaleStyle())
            }
            .padding(.horizontal, side)
        case .collections:
            if !collections.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    title(.collections, count: collections.count).padding(.horizontal, side)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(collections) { item in
                                Button { actions.collection(item.id) } label: { CollectionTile(item: item) }
                                    .buttonStyle(PressScaleStyle())
                            }
                        }
                        .padding(.horizontal, side)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 124)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 12) {
                title(shelf.section, count: shelf.games.count).padding(.horizontal, side)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(shelf.games) { game in
                            ShelfCard(game: game, width: cover, note: note(game, shelf.section), needsSetup: model.setupReasons[game.id] != nil)
                                .focusRing(focusID == game.id)
                                .onTapGesture { actions.open(game) }
                                .contextMenu { menu(game) }
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(.horizontal, side)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .frame(height: cover + 58)
            }
        }
    }

    private func note(_ game: Game, _ section: HomeSection) -> String {
        switch section {
        case .added: return game.addedAt.formatted(.relative(presentation: .named))
        case .setup: return model.setupReasons[game.id] ?? ""
        case .recent, .forgotten:
            return game.lastPlayed?.formatted(.relative(presentation: .named)) ?? formatDuration(game.playSeconds)
        default: return formatDuration(game.playSeconds)
        }
    }

    private func title(_ section: HomeSection, count: Int?) -> some View {
        HStack(spacing: 8) {
            Text(section.title).font(NexType.title(21)).foregroundStyle(NexColor.text)
            if let count, count > 3 {
                Text("\(count)").font(NexType.captionStrong.monospacedDigit()).foregroundStyle(NexColor.textSoft)
            }
            Spacer()
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        Button { actions.edit() } label: { Label("Edit Home", systemImage: "slider.horizontal.3") }
            .buttonStyle(NexGlassButtonStyle(fullWidth: false))
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Pieces

private struct HeroCard: View {
    let game: Game
    let isFirst: Bool
    let side: CGFloat
    let regular: Bool
    let setup: String?
    let play: () -> Void
    let open: () -> Void

    private var eyebrow: String {
        if game.lastPlayed == nil { return "New in your library" }
        if isFirst { return "Continue playing" }
        return game.isFavorite ? "A favorite" : "Also playing"
    }

    private var line: String {
        var parts = [game.engine.badge]
        if game.playSeconds >= 60 { parts.append(formatHours(game.playSeconds)) }
        if let last = game.lastPlayed { parts.append(last.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        GameArtFill(game: game, large: true)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.55), location: 0.62),
                                       .init(color: .black.opacity(0.86), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            // Fades into the page instead of ending in a hard edge.
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            // The top belongs to the pinned Search and Edit buttons: taps there went to the picture.
            .contentShape(HeroTapArea())
            .onTapGesture(perform: open)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(eyebrow).font(NexType.captionStrong).foregroundStyle(.white.opacity(0.75))
                    Text(game.name)
                        .nexDisplay(regular ? 46 : 34)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.55)
                        .shadow(color: .black.opacity(0.5), radius: 8)
                    Text(line).font(NexType.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    HStack(spacing: 12) {
                        Button {
                            NexHaptics.press()
                            if setup == nil { play() } else { open() }
                        } label: {
                            Label(setup == nil ? (game.lastPlayed == nil ? "Play" : "Resume") : "Set Up",
                                  systemImage: setup == nil ? "play.fill" : "wrench.and.screwdriver.fill")
                        }
                        .buttonStyle(NexPrimaryButtonStyle())
                        .frame(maxWidth: regular ? 240 : 210)
                        Button(action: open) { Image(systemName: "info") }
                            .buttonStyle(NexGlassIconButtonStyle(size: 50))
                            .environment(\.colorScheme, .dark)
                            .accessibilityLabel("Game page")
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, side)
                .padding(.bottom, 44)
                .frame(maxWidth: 620, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
    }
}

private struct HeroTapArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY + 130, width: rect.width, height: max(0, rect.height - 130)))
    }
}

private struct ShelfCard: View {
    let game: Game
    let width: CGFloat
    let note: String
    let needsSetup: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            CoverView(game: game, compact: true)
                .frame(width: width)
                .shadow(color: .black.opacity(0.35), radius: 8, y: 5)
                .overlay(alignment: .topTrailing) {
                    if needsSetup {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 24, height: 24)
                            .background(NexColor.dark(.warning), in: Circle())
                            .padding(6)
                    }
                }
            Text(game.name).font(NexType.captionStrong).foregroundStyle(NexColor.text).lineLimit(1)
            Text(note).font(.system(.caption2, design: .rounded)).foregroundStyle(NexColor.textSoft).lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 16, style: .continuous))
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
    }
}

private struct CollectionTile: View {
    let item: HomeCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    if index < item.games.count {
                        GameArtFill(game: item.games[index])
                    } else {
                        item.collection.color.opacity(0.22 + Double(index) * 0.08)
                    }
                }
            }
            .frame(width: 210, height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack(spacing: 6) {
                Image(systemName: item.collection.isSmart ? "wand.and.stars" : "folder.fill")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(item.collection.color)
                Text(item.collection.name).font(NexType.captionStrong).foregroundStyle(NexColor.text).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(item.games.count)").font(NexType.caption.monospacedDigit()).foregroundStyle(NexColor.textSoft)
            }
            .frame(width: 210)
        }
        .contentShape(Rectangle())
    }
}

/// Seven bars, today's time, the streak and the goal.
struct WeekCard: View {
    let summary: PlaySummary
    @AppStorage(SettingsKey.dailyGoalMinutes) private var goalMinutes = 0

    var body: some View {
        let top = max(summary.week.map(\.seconds).max() ?? 0, Double(goalMinutes) * 60, 600)
        HStack(alignment: .bottom, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(formatHours(summary.today))
                        .font(.system(size: 32, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(NexColor.text)
                    Text("played today").font(NexType.caption).foregroundStyle(NexColor.textSoft)
                }
                HStack(spacing: 5) {
                    Image(systemName: "flame.fill").foregroundStyle(summary.streak > 0 ? Color.orange : NexColor.textSoft)
                    Text(summary.streak > 0 ? "\(summary.streak) day\(summary.streak == 1 ? "" : "s") in a row" : "No streak yet")
                        .foregroundStyle(NexColor.text)
                }
                .font(NexType.captionStrong)
                if goalMinutes > 0 {
                    let share = min(1, summary.today / (Double(goalMinutes) * 60))
                    HStack(spacing: 5) {
                        Image(systemName: share >= 1 ? "checkmark.circle.fill" : "target")
                            .foregroundStyle(share >= 1 ? NexColor.success : NexColor.accentSoft)
                        Text(share >= 1 ? "Goal reached" : "\(Int(share * 100))% of \(formatHours(Double(goalMinutes) * 60))")
                            .foregroundStyle(NexColor.text)
                    }
                    .font(NexType.captionStrong)
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(summary.week) { day in
                    let today = Calendar.current.isDateInToday(day.date)
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(today ? AnyShapeStyle(NexColor.accentGradient) : AnyShapeStyle(NexColor.accent.opacity(day.seconds > 0 ? 0.45 : 0.14)))
                            .frame(width: 14, height: max(8, 84 * day.seconds / top))
                        Text(day.date.formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(today ? NexColor.text : NexColor.textSoft)
                    }
                }
            }
        }
        .nexCard(padding: 18)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week: \(formatHours(summary.weekTotal)) played, \(formatHours(summary.today)) today, streak \(summary.streak) days")
    }
}

/// Reorder and switch Home's shelves.
struct HomeEditor: View {
    @AppStorage(SettingsKey.homeSections) private var raw = ""
    @AppStorage(SettingsKey.showContinueCard) private var showHero = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NexList {
                Section {
                    Toggle(isOn: $showHero) { SettingLabel("Large Pictures at the Top", "What to continue, over the games' own art") }
                }
                Section {
                    ForEach(HomeSection.choices(raw)) { choice in
                        HStack(spacing: 14) {
                            Image(systemName: choice.section.symbol).foregroundStyle(NexColor.accentSoft).frame(width: 24)
                            SettingLabel(choice.section.title, choice.section.detail)
                            Spacer(minLength: 4)
                            Toggle("", isOn: Binding(get: { choice.shown }, set: { value in change(choice.section, value) }))
                                .labelsHidden()
                                .accessibilityLabel(choice.section.title)
                        }
                    }
                    .onMove { from, to in
                        var list = HomeSection.choices(raw)
                        list.move(fromOffsets: from, toOffset: to)
                        raw = HomeSection.encode(list)
                    }
                } header: {
                    Text("Shelves")
                } footer: {
                    Text("Drag to reorder. Empty shelves stay out of sight by themselves.")
                }
                Section { Button("Reset Home") { raw = ""; showHero = true } }
            }
            .environment(\.editMode, .constant(.active))
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Edit Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { dismiss() } } }
        }
    }

    private func change(_ section: HomeSection, _ shown: Bool) {
        var list = HomeSection.choices(raw)
        if let index = list.firstIndex(where: { $0.section == section }) { list[index].shown = shown }
        raw = HomeSection.encode(list)
    }
}
