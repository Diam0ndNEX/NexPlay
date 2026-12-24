import Foundation
import SwiftUI

// 9.11.0: keeps saves in step between devices (iPhone and iPad) through a folder the person picks in Files,
// for example one in iCloud Drive. No iCloud entitlement is needed: NexPlay keeps a security-scoped bookmark.
//
// Layout: <folder>/NexPlay Sync/<Game Name> [<engine>]/saves/... (the game's save folder, RPG Maker NW.js mode)
//                                                     /states/... (NexPlay's save states, every engine)
// Games are matched by name and engine, because the same game has a different id on each device.
// Save files: the newer copy wins; local saves are backed up (an automatic backup) before anything is replaced.
// States: both lists are merged (nothing is lost), then quick/auto states are trimmed as usual.

extension SettingsKey {
    static let syncFolderBookmark = "syncFolderBookmark"
    static let syncAuto = "syncAuto"
    static let syncLast = "syncLast"
    static let syncKeys: [String] = [syncFolderBookmark, syncAuto, syncLast]
}

enum SyncFolder {
    struct Report {
        var games = 0
        var sent = 0
        var received = 0
        var problems: [String] = []

        var summary: String {
            if games == 0 { return "No games with saves or states to sync." }
            var text = "\(games) game\(games == 1 ? "" : "s") checked: \(sent) file\(sent == 1 ? "" : "s") sent, \(received) received."
            if !problems.isEmpty { text += " " + problems.prefix(3).joined(separator: " ") }
            return text
        }
    }

    enum SyncError: LocalizedError {
        case noFolder
        case noAccess

        var errorDescription: String? {
            switch self {
            case .noFolder: return "Pick a sync folder first."
            case .noAccess: return "NexPlay can't open the sync folder any more. Pick it again."
            }
        }
    }

    private static let queue = DispatchQueue(label: "nexplay.sync")

    static var isSet: Bool { UserDefaults.standard.data(forKey: SettingsKey.syncFolderBookmark) != nil }
    static var autoSync: Bool { isSet && UserDefaults.standard.bool(forKey: SettingsKey.syncAuto) }

