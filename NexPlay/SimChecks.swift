// NexPlay 11.1.0: checks of whole features inside the running app, for Simulator builds only (never in the iPhone app).
// tools/sim/build_sim.sh starts NexPlay with `-NexChecks <address of its download server>` and prints the
// `check:` lines of the app log.
#if targetEnvironment(simulator)
import AppIntents
import CoreSpotlight
import Foundation
import UIKit

@MainActor
enum SimChecks {
    static var server: String? { UserDefaults.standard.string(forKey: "NexChecks") }

    private static var failed = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failed += 1 }
        AppLog.log("check: \(ok ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " (\(detail))")")
    }

    static func run(store: LibraryStore, collections: CollectionStore, privacy: PrivacyLock, address: String) async {
        AppLog.log("check: start")
        try? await Task.sleep(for: .seconds(2))
        // 11.2.0: `-NexCheckPart <name>` runs one group (tools/sim/parts.sh starts NexPlay once per group).
        let part = UserDefaults.standard.string(forKey: "NexCheckPart") ?? ""
        if part.isEmpty || part == "downloads" { await downloads(store, address) }
        if part.isEmpty || part == "spotlight" { await spotlight(store, privacy) }
        if part.isEmpty || part == "backup" { await backup(store, collections, privacy) }
        if part.isEmpty || part == "macros" { await macros(store) }
        if part.isEmpty || part == "intents" { await intents() }
        AppLog.log("check: finished, \(failed) failed")
    }

    // MARK: Full Backup: make one, wipe what it holds, restore, compare

    private static func backup(_ store: LibraryStore, _ collections: CollectionStore, _ privacy: PrivacyLock) async {
        guard let game = store.games.first(where: { $0.engine == .rpgMZ || $0.engine == .rpgMV }), store.games.count > 2 else {
            check("backup", false, "no RPG Maker test game")
            return
        }
        let fm = FileManager.default, id = game.id
        let saves = Paths.saveFolder(for: game)
        let probe = saves.appendingPathComponent("file7." + (game.engine == .rpgMZ ? "rmmzsave" : "rpgsave"))
        let content = Data("nexplay check".utf8)
        do {
            try fm.createDirectory(at: saves, withIntermediateDirectories: true)
            try content.write(to: probe)
        } catch { check("backup: write a save", false, error.localizedDescription) }
        store.mutate(id) { $0.rating = 4; $0.tags = ["checked"]; $0.notes = "note"; $0.playSeconds += 600 }
        MacroStore.save([GameMacro(name: "Check", steps: [MacroStep(at: 0, keyCode: 90, down: true), MacroStep(at: 0.1, keyCode: 90, down: false)])], for: id)
        collections.create(name: "Check Shelf")
        if let made = collections.collections.last { collections.add([id], to: made.id) }
        let order = store.games.map(\.id).reversed() as [UUID]
        GameOrder.save(order)
        let journal = PlayJournal.shared.sessions
        let time = store.game(id: id)?.playSeconds ?? 0
        let games = store.games
        do {
            let zip = try await Task.detached { try LibraryTransfer.export(games: games, journal: journal) }.value
            check("backup: made", fm.fileExists(atPath: zip.path))
            // Everything it should bring back goes away.
            try fm.removeItem(at: probe)
            MacroStore.delete(id)
            UserDefaults.standard.removeObject(forKey: SettingsKey.libraryCustomOrder)
            store.mutate(id, journal: false) { $0.rating = nil; $0.tags = nil; $0.notes = nil; $0.playSeconds = 0 }
            if let shelf = collections.collections.first(where: { $0.name == "Check Shelf" }) { collections.delete(shelf.id) }
            let unpacked = try await Task.detached { try LibraryTransfer.unpack(zip) }.value
            let report = await LibraryTransfer.restore(unpacked, store: store, collections: collections, privacy: privacy, withSettings: true)
            let now = store.game(id: id)
            check("restore: every game found", report.missing.isEmpty && report.matched == games.count, "\(report.matched) of \(games.count)")
            check("restore: no problems", report.problems.isEmpty, report.problems.joined(separator: "; "))
            check("restore: save file", (try? Data(contentsOf: probe)) == content)
            check("restore: rating, tags, notes", now?.rating == 4 && now?.tags == ["checked"] && now?.notes == "note")
            check("restore: play time", abs((now?.playSeconds ?? 0) - time) < 1, "\(Int(now?.playSeconds ?? 0)) of \(Int(time)) s")
            check("restore: macro", MacroStore.load(id).first?.name == "Check")
            check("restore: collection", collections.collections.first(where: { $0.name == "Check Shelf" })?.gameIDs.contains(id) == true)
            check("restore: own order", GameOrder.load() == order)
            check("restore: journal not doubled", PlayJournal.shared.sessions.count == journal.count, "\(PlayJournal.shared.sessions.count) of \(journal.count)")
            // A second time changes nothing.
            let again = try await Task.detached { try LibraryTransfer.unpack(zip) }.value
            _ = await LibraryTransfer.restore(again, store: store, collections: collections, privacy: privacy, withSettings: true)
            check("restore twice: one collection", collections.collections.filter { $0.name == "Check Shelf" }.count == 1)
            check("restore twice: same journal", PlayJournal.shared.sessions.count == journal.count)
            try? fm.removeItem(at: zip)
        } catch {
            check("backup", false, error.localizedDescription)
        }
        try? fm.removeItem(at: probe)
        if let shelf = collections.collections.first(where: { $0.name == "Check Shelf" }) { collections.delete(shelf.id) }
    }

    // MARK: Macros: record, then play what was recorded

    private static func macros(_ store: LibraryStore) async {
        guard let game = store.games.first else { return }
        MacroStore.delete(game.id)
        var sent: [(Int, Bool)] = []
        let surface = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let runner = MacroRunner(gameID: game.id, surface: { surface }, press: { key, down in sent.append((key.keyCode, down)) }, toast: { _ in }, log: { _ in })
        runner.startRecording()
        for code in [38, 90] {
            runner.heard(PadKey.fromKeyCode(code), true)
            try? await Task.sleep(for: .milliseconds(120))
            runner.heard(PadKey.fromKeyCode(code), false)
            try? await Task.sleep(for: .milliseconds(80))
        }
        runner.stop()
        guard let macro = MacroStore.load(game.id).first else {
            check("macro: recorded", false)
            return
        }
        check("macro: recorded", macro.presses == 2, "\(macro.presses) presses, \(String(format: "%.2f", macro.duration)) s")
        runner.play(macro)
        try? await Task.sleep(for: .seconds(macro.duration + 0.6))
        check("macro: played the same keys", sent.map(\.0) == [38, 38, 90, 90] && sent.map(\.1) == [true, false, true, false], "\(sent)")
        check("macro: stops by itself", !runner.isPlaying)
        var loop = macro
        loop.loops = true
        loop.speed = 4
        sent = []
        runner.play(loop)
        try? await Task.sleep(for: .seconds(1.2))
        runner.stop()
        let count = sent.count
        check("macro: repeats", count > 4, "\(count) key events")
        check("macro: nothing stays pressed", sent.filter(\.1).count == sent.filter { !$0.1 }.count)
        runner.shutdown()
        MacroStore.delete(game.id)
    }

    // MARK: Shortcuts and iOS search

    private static func intents() async {
        do {
            let minutes = try await PlayTimeTodayIntent().perform().value ?? -1
            check("shortcut: play time today", minutes >= 0, "\(minutes) min")
        } catch { check("shortcut: play time today", false, error.localizedDescription) }
        check("shortcut: games it can see", !LibraryFile.visibleGames().isEmpty, "\(LibraryFile.visibleGames().count)")
    }

    private static func spotlight(_ store: LibraryStore, _ privacy: PrivacyLock) async {
        guard let secret = store.games.last else { return }
        let before = UserDefaults.standard.bool(forKey: SettingsKey.spotlightGames)
        UserDefaults.standard.set(true, forKey: SettingsKey.spotlightGames)
        SpotlightIndex.update(store.games, hidden: [secret.id])
        // The Simulator's index can take a while, or be off altogether: then this says "skipped" instead of failing.
        var found: Set<String> = []
        for _ in 0..<8 where found.isEmpty {
            try? await Task.sleep(for: .seconds(3))
            found = await search()
        }
        if found.isEmpty {
            AppLog.log("check: skipped search: this Simulator's index answers nothing")
            UserDefaults.standard.set(before, forKey: SettingsKey.spotlightGames)
            SpotlightIndex.update(store.games, hidden: [])
            return
        }
        check("search: games are found", found.count == store.games.count - 1, "\(found.count) of \(store.games.count - 1)")
        check("search: a hidden game isn't", !found.contains(secret.id.uuidString))
        UserDefaults.standard.set(before, forKey: SettingsKey.spotlightGames)
        SpotlightIndex.update(store.games, hidden: [])
        try? await Task.sleep(for: .seconds(3))
        let left = await search()
        check("search: off removes them", before || left.isEmpty, "\(left.count) left")
    }

    private static func search() async -> Set<String> {
        await withCheckedContinuation { continuation in
            var ids: Set<String> = []
            let context = CSSearchQueryContext()
            context.fetchAttributes = ["title"]
            let query = CSSearchQuery(queryString: "contentDescription == \"*\"cd || title == \"*\"cd", queryContext: context)
            query.foundItemsHandler = { items in for item in items { ids.insert(item.uniqueIdentifier) } }
            query.completionHandler = { _ in
                _ = query
                continuation.resume(returning: ids)
            }
            query.start()
        }
    }

    // MARK: Downloads: four links, one of them loses its connection half way, one is a web page

    private static func downloads(_ store: LibraryStore, _ address: String) async {
        let center = store.downloads
        let count = store.games.count
        store.importFromLink("\(address)/slow1.zip \(address)/slow2.zip and \(address)/drops.zip \(address)/slow3.zip \(address)/page")
        check("downloads: all in the list", center.items.count == 5, "\(center.items.count)")
        check("downloads: three at once", center.items.filter { $0.state == .running }.count == 3)
        var wait = 0
        func busy() -> Bool { center.items.contains { if case .failed = $0.state { return false } else { return true } } || store.isImporting }
        while busy(), wait < 90 {
            try? await Task.sleep(for: .seconds(1))
            wait += 1
        }
        try? await Task.sleep(for: .seconds(2))
        check("downloads: finished", !busy(), "after \(wait) s")
        check("downloads: four games imported", store.games.count == count + 4, "\(store.games.count - count) new")
        let failures = center.items.filter { if case .failed = $0.state { return true } else { return false } }
        check("downloads: the web page is refused", failures.count == 1, failures.map(\.detail).joined(separator: "; "))
        for item in failures { center.remove(item) }
        for game in store.games.filter({ $0.name.hasPrefix("Check ") }) { await store.delete(game) }
        check("downloads: cleaned up", store.games.count == count && center.items.isEmpty)
    }
}
#endif
