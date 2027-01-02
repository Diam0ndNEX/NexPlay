import SwiftUI
import UniformTypeIdentifiers

enum CoverCache {
    private static let cache = NSCache<NSString, UIImage>()
    /// Games known to have no picture this run.
    @MainActor private static var artless: Set<UUID> = []

    static func cached(for game: Game) -> UIImage? {
        cache.object(forKey: game.id.uuidString as NSString)
    }

    /// Decodes the cover off the main thread and keeps it in memory.
    @MainActor static func load(for game: Game) async -> UIImage? {
        if let image = cached(for: game) { return image }
        let target = game
        // 11.0.0: a game without art was searched through again for every card that appeared.
        if artless.contains(game.id) { return nil }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            if let stored = CoverDisk.read(target.id) { return stored }
            guard let image = GameArt.hero(for: target) else { return nil }
            let side = max(image.size.width, image.size.height)
            var small = image
            if side > CoverDisk.side {
                let factor = CoverDisk.side / side
                small = image.preparingThumbnail(of: CGSize(width: image.size.width * factor, height: image.size.height * factor)) ?? image
            }
            CoverDisk.write(small, for: target.id)
            return small.preparingForDisplay() ?? small
        }.value
        if let image {
            cache.setObject(image, forKey: game.id.uuidString as NSString)
        } else {
            artless.insert(game.id)
        }
        return image
    }

    /// Posted with the game's id when its cover changed, so cards on screen load it again.
    static let changed = Notification.Name("NexPlay.coverChanged")

    /// 11.1.0: while a game runs its memory matters more: the pictures come back from the disk cache afterwards.
    static func letGo() {
        cache.removeAllObjects()
        HeroCache.letGo()
    }

    static func forget(_ game: Game) {
        cache.removeObject(forKey: game.id.uuidString as NSString)
        CoverDisk.forget(game.id)
        HeroCache.forget(game.id)
        ArtColor.forget(game.id)
        let id = game.id
        Task { @MainActor in
            artless.remove(id)
            // 8.19.0: a new cover (Files, Photos, Media's Set Cover) showed on the cards only after a restart.
            NotificationCenter.default.post(name: changed, object: id)
        }
    }
}

struct CoverView: View {
    let game: Game
    @State private var image: UIImage?
    /// 8.1.1: small covers (shelf thumbnails, list rows) leave the title out of the placeholder.
    var compact = false
    /// 11.0.0: the engine badge is drawn on top by the card.
    var badged = false

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = image ?? CoverCache.cached(for: game) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFill()
                } else {
                    // 8.1.1: engine-tinted placeholder (gradient, glyph, title) instead of a single letter.
                    NexPlaceholderCover(title: game.name, engine: game.engine, compact: compact, badged: badged)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .task(id: game.id) { image = await CoverCache.load(for: game) }
            .onReceive(NotificationCenter.default.publisher(for: CoverCache.changed)) { note in
                guard (note.object as? UUID) == game.id else { return }
                let target = game
                Task { @MainActor in image = await CoverCache.load(for: target) }
            }
            .accessibilityHidden(true)
    }
}

func formatDuration(_ seconds: Double) -> String {
    let total = Int(seconds)
    if total < 60 { return total == 0 ? "Not played yet" : "Under a minute" }
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
}

struct EngineBadge: View {
    let engine: GameEngine
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: engine.symbol).font(.system(size: 8, weight: .bold))
            Text(engine.badge)
        }
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

struct GameCard: View {
    let game: Game
    var titleUnder = true
    /// 11.0.0: small covers show only the picture and the name.
    var small = false
    var selected: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: small ? 5 : 8) {
            CoverView(game: game, compact: !titleUnder, badged: !small)
                .overlay(alignment: .top) {
                    HStack {
                        if !small { EngineBadge(engine: game.engine) }
                        if !small && game.status != nil && game.playStatus != .backlog {
                            Image(systemName: game.playStatus.symbol)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(game.playStatus.color)
                                .padding(4)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        Spacer()
                        if game.isNew {
                            Text("NEW")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(NexColor.accent, in: Capsule())
                        }
                        if game.isFavorite {
                            Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption)
                        }
                    }
                    .padding(8)
                }
                .overlay(alignment: .bottomLeading) {
                    // 7.5.0: compatibility dot and a PC chip when the game runs through Windows.
                    HStack(spacing: 4) {
                        if let compat = game.compatibility, compat != .untested {
                            Circle().fill(compat.color).frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Color.black.opacity(0.4)))
                        }
                        if game.runtime == .windows && game.engine != .windows {
                            Text("PC").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.blue.opacity(0.8), in: Capsule())
                        }
                    }
                    .padding(8)
                    .opacity(titleUnder ? 1 : 0)
                }
                .overlay(alignment: .bottomLeading) {
                    if !titleUnder && !small {
                        Text(game.name)
                            .font(NexType.label)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .overlay {
                    if let tint = game.tagColor {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(tint, lineWidth: 3)
                            .shadow(color: tint.opacity(0.6), radius: 6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(selected ? NexColor.accentSoft : .white)
                            .padding(8)
                    }
                }
            if small {
                Text(game.name).font(NexType.captionStrong).foregroundStyle(NexColor.text).lineLimit(1)
            } else if titleUnder {
                Text(game.name)
                    .font(NexType.label)
                    .foregroundStyle(NexColor.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(formatDuration(game.playSeconds))
                    if let stars = game.rating {
                        Label("\(stars)", systemImage: "star.fill").labelStyle(RatingLabelStyle())
                    }
                }
                .font(NexType.caption)
                .foregroundStyle(NexColor.textSoft)
            }
        }
        // 9.0.0: iPad pointer (trackpad, mouse): the card lifts under the pointer.
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 16, style: .continuous))
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
    }
}

/// "★ 4" beside the play time.
struct RatingLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.foregroundStyle(Color(red: 1, green: 0.8, blue: 0.25)).imageScale(.small)
            configuration.title.monospacedDigit()
        }
    }
}

/// 11.0.0: a wide card over the game's art (Card Size › Banners).
struct GameBanner: View {
    let game: Game
    var selected: Bool?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        GameArtFill(game: game, large: true)
            .frame(height: 168)
            .overlay {
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(game.name).font(NexType.title(20)).foregroundStyle(.white).lineLimit(1)
                    HStack(spacing: 8) {
                        Text(game.engine.badge)
                        Text(formatDuration(game.playSeconds))
                        if let stars = game.rating { Label("\(stars)", systemImage: "star.fill").labelStyle(RatingLabelStyle()) }
                    }
                    .font(NexType.caption)
                    .foregroundStyle(.white.opacity(0.8))
                }
                .padding(16)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if game.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(selected ? NexColor.accentSoft : .white)
                    }
                }
                .padding(14)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(game.tagColor ?? Color.white.opacity(0.1), lineWidth: game.tagColor == nil ? 1 : 3))
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.lift)
            .accessibilityElement(children: .combine)
    }
}

/// The import card with its own view of the progress, so the library behind it stays still.
struct ImportCardHost: View {
    @ObservedObject var meter: ImportMeter
    let cancel: () -> Void

    var body: some View {
        ImportProgressCard(progress: meter.progress, onCancel: cancel)
    }
}

/// Games whose tags are being edited.
struct TagRequest: Identifiable {
    let id = UUID()
    let ids: [UUID]
    let tags: [String]
}

struct GameRow: View {
    let game: Game
    var selected: Bool?

