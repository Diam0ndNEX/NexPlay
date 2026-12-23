import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

// 11.0.0: a full backup in one ZIP: everything NexPlay knows about the games, without the games themselves. Restoring it
// on another device (or after deleting the app) gives every game that is installed there its saves, states, play time,
// rating, tags, notes, cover, controls, macros and collections back. Games are matched by id, else by name and engine.
//
//   nexplay-backup.json   version, date
//   library.json, Collections.json, journal.json, order.json (11.1.0: My Order), settings.plist, hidden.json
//   games/<uuid>/save  states  layout.json  extras.json  macros.json  cover.png

enum TransferError: LocalizedError {
    case notABackup, newer

    var errorDescription: String? {
        switch self {
        case .notABackup: return "This ZIP isn't a NexPlay backup."
        case .newer: return "This backup was made by a newer NexPlay. Update NexPlay first."
        }
    }
}

struct TransferReport {
    var matched = 0
    var missing: [String] = []
    var saves = 0
    var problems: [String] = []

    var text: String {
        var lines = ["\(matched) game\(matched == 1 ? "" : "s") restored, \(saves) save file\(saves == 1 ? "" : "s") put back."]
        if !missing.isEmpty {
            let names = missing.prefix(6).joined(separator: ", ")
            lines.append("Not installed here: \(names)\(missing.count > 6 ? " and \(missing.count - 6) more" : ""). Import them and restore this backup again.")
        }
        lines += problems.prefix(3)
        return lines.joined(separator: "\n\n")
    }
}

enum LibraryTransfer {
    static let version = 1

    private struct Manifest: Codable {
        var version: Int
        var date: Date
        var app: String
    }

    /// Settings that make sense on another device (no bookmarks, pairing state, or things already seen).
    static var settingKeys: [String] {
        let all = SettingsKey.all + SettingsKey.playerKeys + SettingsKey.padLookKeys + SettingsKey.backgroundKeys + SettingsKey.audioKeys
            + SettingsKey.powerKeys + SettingsKey.hudKeys + SettingsKey.controllerKeys + SettingsKey.keyboardKeys
            + SettingsKey.journalKeys + SettingsKey.homeKeys + SettingsKey.libraryViewKeys
            + [SettingsKey.colorProfile, SettingsKey.colorProfileSeed, SettingsKey.trophyDates]
        return all.filter { $0 != SettingsKey.hiddenGames }
    }

    // MARK: Export

    /// Call off the main thread.
    static func export(games: [Game], journal: [PlaySession]) throws -> URL {
        let fm = FileManager.default
        let stamp = Paths.timestamp()
        let root = fm.temporaryDirectory.appendingPathComponent("nexplay-backup-\(stamp)", isDirectory: true)
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        try encoder.encode(Manifest(version: version, date: Date(), app: app)).write(to: root.appendingPathComponent("nexplay-backup.json"))
        try encoder.encode(games).write(to: root.appendingPathComponent("library.json"))
        try encoder.encode(journal).write(to: root.appendingPathComponent("journal.json"))
        copy(Paths.support.appendingPathComponent("Collections.json"), root.appendingPathComponent("Collections.json"))
        let defaults = UserDefaults.standard
        var settings: [String: Any] = [:]
        for key in settingKeys { if let value = defaults.object(forKey: key) { settings[key] = value } }
        let plist = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
        try plist.write(to: root.appendingPathComponent("settings.plist"))
        try encoder.encode(defaults.stringArray(forKey: SettingsKey.hiddenGames) ?? []).write(to: root.appendingPathComponent("hidden.json"))

        try encoder.encode(GameOrder.load()).write(to: root.appendingPathComponent("order.json"))

        for game in games {
            let folder = root.appendingPathComponent("games/\(game.id.uuidString)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if !SaveArchive.files(in: Paths.saveFolder(for: game)).isEmpty {
                copy(Paths.saveFolder(for: game), folder.appendingPathComponent("save"))
            }
            for (from, name) in sideFiles(game.id) { copy(from, folder.appendingPathComponent(name)) }
            copy(Paths.customCoverURL(for: game), folder.appendingPathComponent("cover.png"))
        }
        let zip = fm.temporaryDirectory.appendingPathComponent("NexPlay Backup \(stamp).zip")
        try? fm.removeItem(at: zip)
        try fm.zipItem(at: root, to: zip, shouldKeepParent: false, compressionMethod: .deflate)
        return zip
    }

    private static func sideFiles(_ id: UUID) -> [(URL, String)] {
        [(SaveStateStore.folder(for: id), "states"),
         (LayoutStore.folder.appendingPathComponent("\(id.uuidString).json"), "layout.json"),
         (ExtrasStore.folder.appendingPathComponent("\(id.uuidString).json"), "extras.json"),
         (MacroStore.url(id), "macros.json")]
    }