    /// Remembers a folder picked in Files (called with access already started by the picker).
    static func choose(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: SettingsKey.syncFolderBookmark)
        AppLog.log("sync: folder set to \(url.lastPathComponent)")
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: SettingsKey.syncFolderBookmark)
        AppLog.log("sync: folder removed")
    }

    /// The folder's name for the settings row.
    static var folderName: String? {
        guard let data = UserDefaults.standard.data(forKey: SettingsKey.syncFolderBookmark) else { return nil }
        var stale = false
        return (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))?.lastPathComponent
    }

    /// Syncs the given games off the main thread.
    static func sync(_ games: [Game], completion: @escaping (Result<Report, Error>) -> Void) {
        queue.async {
            let result = Result { try syncNow(games) }
            if case .success(let report) = result {
                UserDefaults.standard.set(Date(), forKey: SettingsKey.syncLast)
                AppLog.log("sync: \(report.summary)")
            } else if case .failure(let error) = result {
                AppLog.log("sync failed: \(error.localizedDescription)")
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// For automatic syncs (leaving a game, opening NexPlay): only when switched on, result only logged.
    static func autoSync(_ games: [Game]) {
        guard autoSync, !games.isEmpty else { return }
        sync(games) { _ in }
    }

    private static func syncNow(_ games: [Game]) throws -> Report {
        guard let data = UserDefaults.standard.data(forKey: SettingsKey.syncFolderBookmark) else { throw SyncError.noFolder }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            throw SyncError.noAccess
        }
        let started = folder.startAccessingSecurityScopedResource()
        defer { if started { folder.stopAccessingSecurityScopedResource() } }
        if stale, let fresh = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: SettingsKey.syncFolderBookmark)
        }
        var report = Report()
        var failure: Error?
        // Coordinated, so iCloud Drive downloads and uploads the files it holds.
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: nil) { root in
            let base = root.appendingPathComponent("NexPlay Sync", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            } catch {
                failure = error
                return
            }
            for game in games {
                syncGame(game, base: base, report: &report)
            }
        }
        if let failure { throw failure }
        return report
    }

    static func folderName(for game: Game) -> String {
        Paths.safeName(game.name) + " [" + game.engine.badge + "]"
    }

    private static func syncGame(_ game: Game, base: URL, report: inout Report) {
        let fm = FileManager.default
        let remote = base.appendingPathComponent(folderName(for: game), isDirectory: true)
        let saves = Paths.saveFolder(for: game)
        let states = SaveStateStore.folder(for: game.id)
        let hasLocal = !SaveArchive.files(in: saves).isEmpty || !SaveStateStore.list(for: game.id).isEmpty
        guard hasLocal || fm.fileExists(atPath: remote.path) else { return }
        report.games += 1
        do {
            try fm.createDirectory(at: remote, withIntermediateDirectories: true)
            if game.usesNWMode {
                try syncSaves(game, local: saves, remote: remote.appendingPathComponent("saves", isDirectory: true), report: &report)
            }
            try syncStates(game, local: states, remote: remote.appendingPathComponent("states", isDirectory: true), report: &report)
        } catch {
            report.problems.append("\(game.name): \(error.localizedDescription).")
        }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Copies a file and keeps its date, so the next sync sees both copies as equal.
    private static func copy(_ source: URL, to target: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = target.deletingLastPathComponent().appendingPathComponent("." + target.lastPathComponent + ".nexsync")
        try? fm.removeItem(at: part)
        try fm.copyItem(at: source, to: part)
        try? fm.setAttributes([.modificationDate: modified(source)], ofItemAtPath: part.path)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: part)
        } else {
            try fm.moveItem(at: part, to: target)
        }
    }

    private static func syncSaves(_ game: Game, local: URL, remote: URL, report: inout Report) throws {
        let mine = Dictionary(SaveArchive.files(in: local).filter { !$0.relative.hasSuffix(SaveArchive.displacedSuffix) }
            .map { ($0.relative, $0.url) }, uniquingKeysWith: { first, _ in first })
        let theirs = Dictionary(SaveArchive.files(in: remote).filter { !$0.relative.hasPrefix(".") }
            .map { ($0.relative, $0.url) }, uniquingKeysWith: { first, _ in first })
        var incoming: [(URL, URL)] = []
        for (name, url) in mine {
            if let other = theirs[name] {
                let a = modified(url), b = modified(other)
                if a.timeIntervalSince(b) > 1 {
                    try copy(url, to: other)
                    report.sent += 1
                } else if b.timeIntervalSince(a) > 1 {
                    incoming.append((other, url))
                }
            } else {
                try copy(url, to: remote.appendingPathComponent(name))
                report.sent += 1
            }
        }
        for (name, url) in theirs where mine[name] == nil {
            incoming.append((url, local.appendingPathComponent(name)))
        }
        guard !incoming.isEmpty else { return }
        // Never lose a save: what is here now goes into an automatic backup first.
        if !mine.isEmpty {
            try SaveArchive.backUp(game, label: Paths.timestamp())
            AutoBackup.prune(game)
        }
        for (source, target) in incoming {
            try copy(source, to: target)
            report.received += 1
        }
        AppLog.log("sync: \(game.name): \(incoming.count) save file(s) received (backup kept)")
    }

    private static func readList(_ folder: URL) -> [SaveStateInfo] {
        let url = folder.appendingPathComponent("states.json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SaveStateInfo].self, from: data)) ?? []
    }

    private static func syncStates(_ game: Game, local: URL, remote: URL, report: inout Report) throws {
        let fm = FileManager.default
        let mine = SaveStateStore.list(for: game.id)
        let theirs = readList(remote)
        guard !mine.isEmpty || !theirs.isEmpty else { return }
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try fm.createDirectory(at: remote, withIntermediateDirectories: true)
        let mineIDs = Set(mine.map { $0.id })
        let theirIDs = Set(theirs.map { $0.id })
        func files(_ info: SaveStateInfo) -> [String] { [info.id.uuidString + ".json", info.id.uuidString + ".jpg"] }
        for info in mine where !theirIDs.contains(info.id) {
            for name in files(info) where fm.fileExists(atPath: local.appendingPathComponent(name).path) {
                try copy(local.appendingPathComponent(name), to: remote.appendingPathComponent(name))
            }
            report.sent += 1
        }
        var received: [SaveStateInfo] = []
        for info in theirs where !mineIDs.contains(info.id) {
            guard fm.fileExists(atPath: remote.appendingPathComponent(info.id.uuidString + ".json").path) else { continue }
            for name in files(info) where fm.fileExists(atPath: remote.appendingPathComponent(name).path) {
                try copy(remote.appendingPathComponent(name), to: local.appendingPathComponent(name))
            }
            received.append(info)
            report.received += 1
        }
        // Merge, newest first, then trim like SaveStateStore: one quick state, the last autoKeep auto states.
        var merged = (mine + received).sorted { $0.date > $1.date }
        var seenQuick = false
        var autos = 0
        var dropped: [SaveStateInfo] = []
        merged = merged.filter { info in
            switch info.kind {
            case .quick:
                if seenQuick { dropped.append(info); return false }
                seenQuick = true
            case .auto:
                autos += 1
                if autos > SaveStateStore.autoKeep { dropped.append(info); return false }
            case .manual:
                break
            }
            return true
        }
        for info in dropped {
            for name in files(info) {
                try? fm.removeItem(at: local.appendingPathComponent(name))
                try? fm.removeItem(at: remote.appendingPathComponent(name))
            }
        }
        if !received.isEmpty || !dropped.isEmpty || merged.count != mine.count {
            SaveStateStore.replaceList(merged, gameID: game.id)
        }
        // The shared list: what both devices now have.
        if let data = try? Data(contentsOf: local.appendingPathComponent("states.json")) {
            try data.write(to: remote.appendingPathComponent("states.json"), options: .atomic)
        }
    }
}