    var body: some View {
        HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? NexColor.accent : NexColor.textSoft)
            }
            CoverView(game: game, compact: true).frame(width: 52)
                .overlay {
                    if let tint = game.tagColor {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint, lineWidth: 2)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(game.name).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                Text("\(game.engine.title) · \(formatDuration(game.playSeconds))")
                    .font(NexType.caption).foregroundStyle(NexColor.textSoft)
            }
            Spacer()
            if game.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption) }
        }
        // 8.1.1: an opaque reading card per row.
        .padding(10)
        .background(NexColor.surface, in: RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous).strokeBorder(NexColor.stroke, lineWidth: 1))
        .contentShape(Rectangle())
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous))
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
    }
}

/// A filter chip at the top of the library: everything, an engine, favorites, or a collection.
/// 7.4.0: `ready` hides games that need setup first.
enum LibraryFilter: Hashable {
    case all, favorites, ready, engine(GameEngine), collection(UUID)
}

/// 7.4.0: the app's tabs (a floating glass bar at the bottom).
enum RootTab: String, CaseIterable, Identifiable {
    case home, library, activity, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .library: return "Library"
        case .activity: return "Activity"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .library: return "square.grid.2x2.fill"
        case .activity: return "chart.bar.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// 7.4.0: why a game can't start right now, or nil when it is ready to play.
enum GameReadiness {
    @MainActor
    static func setupReason(for game: Game) -> String? {
        let runtime = GameRuntimes.runtime(for: game)
        if !runtime.isAvailable { return "\(runtime.kind.title) runtime missing" }
        if runtime.capabilities(for: game).needsJIT && !JITManager.shared.pairingPresent {
            return "Needs JIT: import a pairing file"
        }
        return nil
    }
}

/// The floating tab bar.
struct NexTabBar: View {
    @Binding var tab: RootTab
    var badge: Int = 0
    @Namespace private var tabNamespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(RootTab.allCases) { item in
                Button {
                    if tab != item {
                        NexHaptics.selection()
                        tab = item
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .overlay(alignment: .topTrailing) {
                                if item == .settings && badge > 0 {
                                    Circle().fill(NexColor.warning).frame(width: 8, height: 8).offset(x: 6, y: -3)
                                }
                            }
                        Text(item.title).font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(tab == item ? NexColor.onAccent : NexColor.textSoft)
                    .frame(width: 78, height: 50)
                    .background {
                        if tab == item {
                            Capsule().fill(NexColor.accentGradient)
                                .matchedGeometryEffect(id: "selectedTab", in: tabNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(5)
        // 8.1.1: Liquid Glass (material below iOS 26, opaque with Reduce Transparency).
        .nexGlassCapsule()
        // 12.6.0: a solid layer behind the glass: rows and titles scrolling underneath showed through the labels.
        .background(Capsule().fill(NexColor.ground.opacity(0.82)))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        .nexAnimation(NexMotion.snappy, value: tab)
    }
}

/// 8.1.1: fades scrolling content out behind the floating tab bar.
struct NexTabBarEdgeFade: View {
    var body: some View {
        LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.3), Color.black.opacity(0.5)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 110)
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor
struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var collections: CollectionStore
    @EnvironmentObject private var privacy: PrivacyLock
    @EnvironmentObject private var appState: AppState
    @AppStorage(SettingsKey.librarySortOrder) private var sortRaw = LibrarySortOrder.playedRecent.rawValue
    @AppStorage(SettingsKey.libraryLayout) private var layout = "grid"
    @AppStorage(SettingsKey.titleUnderCard) private var titleUnder = true
    @AppStorage(SettingsKey.showContinueCard) private var showContinue = true
    // 11.0.0
    @AppStorage(SettingsKey.libraryGrouping) private var groupingRaw = LibraryGrouping.none.rawValue
    @AppStorage(SettingsKey.libraryCardSize) private var cardSizeRaw = LibraryCardSize.medium.rawValue
    @AppStorage(SettingsKey.homeSections) private var homeSections = ""
    @ObservedObject private var journal = PlayJournal.shared
    @State private var showHomeEditor = false
    @State private var showPalette = false
    /// 11.1.0: the page to put the games in an order of one's own.
    @State private var arranging = false
    @AppStorage(SettingsKey.libraryCustomOrder) private var customOrder = ""
    /// What the command palette chose, run once it has closed.
    @State private var paletteChoice: PaletteChoice?
    @State private var tagging: TagRequest?
    @State private var savingSearch = false
    @State private var smartName = ""

    @State private var search = ""
    @State private var filter: LibraryFilter = .all
    @State private var playing: Game?
    @State private var detail: Game?
    /// 8.10.4: the game to start once the game page has finished closing (see the detail cover's onDismiss).
    @State private var pendingPlay: Game?
    @State private var showCollections = false
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var pendingDelete: [Game] = []
    @State private var sizes: [UUID: Int64] = [:]
    @State private var shareURL: URL?
    @State private var askingLink = false
    @State private var linkText = ""
    @State private var showWhatsNew = false
    @AppStorage(SettingsKey.whatsNewSeen) private var whatsNewSeen = ""
    @State private var tab: RootTab = .home
    @State private var showOnboarding = false
    // 7.8.0: controller navigation.
    @StateObject private var pad = LibraryController()
    @State private var focusID: UUID?
    @State private var gridWidth: CGFloat = 390
    @AppStorage(SettingsKey.onboarding7Seen) private var onboardingSeen = false
    @State private var showSetupCenter = false
    @ObservedObject private var jit = JITManager.shared
    /// 9.0.0 iPad: regular width shows the library with a sidebar and bigger Home cards.
    @Environment(\.horizontalSizeClass) private var horizontal
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false

    private var regular: Bool { horizontal == .regular }
    private var cardSize: LibraryCardSize { LibraryCardSize(rawValue: cardSizeRaw) ?? .medium }
    private var grouping: LibraryGrouping { LibraryGrouping(rawValue: groupingRaw) ?? .none }
    private var gridMinimum: CGFloat { cardSize.minimum(regular: regular) }

    private var sort: LibrarySortOrder { LibrarySortOrder(rawValue: sortRaw) ?? .playedRecent }

    private var hiddenCollectionGames: Set<UUID> { collections.hiddenGameIDs }

    private func isVisible(_ game: Game) -> Bool {
        if privacy.isUnlocked { return true }
        return !privacy.isHidden(game.id) && !hiddenCollectionGames.contains(game.id)
    }

    private var visibleCollections: [GameCollection] {
        collections.collections.filter { privacy.isUnlocked || !$0.isHidden }
    }

    private var visible: [Game] {
        _ = customOrder  // redraws after Arrange by Hand
        var list = store.games.filter(isVisible)
        switch filter {
        case .all: break
        case .favorites: list = list.filter { $0.isFavorite }
        case .ready: list = list.filter { GameReadiness.setupReason(for: $0) == nil }
        case .engine(let engine): list = list.filter { $0.engine == engine }
        case .collection(let id):
            guard let collection = collections.collections.first(where: { $0.id == id }) else { return [] }
            let members = collection.members(of: list)
            let found = searched(members)
            // A hand-made collection keeps its own order.
            return collection.isSmart ? sort.sort(found, sizes: sizes) : found
        }
        list = searched(list)
        return sort.sort(list, sizes: sizes)
    }

    /// 11.0.0: the search language (Core/SearchQuery.swift): words, engine:mz, status:playing, tag:, rating:4, is:favorite, -word.
    private func searched(_ list: [Game]) -> [Game] {
        let query = SearchQuery(search)
        return query.isEmpty ? list : list.filter { query.matches(SearchFields(game: $0)) }
    }

    /// Games whose names must not show anywhere right now (hidden ones while the privacy lock is on).
    private var lockedIDs: Set<UUID> {
        privacy.isUnlocked ? [] : privacy.hiddenGames.union(hiddenCollectionGames)
    }

    private var homeModel: HomeModel {
        // Setup reasons depend on the pairing file.
        _ = jit.pairingPresent
        return HomeModel(games: store.games.filter(isVisible), sections: homeSections, showHero: showContinue)
    }

    private var summary: String {
        let list = store.games.filter(isVisible)
        let total = list.reduce(0) { $0 + $1.playSeconds }
        return "\(list.count) game\(list.count == 1 ? "" : "s") · \(formatHours(total)) played"
    }

    private func engineCount(_ engine: GameEngine) -> Int {
        store.games.filter { isVisible($0) && $0.engine == engine }.count
    }

    private var hasHiddenContent: Bool {
        !privacy.hiddenGames.isEmpty || collections.collections.contains { $0.isHidden }
    }

    private var engines: [GameEngine] {
        var seen: [GameEngine] = []
        for game in store.games where !seen.contains(game.engine) { seen.append(game.engine) }
        return seen
    }

    /// 8.14.0: Play from the game page, the same way for touch and controller: the game as it is now in the library
    /// (a copy kept from opening the page would start with the settings from before), started when the page has closed.
    private func playFromPage(_ chosen: Game) {
        let fresh = store.game(id: chosen.id) ?? chosen
        AppLog.log("play: \(fresh.name) chosen on the game page")
        pendingPlay = fresh
        if detail == nil {
            startPendingPlay()
            return
        }
        detail = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { startPendingPlay() }
    }

    /// 9.0.0: every Play outside the game page (Resume, context menu, tap-to-play, controller X) starts the game as it
    /// is now in the library, and a game that crashed at its last start opens its page instead (as play links do).
    private func play(_ game: Game) {
        let fresh = store.game(id: game.id) ?? game
        if LaunchGuard.crashedRuntime(for: fresh.id) != nil {
            detail = fresh
            return
        }
        playing = fresh
    }

    private func startPendingPlay() {
        guard let next = pendingPlay, detail == nil else { return }
        pendingPlay = nil
        playing = nil
        DispatchQueue.main.async {
            AppLog.log("play: opening the player for \(next.name)")
            playing = next
        }
    }

    // Split in parts, so the compiler can check each on its own.
    var body: some View {
        dialogs
        .onAppear { startPad() }
        .onChange(of: playing?.id) { _, id in
            // The player's controller code took the handlers; take them back when the game closes.
            if id == nil { startPad() }
            // 12.5.1: a packed game may just have unpacked itself.
            if id == nil { Task { await RPGMakerInside.check(store) } }
        }
        .onChange(of: appState.pendingPlay) { _, id in
            guard let id else { return }
            appState.pendingPlay = nil
            startFromLink(id)
        }
        .onChange(of: appState.pendingPage) { _, id in
            guard let id else { return }
            appState.pendingPage = nil
            guard let game = store.game(id: id), isVisible(game), playing == nil else { return }
            detail = game
        }
        .onChange(of: appState.pendingLink) { _, link in
            guard let link else { return }
            appState.pendingLink = nil
            follow(link)
        }
        .task {
            if let link = appState.pendingLink { appState.pendingLink = nil; follow(link) }
            // Asked for before this screen existed (a Shortcut or Spotlight started NexPlay).
            if let id = appState.pendingPlay { appState.pendingPlay = nil; startFromLink(id) }
            if let id = appState.pendingPage, let game = store.game(id: id), isVisible(game) {
                appState.pendingPage = nil
                detail = game
            }
            await RPGMakerInside.check(store)
        }
        .task(id: store.games) {
            // Trophies and Spotlight follow the library, a moment after the last change.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, playing == nil else { return }
            for trophy in TrophyCase.check(games: store.games).prefix(1) {
                NexHaptics.success()
                NexBanner.show("Trophy unlocked: \(trophy.title)", symbol: trophy.symbol, seconds: 4)
            }
            SpotlightIndex.update(store.games, hidden: privacy.hiddenGames.union(hiddenCollectionGames))
        }
        .task(id: sort) {
            guard sort.needsSizes else { return }
            let games = store.games
            sizes = await Task.detached(priority: .utility) {
                var result: [UUID: Int64] = [:]
                for game in games { result[game.id] = GameScanner.size(of: Paths.folder(for: game)) }
                return result
            }.value
        }
    }


    private var tabs: some View {
        ZStack(alignment: .bottom) {
            switch tab {
            case .settings:
                SettingsView(embedded: true)
                    .environmentObject(store)
                    .environmentObject(privacy)
                    .environment(\.nexTabBarInset, NexMetrics.tabBarClearance)
            case .activity:
                ActivityScreen(locked: lockedIDs) { game in detail = game }
                    .environmentObject(store)
                    .environment(\.nexTabBarInset, NexMetrics.tabBarClearance)
            case .home:
                homeStack
            case .library:
                libraryStack
            }
            if !selecting {
                // 8.7.10: no edge fade: it painted a dark band over the bottom of every screen.
                NexTabBar(tab: $tab)
                    .padding(.bottom, 4)
            }
        }
        .background { shortcutButtons }
    }

    private var screens: some View {
        tabs
        .fullScreenCover(item: $playing) { game in
            GameScreen(game: game, store: store, onExit: {
                playing = nil
                if AutoBackup.isEnabled {
                    Task.detached(priority: .utility) { AutoBackup.run(game) }
                }
                // 9.11.0: send this game's saves and states to the sync folder (a few seconds later: the game
                // may still be writing).
                let latest = store.games.first { $0.id == game.id } ?? game
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { SyncFolder.autoSync([latest]) }
            })
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $detail, onDismiss: startPendingPlay) { game in
            GameDetailView(gameID: game.id) { chosen in
                // 8.10.4: the player opens when the game page has really closed (onDismiss), not after a guessed
                // delay: a cover presented while another one was still closing was dropped, and `playing` then kept
                // its value, so Play did nothing until the app restarted. 8.10.4: the card-to-page zoom is gone
                // too: its interactive dismiss gesture swallowed taps on Back.
                playFromPage(chosen)
            }
            .environmentObject(store)
            .environmentObject(collections)
            .environmentObject(privacy)
        }
        .sheet(isPresented: $showCollections) {
            CollectionsManagerView().environmentObject(collections)
        }
        .alert("Download a Game", isPresented: $askingLink) {
            TextField("https://…", text: $linkText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Cancel", role: .cancel) {}
            Button("Download") {
                let link = linkText
                store.importFromLink(link)
            }
        } message: {
            Text("Paste one or more download links to ZIP, 7z, RAR, HTML or SWF files. Google Drive, Dropbox, OneDrive and GitHub share links work too.")
        }
        .sheet(isPresented: $showHomeEditor) { HomeEditor() }
        .sheet(isPresented: $arranging) {
            ArrangeGamesView(games: LibrarySortOrder.custom.sort(store.games.filter(isVisible), sizes: [:])) { sortRaw = LibrarySortOrder.custom.rawValue }
        }
        .sheet(isPresented: $showSetupCenter) {
            NavigationStack {
                SetupCenterView()
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { showSetupCenter = false } }
                    }
            }
        }
        .sheet(isPresented: $showPalette, onDismiss: runPaletteChoice) {
            CommandPalette(games: store.games.filter(isVisible)) { choice in
                paletteChoice = choice
                showPalette = false
            }
        }
        .sheet(item: $tagging) { request in
            TagEditor(title: request.ids.count == 1 ? "Tags" : "Add Tags to \(request.ids.count) Games",
                      suggestions: GameTags.all(store.games.filter(isVisible)), tags: request.tags) { tags in
                for id in request.ids {
                    store.mutate(id) { game in
                        game.tags = GameTags.clean(request.ids.count == 1 ? tags : (game.tags ?? []) + tags)
                    }
                }
                endSelecting()
            }
        }
        .alert("Smart Collection", isPresented: $savingSearch) {
            TextField("Name", text: $smartName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                collections.createSmart(name: smartName, rule: search)
                if let made = collections.collections.last, made.isSmart {
                    search = ""
                    filter = .collection(made.id)
                }
            }
        } message: {
            Text("Keeps the search \u{201C}\(search)\u{201D} as a collection that fills itself.")
        }
        .sheet(isPresented: $showWhatsNew, onDismiss: { whatsNewSeen = WhatsNewView.version }) {
            WhatsNewView(standalone: true)
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView()
        }
        .task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard playing == nil && detail == nil else { return }
            // 8.7.0: back after "Close NexPlay" for a Windows game: its page opens again (Play starts it).
            if let id = WindowsPendingPlay.take(), let game = store.game(id: id), isVisible(game) {
                AppLog.log("windows: opening \(game.name)'s page again after the restart")
                detail = game
                return
            }
            if !onboardingSeen {
                showOnboarding = true
            } else if whatsNewSeen != WhatsNewView.version {
                showWhatsNew = true
            }
        }
        .sheet(item: Binding(
            get: { appState.pendingBackup.map { ShareItem(url: $0) } },
            set: { if $0 == nil { appState.pendingBackup = nil } }
        )) { item in
            BackupTargetPicker(zip: item.url).environmentObject(store)
        }
        .sheet(item: Binding(
            get: { shareURL.map { ShareItem(url: $0) } },
            set: { if $0 == nil { shareURL = nil } }
        )) { item in
            ActivityView(items: [item.url])
        }
    }

    private var dialogs: some View {
        screens
        .alert("Import", isPresented: Binding(
            get: { store.importMessage != nil },
            set: { if !$0 { store.importMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.importMessage ?? "")
        }
        .alert("Saves found", isPresented: Binding(
            get: { store.rescueOffer != nil && store.importMessage == nil },
            set: { if !$0 { store.rescueOffer = nil } }
        ), presenting: store.rescueOffer) { offer in
            Button("Put Them Back") {
                Task { await store.acceptRescue(offer) }
            }
            Button("Not Now", role: .cancel) {}
        } message: { offer in
            Text("Saves of a deleted copy of \(offer.gameName) were kept. Put them back into the game you just imported? Files that would be replaced are kept as .nex-displaced.bak copies.")
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(
            get: { !pendingDelete.isEmpty },
            set: { if !$0 { pendingDelete = [] } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteNow(pendingDelete) }
        } message: {
            Text("Save files are kept in Rescued Saves. Browser-mode saves are deleted.")
        }
    }

    private var libraryStack: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if store.games.isEmpty && !store.isImporting {
                    emptyState
                } else if regular {
                    // 9.0.0 iPad: filters and collections in a sidebar instead of the chip row.
                    HStack(spacing: 0) {
                        librarySidebar
                        content
                    }
                } else {
                    content
                }
                if selecting { selectionBar }
                floating
            }
            .nexAnimation(NexMotion.smooth, value: store.isImporting)
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Library")
            // 7.13.5: under the title. The default placement on iOS 26+ is a bottom bar, which sat behind NexTabBar.
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search, or engine:mz status:playing tag:…")
            .searchFocused($searchFocused)
            .searchSuggestions { searchSuggestions }
            .toolbar { toolbar }
            // 9.0.0: games dropped from Files (iPad Split View, Slide Over, Stage Manager) are imported.
            .onDrop(of: [UTType.item], isTargeted: $dropTargeted) { providers in
                acceptDrop(providers)
            }
        }
    }

    // MARK: - Home (11.0.0: HomeScreen.swift)

    private var homeStack: some View {
        ZStack(alignment: .bottom) {
            if store.games.isEmpty && !store.isImporting {
                emptyState
            } else {
                NexHomeView(model: homeModel, summary: PlaySummary(journal.sessions, hidden: lockedIDs),
                            collections: homeCollections, regular: regular, focusID: focusID,
                            unlocked: hasHiddenContent ? privacy.isUnlocked : nil, actions: homeActions) { game in
                    contextMenu(for: game)
                }
            }
            floating
        }
        .background(AppBackground().ignoresSafeArea())
        .onDrop(of: [UTType.item], isTargeted: $dropTargeted) { providers in acceptDrop(providers) }
    }

    private var homeCollections: [HomeCollection] {
        let games = store.games.filter(isVisible)
        return visibleCollections.map { HomeCollection(collection: $0, games: $0.members(of: games)) }.filter { !$0.games.isEmpty }
    }

    private var homeActions: HomeActions {
        HomeActions(play: { play($0) }, open: { tap($0) }, search: { showPalette = true },
                    library: { filter = .all; tab = .library }, activity: { tab = .activity },
                    setup: { showSetupCenter = true }, surprise: { surprise() }, edit: { showHomeEditor = true }, lock: { toggleLock() },
                    collection: { id in filter = .collection(id); tab = .library })
    }

    /// The drop target, the + button and the import card, over Home and Library.
    @ViewBuilder private var floating: some View {
        if dropTargeted { dropOverlay }
        if !selecting {
            HStack {
                Spacer()
                addMenu
            }
            .padding(.trailing, 18)
            .padding(.bottom, 74)
        }
        VStack(spacing: 10) {
            DownloadsCard(center: store.downloads)
            if store.isImporting {
                ImportCardHost(meter: store.importMeter) { store.cancelImport() }
            }
        }
        .padding(.bottom, selecting ? 76 : 136)
    }

    private func runPaletteChoice() {
        guard let choice = paletteChoice else { return }
        paletteChoice = nil
        switch choice {
        case .open(let id): if let game = store.game(id: id) { detail = game }
        case .play(let id): if let game = store.game(id: id) { play(game) }
        case .settings(let page):
            tab = .settings
            appState.settingsPage = page
        case .search(let text):
            filter = .all
            search = text
            tab = .library
        case .command(let command):
            switch command {
            case .addFile: importFiles()
            case .addFolder: importFolders()
            case .download:
                linkText = Self.pastedLink()
                askingLink = true
            case .activity: tab = .activity
            case .surprise: surprise()
            case .editHome: showHomeEditor = true
            case .setup: showSetupCenter = true
            case .collections: showCollections = true
            }
        }
    }

    /// A play link, a Shortcut or Siri.
    /// 11.1.0: a widget's shortcut. A running game is never interrupted.
    private func follow(_ link: NexLink) {
        guard playing == nil else { return }
        if link == .resume {
            // Hidden games stay out of it, like in Shortcuts.
            let last = store.games.filter { isVisible($0) && $0.lastPlayed != nil }.max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }
            if let last { startFromLink(last.id) } else { tab = .library }
            return
        }
        let wait = detail == nil ? 0.0 : 0.6
        detail = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            switch link {
            case .surprise: surprise()
            case .search: showPalette = true
            case .library: tab = .library
            case .activity: tab = .activity
            case .resume: break
            }
        }
    }