    private static func copy(_ from: URL, _ to: URL) {
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        do { try FileManager.default.copyItem(at: from, to: to) } catch { AppLog.log("backup: \(from.lastPathComponent): \(error.localizedDescription)") }
    }

    // MARK: Restore

    struct Unpacked {
        let root: URL
        let games: [Game]
        let collections: [GameCollection]
        let journal: [PlaySession]
        let settings: [String: Any]
        let hidden: [String]
        let order: [UUID]
    }

    /// Call off the main thread.
    static func unpack(_ zip: URL) throws -> Unpacked {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nexplay-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try fm.unzipItem(at: zip, to: root)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
                (try? Data(contentsOf: root.appendingPathComponent(name))).flatMap { try? decoder.decode(type, from: $0) }
            }
            guard let manifest = read(Manifest.self, "nexplay-backup.json"), let games = read([Game].self, "library.json") else { throw TransferError.notABackup }
            guard manifest.version <= version else { throw TransferError.newer }
            let plist = (try? Data(contentsOf: root.appendingPathComponent("settings.plist")))
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
            return Unpacked(root: root, games: games, collections: read([GameCollection].self, "Collections.json") ?? [],
                            journal: read([PlaySession].self, "journal.json") ?? [], settings: plist, hidden: read([String].self, "hidden.json") ?? [],
                            order: read([UUID].self, "order.json") ?? [])
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    @MainActor
    static func restore(_ backup: Unpacked, store: LibraryStore, collections: CollectionStore, privacy: PrivacyLock, withSettings: Bool) async -> TransferReport {
        defer { try? FileManager.default.removeItem(at: backup.root) }
        var report = TransferReport()
        // Backup id -> id on this device.
        var here: [UUID: UUID] = [:]
        for old in backup.games {
            guard let game = store.game(id: old.id)
                    ?? store.games.first(where: { $0.engine == old.engine && $0.name.caseInsensitiveCompare(old.name) == .orderedSame }) else {
                report.missing.append(old.name)
                continue
            }
            here[old.id] = game.id
            report.matched += 1
            let folder = backup.root.appendingPathComponent("games/\(old.id.uuidString)", isDirectory: true)
            let result = await Task.detached(priority: .userInitiated) { putBack(folder, into: game) }.value
            report.saves += result.saves
            if let problem = result.problem { report.problems.append("\(game.name): \(problem)") }
            store.takeOver(old, for: game.id)
            CoverCache.forget(game)
        }
        let sessions = backup.journal.map { session -> PlaySession in
            var copy = session
            copy.gameID = here[session.gameID] ?? session.gameID
            return copy
        }
        _ = PlayJournal.shared.merge(sessions)
        collections.merge(backup.collections, ids: here)
        for text in backup.hidden { if let old = UUID(uuidString: text), let id = here[old] { privacy.setHidden(id, true) } }
        // An order made on this device stays.
        let order = backup.order.compactMap { here[$0] }
        if !order.isEmpty, GameOrder.load().isEmpty { GameOrder.save(order) }
        if withSettings {
            let allowed = Set(settingKeys)
            for (key, value) in backup.settings where allowed.contains(key) { UserDefaults.standard.set(value, forKey: key) }
            NexTheme.shared.reload()
        }
        AppLog.log("restore: \(report.text)")
        return report
    }

    /// Saves (the current ones are backed up first), states, layout, extras, macros and cover of one game.
    private static func putBack(_ folder: URL, into game: Game) -> (saves: Int, problem: String?) {
        let fm = FileManager.default
        var count = 0
        var problem: String?
        let saves = folder.appendingPathComponent("save", isDirectory: true)
        if fm.fileExists(atPath: saves.path) {
            do {
                if !SaveArchive.files(in: Paths.saveFolder(for: game)).isEmpty { _ = try SaveArchive.backUp(game, label: "before-restore-\(Paths.timestamp())") }
                count = try SaveArchive.importSaves(from: [saves], into: game)
            } catch { problem = error.localizedDescription }
        }
        // States are merged, nothing here is lost.
        let states = folder.appendingPathComponent("states", isDirectory: true)
        if let data = try? Data(contentsOf: states.appendingPathComponent("states.json")),
           let items = try? JSONDecoder().decode([SaveStateInfo].self, from: data) {
            var list = SaveStateStore.list(for: game.id)
            let target = SaveStateStore.folder(for: game.id)
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            for item in items where !list.contains(where: { $0.id == item.id }) {
                // One quick state per game: the newer one stays.
                if item.kind == .quick, let mine = list.first(where: { $0.kind == .quick }) {
                    if mine.date >= item.date { continue }
                    list.removeAll { $0.id == mine.id }
                }
                let name = item.id.uuidString
                guard (try? fm.copyItem(at: states.appendingPathComponent(name + ".json"), to: target.appendingPathComponent(name + ".json"))) != nil else { continue }
                try? fm.copyItem(at: states.appendingPathComponent(name + ".jpg"), to: target.appendingPathComponent(name + ".jpg"))
                list.append(item)
            }
            SaveStateStore.replaceList(list, gameID: game.id)
            let options = target.appendingPathComponent("options.json")
            if !fm.fileExists(atPath: options.path) { try? fm.copyItem(at: states.appendingPathComponent("options.json"), to: options) }
        }
        var files = sideFiles(game.id).filter { $0.1 != "states" }
        files.append((Paths.customCoverURL(for: game), "cover.png"))
        for (target, name) in files {
            let from = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: from) else { continue }
            try? data.write(to: target, options: .atomic)
        }
        return (count, problem)
    }
}