/// Settings › Import & Backup › Sync Between Devices.
struct SyncSettingsSection: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage(SettingsKey.syncAuto) private var auto = true
    @State private var folder = SyncFolder.folderName
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Section {
            if let name = folder {
                HStack {
                    Label(name, systemImage: "folder.fill")
                    Spacer()
                    Button("Change") { pick() }
                }
                Toggle(isOn: $auto) {
                    SettingLabel("Sync Automatically", "When you leave a game and when NexPlay opens.")
                }
                Button {
                    syncNow()
                } label: {
                    HStack {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        if working { Spacer(); ProgressView() }
                    }
                }
                .disabled(working)
                if let last = UserDefaults.standard.object(forKey: SettingsKey.syncLast) as? Date {
                    Text("Last sync: \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Stop Syncing", role: .destructive) {
                    SyncFolder.forget()
                    folder = nil
                }
            } else {
                Button {
                    pick()
                } label: {
                    Label("Choose a Sync Folder…", systemImage: "folder.badge.plus")
                }
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            SettingsHeader(title: "Sync Between Devices", symbol: "arrow.triangle.2.circlepath", color: .teal)
        } footer: {
            Text("Pick the same folder on your iPhone and your iPad, for example one in iCloud Drive. Save files (RPG Maker) and NexPlay's save states are kept in step for games with the same name. The newer save file wins; the saves on this device are backed up before anything is replaced. Games themselves are not copied.")
        }
    }

    private func pick() {
        ImportPicker.pickFolders { urls in
            guard let url = urls.first else { return }
            do {
                try SyncFolder.choose(url)
                folder = SyncFolder.folderName
                message = nil
                syncNow()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func syncNow() {
        working = true
        SyncFolder.sync(store.games) { result in
            working = false
            switch result {
            case .success(let report): message = report.summary
            case .failure(let error): message = error.localizedDescription
            }
        }
    }
}