    private func startFromLink(_ id: UUID) {
        // Hidden games only start from a link while hidden games are shown.
        guard let game = store.game(id: id), isVisible(game), playing == nil else { return }
        // 7.10.0: a game that crashed at start opens its page instead of starting again.
        if LaunchGuard.crashedRuntime(for: game.id) != nil {
            detail = game
            return
        }
        playFromPage(game)
    }

    private func toggleLock() {
        if privacy.isUnlocked { privacy.lock() } else { Task { await privacy.unlock() } }
    }

    private func endSelecting() {
        selecting = false
        selection = []
    }

    /// 10.0.0: a link on the clipboard fills the Download from Link field (also when words surround it).
    @MainActor static func pastedLink() -> String {
        guard UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs else { return "" }
        let links = LinkNormalizer.links(in: UIPasteboard.general.string ?? "")
        if links.isEmpty, let url = UIPasteboard.general.url, let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") {
            return url.absoluteString
        }
        return links.map(\.absoluteString).joined(separator: " ")
    }

    /// The floating + (Files, Folder, Folder of Games, Link).
    private var addMenu: some View {
        Menu {
            Button { importFiles() } label: { Label("Game File (ZIP, 7z, RAR, EXE, HTML)…", systemImage: "doc.zipper") }
            Button { importFolders() } label: { Label("Game Folder…", systemImage: "folder") }
            Button { importBulk() } label: { Label("Folder of Many Games…", systemImage: "folder.badge.gearshape") }
            Button {
                linkText = Self.pastedLink()
                askingLink = true
            } label: { Label("Download from Link…", systemImage: "link.badge.plus") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(NexColor.accentGradient, in: Circle())
                .shadow(color: NexColor.accent.opacity(0.5), radius: 12, y: 5)
                .contentShape(.hoverEffect, Circle())
                .hoverEffect(.lift)
        }
        .accessibilityLabel("Add games")
    }

    // MARK: - iPad (9.0.0)

    /// Library filters and collections as a sidebar (regular width).
    private var librarySidebar: some View {
        let all = store.games.filter(isVisible)
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                NexSectionHeader(title: "Library", symbol: "square.grid.2x2.fill", tint: NexColor.accent)
                    .padding(.bottom, 4)
                sidebarRow("All Games", symbol: "square.grid.2x2", color: NexColor.accent, count: all.count, value: .all)
                sidebarRow("Favorites", symbol: "heart.fill", color: .pink, count: all.filter { $0.isFavorite }.count,
                           value: .favorites)
                sidebarRow("Ready to Play", symbol: "checkmark.seal.fill", color: NexColor.success, count: nil, value: .ready)
                if !engines.isEmpty {
                    NexSectionHeader(title: "Engines", symbol: "cpu", tint: .orange)
                        .padding(.top, 14).padding(.bottom, 4)
                    ForEach(engines, id: \.self) { engine in
                        sidebarRow(engine.title, symbol: engine.symbol, color: engine.accent, count: engineCount(engine),
                                   value: .engine(engine))
                    }
                }
                HStack {
                    NexSectionHeader(title: "Collections", symbol: "folder.fill", tint: .teal)
                    Button { showCollections = true } label: {
                        Image(systemName: "plus.circle.fill").font(.body).foregroundStyle(NexColor.accentSoft)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Manage collections")
                }
                .padding(.top, 14).padding(.bottom, 4)
                if visibleCollections.isEmpty {
                    Text("Group games into collections with the + button or a game's menu.")
                        .font(NexType.caption)
                        .foregroundStyle(NexColor.textSoft)
                        .padding(.horizontal, 8)
                }
                ForEach(visibleCollections) { collection in
                    sidebarRow(collection.name, symbol: collection.isHidden ? "lock.fill" : (collection.isSmart ? "wand.and.stars" : "folder.fill"), color: collection.color,
                               count: collection.members(of: all).count, value: .collection(collection.id))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, NexMetrics.tabBarClearance + 20)
        }
        .frame(width: 270)
        .background(NexColor.surface.opacity(0.55).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .trailing) {
            Rectangle().fill(NexColor.stroke).frame(width: 1).ignoresSafeArea(edges: .bottom)
        }
    }

    private func sidebarRow(_ title: String, symbol: String, color: Color, count: Int?, value: LibraryFilter) -> some View {
        let active = filter == value
        return Button {
            if !active { NexHaptics.selection() }
            NexMotion.run(NexMotion.snappy) { filter = value }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? Color.white : color)
                    .frame(width: 28, height: 28)
                    .background(active ? color.opacity(0.9) : color.opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title)
                    .font(NexType.label)
                    .foregroundStyle(NexColor.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let count {
                    Text("\(count)")
                        .font(NexType.captionStrong.monospacedDigit())
                        .foregroundStyle(NexColor.textSoft)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NexColor.accent.opacity(0.18))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(NexColor.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
            .background(NexColor.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down.on.square.fill")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(NexColor.accentSoft)
                    Text("Drop to Add Games").font(NexType.title(22)).foregroundStyle(NexColor.text)
                    Text("Archives, folders, .exe, HTML and SWF files").font(NexType.caption).foregroundStyle(NexColor.textSoft)
                }
            }
            .padding(16)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// Copies every dropped item into a temporary folder (the item provider's file is gone once its callback
    /// returns) and imports them in one queue. The folder name starts with "LinkImport-", so the import queue
    /// deletes the whole copy when it is done (`LibraryStore.removeTemporary`).
    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await LibraryDrop.copy(provider) { urls.append(url) }
            }
            AppLog.log("import: \(urls.count) of \(providers.count) dropped item(s) copied")
            guard !urls.isEmpty else {
                store.importMessage = "NexPlay couldn't read the dropped items. Try + > Game File instead."
                return
            }
            if tab == .settings || tab == .activity { tab = .library }
            await store.importItems(urls)
        }
        return true
    }