extension LibraryStore {
    /// What the player recorded about a game, from a backup. Fills gaps and never lowers play time.
    func takeOver(_ old: Game, for id: UUID) {
        mutate(id, journal: false) { game in
            game.playSeconds = max(game.playSeconds, old.playSeconds)
            game.playCount = max(game.playCount, old.playCount)
            if let last = old.lastPlayed { game.lastPlayed = max(game.lastPlayed ?? last, last) }
            game.isFavorite = game.isFavorite || old.isFavorite
            game.rating = game.rating ?? old.rating
            game.status = game.status ?? old.status
            game.completedAt = game.completedAt ?? old.completedAt
            game.tags = GameTags.clean((game.tags ?? []) + (old.tags ?? []))
            game.notes = game.notes ?? old.notes
            game.todo = game.todo ?? old.todo
            game.colorTag = game.colorTag ?? old.colorTag
            game.developer = game.developer ?? old.developer
            game.version = game.version ?? old.version
            game.compatibility = game.compatibility ?? old.compatibility
            game.controlsStyle = game.controlsStyle ?? old.controlsStyle
            game.mouseMode = game.mouseMode ?? old.mouseMode
        }
    }
}

extension CollectionStore {
    /// Collections from a backup: same name = joined, else added. `ids` maps the backup's game ids to this device's.
    func merge(_ other: [GameCollection], ids: [UUID: UUID]) {
        for old in other {
            let games = old.gameIDs.compactMap { ids[$0] }
            if let mine = collections.first(where: { $0.name.caseInsensitiveCompare(old.name) == .orderedSame }) {
                add(games, to: mine.id)
                if old.isHidden { change(mine.id) { $0.isHidden = true } }
            } else if let rule = old.rule, !rule.isEmpty {
                createSmart(name: old.name, rule: rule)
                if let made = collections.last { change(made.id) { $0.isHidden = old.isHidden; $0.colorIndex = old.colorIndex } }
            } else {
                create(name: old.name)
                if let made = collections.last { change(made.id) { $0.gameIDs = games; $0.isHidden = old.isHidden; $0.colorIndex = old.colorIndex } }
            }
        }
    }
}

/// Settings › Import & Backup › Full Backup.
struct TransferSection: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var collections: CollectionStore
    @EnvironmentObject private var privacy: PrivacyLock
    @State private var working = false
    @State private var share: ShareItem?
    @State private var message: String?
    @State private var withSettings = true

    var body: some View {
        Section {
            Button { export() } label: { Label("Make a Full Backup…", systemImage: "archivebox.fill") }
                .disabled(working || store.games.isEmpty)
            Button { restore() } label: { Label("Restore a Full Backup…", systemImage: "arrow.down.doc.fill") }
                .disabled(working)
            Toggle("Restore Settings Too", isOn: $withSettings)
            if working { HStack(spacing: 10) { ProgressView(); Text("Working…").foregroundStyle(NexColor.textSoft) } }
        } header: {
            SettingsHeader(title: "Full Backup", symbol: "archivebox.fill", color: .indigo)
        } footer: {
            Text("One ZIP with saves, save states, play time, journal, ratings, tags, notes, covers, touch layouts, macros, collections and settings. The games themselves aren't in it: import them first, then restore. It includes the names of hidden games, so keep the file somewhere private.")
        }
        .sheet(item: $share) { item in ActivityView(items: [item.url]) }
        .alert("Full Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func export() {
        let games = store.games
        let journal = PlayJournal.shared.sessions
        working = true
        Task { @MainActor in
            do {
                let url = try await Task.detached(priority: .userInitiated) { try LibraryTransfer.export(games: games, journal: journal) }.value
                share = ShareItem(url: url)
            } catch { message = error.localizedDescription }
            working = false
        }
    }

    private func restore() {
        ImportPicker.pickCopy(types: [.zip]) { urls in
            guard let url = urls.first else { return }
            working = true
            Task { @MainActor in
                do {
                    let backup = try await Task.detached(priority: .userInitiated) { try LibraryTransfer.unpack(url) }.value
                    let report = await LibraryTransfer.restore(backup, store: store, collections: collections, privacy: privacy, withSettings: withSettings)
                    message = report.text
                } catch { message = error.localizedDescription }
                working = false
            }
        }
    }
}