    /// Hardware keyboard shortcuts (iPad keyboard cases): ⌘1–3 tabs, ⌘F search, ⌘O add files, ⇧⌘O add a folder,
    /// ⌘⇧L download from a link. Invisible buttons; iPadOS lists them when ⌘ is held.
    @ViewBuilder private var shortcutButtons: some View {
        Group {
            Button("Home") { tab = .home }.keyboardShortcut("1", modifiers: .command)
            Button("Library") { tab = .library }.keyboardShortcut("2", modifiers: .command)
            Button("Activity") { tab = .activity }.keyboardShortcut("3", modifiers: .command)
            Button("Settings") { tab = .settings }.keyboardShortcut("4", modifiers: .command)
            Button("Find Anything") { showPalette = true }.keyboardShortcut("k", modifiers: .command)
            Button("Search Games") {
                if tab != .library { tab = .library }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { searchFocused = true }
            }
            .keyboardShortcut("f", modifiers: .command)
            Button("Add Game File") { importFiles() }.keyboardShortcut("o", modifiers: .command)
            Button("Add Game Folder") { importFolders() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Download from Link") {
                linkText = Self.pastedLink()
                askingLink = true
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }
        .disabled(playing != nil || detail != nil)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Controller navigation (7.8.0)

    /// The games the focus ring moves through on the current tab.
    private var navList: [Game] {
        if tab == .activity { return [] }
        if tab == .library { return grouping == .none ? visible : grouping.groups(visible).flatMap(\.games) }
        return homeModel.order
    }

    private var navColumns: Int {
        guard tab == .library, layout != "list", grouping == .none else { return 1 }
        return max(1, Int((gridWidth - 32 + 14) / (gridMinimum + 14)))
    }

    private var focusedGame: Game? {
        guard let focusID else { return nil }
        return store.game(id: focusID)
    }

    private func startPad() {
        pad.onMove = { dx, dy in moveFocus(dx, dy) }
        pad.onButton = { button in padButton(button) }
        pad.start()
    }

    private func moveFocus(_ dx: Int, _ dy: Int) {
        guard playing == nil, detail == nil, tab == .home || tab == .library, !selecting else { return }
        let list = navList
        guard !list.isEmpty else { return }
        guard let current = focusID, let index = list.firstIndex(where: { $0.id == current }) else {
            focusID = list.first?.id
            return
        }
        let next = min(max(index + dx + dy * navColumns, 0), list.count - 1)
        focusID = list[next].id
    }

    private func padButton(_ button: LibraryController.Button) {
        guard playing == nil else { return }
        switch button {
        case .a:
            if let open = detail {
                playFromPage(open)
            } else if tab != .settings, let game = focusedGame {
                detail = game
            }
        case .x:
            if let open = detail {
                playFromPage(open)
            } else if tab != .settings, let game = focusedGame {
                play(game)
            }
        case .b:
            if detail != nil { detail = nil } else { focusID = nil }
        case .y:
            if detail == nil, let game = focusedGame { store.toggleFavorite(game) }
        case .l1, .r1:
            guard detail == nil else { return }
            let all = RootTab.allCases
            let index = all.firstIndex(of: tab) ?? 0
            let step = button == .r1 ? 1 : all.count - 1
            tab = all[(index + step) % all.count]
            focusID = nil
        case .menu:
            guard detail == nil else { return }
            tab = tab == .settings ? .home : .settings
        }
    }

    private var deleteTitle: String {
        if pendingDelete.count == 1, let game = pendingDelete.first { return "Delete \(game.name)?" }
        return "Delete \(pendingDelete.count) games?"
    }

    // MARK: - Content

    private var content: some View {
        // 9.0.0: filtered and sorted once per update (was three times: empty check and both layouts).
        let visible = self.visible
        return ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !search.isEmpty && !visible.isEmpty {
                    HStack {
                        Text("\(visible.count) found").font(NexType.caption).foregroundStyle(NexColor.textSoft)
                        Spacer()
                        Button {
                            smartName = ""
                            savingSearch = true
                        } label: { Label("Save as Collection", systemImage: "wand.and.stars").font(NexType.captionStrong) }
                            .buttonStyle(NexGlassButtonStyle(fullWidth: false))
                    }
                }
                if !store.games.isEmpty && search.isEmpty {
                    Text(summary).font(NexType.caption).foregroundStyle(NexColor.textSoft)
                }
                if !regular { chips }
                if visible.isEmpty {
                    // 10.0.0: says why it is empty and offers the way back.
                    VStack(spacing: 12) {
                        Image(systemName: search.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(NexColor.accentSoft)
                        Text(search.isEmpty ? (store.games.isEmpty ? "Nothing here yet." : "No games in this filter.")
                                            : "No games match \u{201C}\(search)\u{201D}.")
                            .font(NexType.body)
                            .foregroundStyle(NexColor.textSoft)
                            .multilineTextAlignment(.center)
                        if case .collection(let id) = filter, let rule = collections.collections.first(where: { $0.id == id })?.rule {
                            Text("This collection fills itself with \(rule).")
                                .font(NexType.caption).foregroundStyle(NexColor.textSoft)
                        }
                        if !search.isEmpty || filter != .all {
                            Button {
                                NexHaptics.tap()
                                withAnimation(NexMotion.pick(NexMotion.snappy)) {
                                    search = ""
                                    filter = .all
                                }
                            } label: { Label("Show All Games", systemImage: "arrow.uturn.backward") }
                                .buttonStyle(NexGlassButtonStyle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else if grouping == .none {
                    games(visible)
                } else {
                    // 11.0.0: groups with sticky titles.
                    LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                        ForEach(grouping.groups(visible)) { group in
                            Section {
                                games(group.games)
                            } header: {
                                HStack(spacing: 8) {
                                    Text(group.title).font(NexType.heading).foregroundStyle(NexColor.text)
                                    Text("\(group.games.count)").font(NexType.captionStrong.monospacedDigit()).foregroundStyle(NexColor.textSoft)
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 34)
                                .nexGlassCapsule()
                                .padding(.vertical, 2)
                                .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
            }
            .padding()
            // 8.1.1: room for the + button and the tab bar.
            .padding(.bottom, selecting ? 70 : NexMetrics.tabBarClearance + 56)
        }
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { gridWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, width in gridWidth = width }
        })
        .onChange(of: focusID) { _, id in
            guard let id else { return }
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
        }
        }
    }

    /// The games as cards, banners or rows.
    @ViewBuilder private func games(_ list: [Game]) -> some View {
        if layout == "list" {
            LazyVStack(spacing: 10) {
                ForEach(list) { game in
                    GameRow(game: game, selected: selecting ? selection.contains(game.id) : nil)
                        .focusRing(focusID == game.id)
                        .id(game.id)
                        .onTapGesture { tap(game) }
                        .contextMenu { contextMenu(for: game) }
                }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: gridMinimum), spacing: 14, alignment: .top)], spacing: cardSize == .small ? 14 : 18) {
                ForEach(list) { game in
                    Group {
                        if cardSize == .large {
                            GameBanner(game: game, selected: selecting ? selection.contains(game.id) : nil)
                        } else {
                            GameCard(game: game, titleUnder: titleUnder && cardSize == .medium, small: cardSize == .small,
                                     selected: selecting ? selection.contains(game.id) : nil)
                        }
                    }
                    .focusRing(focusID == game.id)
                    .id(game.id)
                    .contentShape(Rectangle())
                    .onTapGesture { tap(game) }
                    .contextMenu { contextMenu(for: game) }
                }
            }
        }
    }

    /// Filters to tap while searching.
    @ViewBuilder private var searchSuggestions: some View {
        if search.isEmpty {
            ForEach(["status:playing", "is:unplayed", "is:favorite", "rating:4"], id: \.self) { text in
                Label(text, systemImage: "line.3.horizontal.decrease.circle").searchCompletion(text)
            }
            ForEach(GameTags.all(store.games.filter(isVisible)).prefix(4), id: \.self) { tag in
                let text = tag.contains(" ") ? "tag:\"\(tag)\"" : "tag:\(tag)"
                Label(tag, systemImage: "tag.fill").searchCompletion(text)
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", color: NexColor.accent, active: filter == .all) { filter = .all }
                chip("Favorites", color: .pink, active: filter == .favorites) { filter = .favorites }
                chip("Ready to Play", color: NexColor.success, active: filter == .ready, symbol: "checkmark.seal.fill") { filter = .ready }
                ForEach(engines, id: \.self) { engine in
                    chip("\(engine.badge) \(engineCount(engine))", color: engine.accent, active: filter == .engine(engine),
                         symbol: engine.symbol) { filter = .engine(engine) }
                }
                ForEach(visibleCollections) { collection in
                    chip(collection.name, color: collection.color, active: filter == .collection(collection.id),
                         locked: collection.isHidden) { filter = .collection(collection.id) }
                }
                Button { showCollections = true } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NexColor.text)
                        .frame(width: 40, height: 32)
                        .nexGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Manage collections")
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ title: String, color: Color, active: Bool, locked: Bool = false, symbol: String? = nil,
                      action: @escaping () -> Void) -> some View {
        Button {
            if !active { NexHaptics.selection() }
            NexMotion.run(NexMotion.snappy) { action() }
        } label: {
            // 8.1.1: active chips are filled with their colour; the others are glass with the colour as a dot.
            HStack(spacing: 5) {
                if locked { Image(systemName: "lock.fill").font(.caption2) }
                if let symbol {
                    Image(systemName: symbol).font(.caption2.weight(.semibold))
                        .foregroundStyle(active ? Color.white : color)
                }
                Text(title).font(NexType.label).lineLimit(1)
            }
            .foregroundStyle(active ? Color.white : NexColor.text)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if active { Capsule().fill(color) }
            }
            .modifier(ChipGlass(active: active))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var selectionBar: some View {
        let ids = Array(selection)
        return HStack(spacing: 14) {
            Button("Cancel") { endSelecting() }
            Button(selection.count == visible.count ? "None" : "All") {
                selection = selection.count == visible.count ? [] : Set(visible.map(\.id))
            }
            Spacer(minLength: 0)
            Text("\(selection.count)").font(NexType.number).foregroundStyle(NexColor.textSoft)
            Spacer(minLength: 0)
            Menu {
                Menu {
                    ForEach(GameStatus.allCases) { status in
                        Button { apply(ids) { $0.setStatus(status) } } label: { Label(status.title, systemImage: status.symbol) }
                    }
                } label: { Label("Status", systemImage: "flag.fill") }
                Menu {
                    ForEach((1...5).reversed(), id: \.self) { stars in
                        Button(String(repeating: "★", count: stars)) { apply(ids) { $0.rating = stars } }
                    }
                    Button("No Rating") { apply(ids) { $0.rating = nil } }
                } label: { Label("Rating", systemImage: "star.fill") }
                Button { tagging = TagRequest(ids: ids, tags: []) } label: { Label("Add Tags…", systemImage: "tag.fill") }
                Button { apply(ids) { $0.isFavorite = true } } label: { Label("Favorite", systemImage: "heart.fill") }
                Button { apply(ids) { $0.isFavorite = false } } label: { Label("Unfavorite", systemImage: "heart.slash") }
                let handMade = collections.collections.filter { !$0.isSmart }
                if !handMade.isEmpty {
                    Menu {
                        ForEach(handMade) { collection in
                            Button(collection.name) {
                                collections.add(ids, to: collection.id)
                                endSelecting()
                            }
                        }
                    } label: { Label("Add to Collection", systemImage: "folder.badge.plus") }
                }
                Button {
                    for id in ids { privacy.setHidden(id, true) }
                    endSelecting()
                } label: { Label("Hide", systemImage: "eye.slash") }
            } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                .disabled(selection.isEmpty)
            Button(role: .destructive) {
                pendingDelete = store.games.filter { selection.contains($0.id) }
            } label: { Image(systemName: "trash").foregroundStyle(selection.isEmpty ? NexColor.textSoft : NexColor.danger) }
                .disabled(selection.isEmpty)
                .accessibilityLabel("Delete \(selection.count) games")
        }
        .font(NexType.label)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .nexGlass(in: RoundedRectangle(cornerRadius: NexMetrics.cornerL, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    /// One change to every selected game, then selecting ends.
    private func apply(_ ids: [UUID], _ change: (inout Game) -> Void) {
        for id in ids { store.mutate(id, change) }
        NexHaptics.success()
        endSelecting()
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarLeading) {
            if hasHiddenContent {
                Button { toggleLock() } label: { Image(systemName: privacy.isUnlocked ? "lock.open" : "lock") }
                    .accessibilityLabel(privacy.isUnlocked ? "Hide hidden games" : "Show hidden games")
            }
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Menu {
                Picker("Sort", selection: $sortRaw) {
                    ForEach(LibrarySortOrder.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.menu)
                Button { arranging = true } label: { Label("Arrange by Hand…", systemImage: "hand.draw") }
                    .disabled(store.games.isEmpty)
                Picker("Layout", selection: $layout) {
                    Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                    Label("List", systemImage: "list.bullet").tag("list")
                }
                Picker("Card Size", selection: $cardSizeRaw) {
                    ForEach(LibraryCardSize.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .pickerStyle(.menu)
                Picker("Group By", selection: $groupingRaw) {
                    ForEach(LibraryGrouping.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .pickerStyle(.menu)
                Divider()
                Button { selecting = true; selection = [] } label: { Label("Select", systemImage: "checkmark.circle") }
                Button { surprise() } label: { Label("Surprise Me", systemImage: "dice.fill") }
                    .disabled(store.games.isEmpty)
            } label: { Image(systemName: "arrow.up.arrow.down") }
                .accessibilityLabel("Sort and view")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 54))
                .foregroundStyle(NexColor.accentSoft)
            Text("No games yet").nexDisplay(26).foregroundStyle(NexColor.text)
            Text("Add a game as a ZIP, 7z or RAR archive (split parts too: pick them all), an .exe, or a folder. NexPlay plays RPG Maker XP to MZ and 2000/2003, Ren'Py, Godot, Flash, Twine, Construct, TyranoBuilder, other HTML5 games and Windows games. Tip: open an archive from the Files app with NexPlay.")
                .font(NexType.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(NexColor.textSoft)
            Button { importFiles() } label: { Label("Add a Game", systemImage: "plus") }
                .buttonStyle(NexPrimaryButtonStyle())
            Button { importFolders() } label: { Label("Add a Game Folder", systemImage: "folder") }
                .buttonStyle(NexGlassButtonStyle())
        }
        .frame(maxWidth: 420)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func tap(_ game: Game) {
        if selecting {
            if selection.contains(game.id) { selection.remove(game.id) } else { selection.insert(game.id) }
        } else if UserDefaults.standard.object(forKey: SettingsKey.tapOpensGamePage) as? Bool ?? true {
            detail = game
        } else {
            play(game)
        }
    }

    /// Opens a random game that isn't finished or dropped, preferring ones not played yet.
    private func surprise() {
        let pool = store.games.filter { isVisible($0) && $0.playStatus != .completed && $0.playStatus != .dropped }
        let fresh = pool.filter { $0.playCount == 0 }
        guard let pick = (fresh.isEmpty ? pool : fresh).randomElement() ?? store.games.filter(isVisible).randomElement() else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        detail = pick
    }

    @ViewBuilder
    private func contextMenu(for game: Game) -> some View {
        Button { play(game) } label: { Label(WindowsEngine.playTitle(for: game), systemImage: "play.fill") }
        Button { detail = game } label: { Label("Options", systemImage: "info.circle") }
        if let link = PlayLink.url(for: game) {
            Button {
                UIPasteboard.general.url = link
            } label: { Label("Copy Play Link (for Shortcuts)", systemImage: "link") }
        }
        Button {
            NexHaptics.tap()
            store.toggleFavorite(game)
        } label: {
            Label(game.isFavorite ? "Unfavorite" : "Favorite", systemImage: game.isFavorite ? "heart.slash" : "heart")
        }
        // 10.0.0: the play status without opening Game Settings.
        Menu {
            ForEach(GameStatus.allCases) { status in
                Button {
                    NexHaptics.selection()
                    store.mutate(game.id) { $0.setStatus(status) }
                } label: {
                    if game.playStatus == status {
                        Label(status.title, systemImage: "checkmark")
                    } else {
                        Label(status.title, systemImage: status.symbol)
                    }
                }
            }
        } label: { Label("Status: \(game.playStatus.title)", systemImage: game.playStatus.symbol) }
        Menu {
            ForEach((1...5).reversed(), id: \.self) { stars in
                Button {
                    store.mutate(game.id) { $0.rating = stars }
                } label: {
                    if game.rating == stars {
                        Label(String(repeating: "★", count: stars), systemImage: "checkmark")
                    } else {
                        Text(String(repeating: "★", count: stars))
                    }
                }
            }
            if game.rating != nil { Button("Clear Rating") { store.mutate(game.id) { $0.rating = nil } } }
        } label: { Label("Rating", systemImage: "star") }
        Button { tagging = TagRequest(ids: [game.id], tags: game.tags ?? []) } label: { Label("Tags…", systemImage: "tag") }
        let handMade = collections.collections.filter { !$0.isSmart }
        if !handMade.isEmpty {
            Menu {
                ForEach(handMade) { collection in
                    Button {
                        collections.toggle(game.id, in: collection.id)
                    } label: {
                        if collection.gameIDs.contains(game.id) {
                            Label(collection.name, systemImage: "checkmark")
                        } else {
                            Text(collection.name)
                        }
                    }
                }
            } label: { Label("Collections", systemImage: "folder") }
        }
        Button {
            privacy.setHidden(game.id, !privacy.isHidden(game.id))
        } label: {
            Label(privacy.isHidden(game.id) ? "Unhide" : "Hide", systemImage: privacy.isHidden(game.id) ? "eye" : "eye.slash")
        }
        Button { selecting = true; selection = [game.id] } label: { Label("Select Multiple", systemImage: "checkmark.circle") }
        Button(role: .destructive) { pendingDelete = [game] } label: { Label("Delete", systemImage: "trash") }
    }

    private func deleteNow(_ games: [Game]) {
        Task {
            // 8.14.0: let the confirmation and the card's context menu finish closing before the card goes away.
            try? await Task.sleep(nanoseconds: 450_000_000)
            if let open = detail, games.contains(where: { $0.id == open.id }) { detail = nil }
            for game in games {
                // A hidden game leaves nothing in the play journal.
                if privacy.isHidden(game.id) || hiddenCollectionGames.contains(game.id) { PlayJournal.shared.forget(game.id) }
                await store.delete(game)
                MacroStore.delete(game.id)
                collections.forget(game.id)
                privacy.setHidden(game.id, false)
                LayoutStore.delete(for: game.id)
                ExtrasStore.delete(game.id)
                CoverCache.forget(game)
            }
            selection = []
            selecting = false
            pendingDelete = []
        }
    }

    // 8.20.5: the + menu is still closing when its buttons run; the pickers open a moment later.
    private func afterMenu(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }

    private func importFiles() {
        afterMenu {
            ImportPicker.pickFiles { urls in
                Task { await store.importItems(urls) }
            }
        }
    }

    private func importBulk() {
        afterMenu {
            ImportPicker.pickFolders { urls in
                Task {
                    for parent in urls { await store.importFolderOfGames(parent) }
                }
            }
        }
    }

    private func importFolders() {
        afterMenu {
            ImportPicker.pickFolders { urls in
                Task { await store.importItems(urls) }
            }
        }
    }
}

// MARK: - Collections manager

struct CollectionsManagerView: View {
    @EnvironmentObject private var collections: CollectionStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var renaming: GameCollection?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            NexList {
                Section {
                    HStack {
                        TextField("New collection", text: $newName)
                        Button("Add") {
                            collections.create(name: newName)
                            newName = ""
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    ForEach(collections.collections) { collection in
                        HStack {
                            Circle().fill(collection.color).frame(width: 14, height: 14)
                            Text(collection.name)
                            if collection.isHidden { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(collection.rule ?? "\(collection.gameIDs.count)").foregroundStyle(.secondary).lineLimit(1)
                        }
                        .contextMenu {
                            Button("Rename") { renameText = collection.name; renaming = collection }
                            Menu("Color") {
                                ForEach(0..<GameCollection.palette.count, id: \.self) { index in
                                    Button("Color \(index + 1)") { collections.change(collection.id) { $0.colorIndex = index } }
                                }
                            }
                            Button(collection.isHidden ? "Unhide" : "Hide (Face ID)") {
                                collections.change(collection.id) { $0.isHidden.toggle() }
                            }
                            Button("Delete", role: .destructive) { collections.delete(collection.id) }
                        }
                        .swipeActions {
                            Button(role: .destructive) { collections.delete(collection.id) } label: { Label("Delete", systemImage: "trash") }
                            Button { collections.change(collection.id) { $0.colorIndex += 1 } } label: { Label("Color", systemImage: "paintpalette") }
                                .tint(collection.color)
                        }
                    }
                    .onMove { collections.move(from: $0, to: $1) }
                } footer: {
                    Text("Long-press a collection to rename, recolor, hide or delete it. Drag to reorder. Deleting a collection keeps its games. A collection that fills itself: search in the library, then Save as Collection.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { dismiss() } }
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    if let target = renaming, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                        collections.change(target.id) { $0.name = renameText }
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }
}

// MARK: - Backup opened from Files

/// Picks the game a save backup ZIP (opened from another app) should go into.
struct BackupTargetPicker: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let zip: URL
    @State private var message: String?

    var body: some View {
        NavigationStack {
            NexList {
                Section {
                    ForEach(store.games.filter { $0.engine.isRPGMaker }) { game in
                        Button { restore(into: game) } label: { GameRow(game: game) }
                            .buttonStyle(.plain)
                    }
                } footer: {
                    Text("The saves in \(zip.lastPathComponent) go into the game you pick. Its current saves are backed up first and replaced files are kept as .nex-displaced.bak copies.")
                }
            }
            .navigationTitle("Restore Saves Into")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
            }
            .alert("Saves", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; dismiss() } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func restore(into game: Game) {
        let url = zip
        Task {
            do {
                if game.usesNWMode {
                    let count = try await Task.detached { try SaveArchive.restore(zip: url, into: game) }.value
                    message = "Restored \(count) save file(s) into \(game.name)."
                } else {
                    message = "\(game.name) is not in NW.js mode, so it can't use save files."
                }
            } catch {
                message = "Restore failed: \(error.localizedDescription)"
            }
        }
    }
}

/// 8.1.1: glass behind inactive library chips (active ones are filled with their colour).
private struct ChipGlass: ViewModifier {
    let active: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content
        } else {
            content.nexGlassCapsule(interactive: true)
        }
    }
}

// MARK: - 8.7.2: card to game page

private struct NexZoomSource: ViewModifier {
    let id: UUID
    let space: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.matchedTransitionSource(id: id, in: space) { source in
                source.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }
}

private struct NexZoomDestination: ViewModifier {
    let id: UUID
    let space: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.navigationTransition(.zoom(sourceID: id, in: space))
        }
    }
}

extension View {
    /// The card a game page zooms out of.
    fileprivate func nexZoomSource(_ id: UUID, in space: Namespace.ID) -> some View {
        modifier(NexZoomSource(id: id, space: space))
    }

    /// The game page, zooming out of its card.
    fileprivate func nexZoomDestination(_ id: UUID, in space: Namespace.ID) -> some View {
        modifier(NexZoomDestination(id: id, space: space))
    }
}

/// 9.0.0: one dropped item copied out of its item provider.
enum LibraryDrop {
    static func copy(_ provider: NSItemProvider) async -> URL? {
        let types = provider.registeredTypeIdentifiers
        let type = types.first { UTType($0)?.conforms(to: .directory) == true }
            ?? types.first { UTType($0)?.conforms(to: .data) == true }
            ?? types.first
        guard let type else { return nil }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else {
                    AppLog.log("import: a dropped item could not be read (\(error?.localizedDescription ?? "no file"))")
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: keep(url, suggestedName: suggested))
            }
        }
    }

    /// The file is deleted when the provider's callback returns, so it is copied first.
    private static func keep(_ url: URL, suggestedName: String?) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkImport-drop-\(UUID().uuidString)", isDirectory: true)
        var name = url.lastPathComponent
        if let suggestedName, !suggestedName.isEmpty {
            let ext = url.pathExtension
            name = ext.isEmpty || suggestedName.lowercased().hasSuffix("." + ext.lowercased()) ? suggestedName : suggestedName + "." + ext
        }
        let target = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            AppLog.log("import: copying a dropped item failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }
}
