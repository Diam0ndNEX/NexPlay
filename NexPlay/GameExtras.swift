import Foundation
import UIKit
import ZIPFoundation

// Save profiles, mods, RPG Maker image decryption, game art and the media index behind the game page.
// Feature ideas (profiles, media browser, per-game and global mods) come from RPGPlayer screenshots; RPG Maker
// MV/MZ asset decryption follows the public format (16-byte "RPGMV" header, first 16 bytes XORed with the
// System.json encryptionKey) that open tools such as Petschko's RPG-Maker-MV-Decrypter document. Code is NexPlay's own.

// MARK: - RPG Maker MV/MZ encrypted assets

enum RPGMakerCrypto {
    /// The 16-byte key from data/System.json ("encryptionKey", 32 hex characters), or nil.
    static func key(for game: Game) -> [UInt8]? {
        guard game.engine.isRPGMaker else { return nil }
        let url = Paths.entryDirectory(for: game).appendingPathComponent("data/System.json")
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hex = object["encryptionKey"] as? String else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes.count >= 16 ? Array(bytes.prefix(16)) : nil
    }

    static func isEncrypted(_ url: URL) -> Bool {
        ["rpgmvp", "png_", "rpgmvo", "ogg_", "rpgmvm", "m4a_"].contains(url.pathExtension.lowercased())
    }

    /// The plain file bytes of an encrypted asset (header removed, first 16 bytes restored).
    static func decrypt(_ data: Data, key: [UInt8]) -> Data? {
        guard data.count > 32, key.count >= 16 else { return nil }
        var body = [UInt8](data.dropFirst(16))
        for i in 0..<16 { body[i] ^= key[i] }
        return Data(body)
    }

    /// An image from a plain or encrypted file.
    static func image(at url: URL, key: [UInt8]?) -> UIImage? {
        if isEncrypted(url) {
            guard let key, let raw = try? Data(contentsOf: url), let plain = decrypt(raw, key: key) else { return nil }
            return UIImage(data: plain)
        }
        return UIImage(contentsOfFile: url.path)
    }
}

// MARK: - Game art

enum GameArt {
    /// The big picture for the game page: the custom cover, else RPG Maker's title screen, else the icon,
    /// else an image a web game ships (Godot's <name>.icon.png / .apple-touch-icon.png, favicon.png).
    static func hero(for game: Game) -> UIImage? {
        let custom = Paths.customCoverURL(for: game)
        if let image = UIImage(contentsOfFile: custom.path) { return image }
        if game.engine.isRPGMaker, let title = titleScreen(for: game) { return title }
        if let url = Paths.coverURL(for: game), let image = UIImage(contentsOfFile: url.path) { return image }
        if game.engine == .renpy {
            // Ren'Py's main menu background, else its window icon.
            let gui = Paths.entryDirectory(for: game).appendingPathComponent("game/gui")
            for name in ["main_menu.png", "main_menu.jpg", "main_menu.webp", "game_menu.png", "window_icon.png"] {
                if let image = UIImage(contentsOfFile: gui.appendingPathComponent(name).path) { return image }
            }
        }
        let dir = Paths.entryDirectory(for: game)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let preferred = names.first { $0.lowercased().hasSuffix(".apple-touch-icon.png") }
            ?? names.first { $0.lowercased().hasSuffix(".icon.png") }
            ?? names.first { ["favicon.png", "icon.png", "cover.png", "cover.jpg", "title.png"].contains($0.lowercased()) }
        if let preferred, let image = UIImage(contentsOfFile: dir.appendingPathComponent(preferred).path) { return image }
        // 12.4.0: the program's own icon (tiny ones look worse than the placeholder).
        if let program = WindowsGameFiles.program(for: game),
           let data = WindowsIcon.ico(of: Paths.folder(for: game).appendingPathComponent(program)), let image = UIImage(data: data),
           min(image.size.width, image.size.height) >= 48 { return image }
        return nil
    }

    /// img/titles1/<title1Name> from data/System.json, plain or encrypted.
    static func titleScreen(for game: Game) -> UIImage? {
        let dir = Paths.entryDirectory(for: game)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("data/System.json")),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = object["title1Name"] as? String, !name.isEmpty else { return nil }
        let key = RPGMakerCrypto.key(for: game)
        for ext in ["png", "rpgmvp", "png_"] {
            let url = dir.appendingPathComponent("img/titles1/\(name).\(ext)")
            if FileManager.default.fileExists(atPath: url.path), let image = RPGMakerCrypto.image(at: url, key: key) {
                return image
            }
        }
        return nil
    }
}

// MARK: - Media index (the Gallery's Media Browser)

enum MediaKind: String, CaseIterable, Identifiable {
    case pictures, portraits, titles, backgrounds, characters, videos, screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pictures: return "Pictures"
        case .portraits: return "Portraits"
        case .titles: return "Titles"
        case .backgrounds: return "Backgrounds"
        case .characters: return "Battlers"
        case .videos: return "Videos"
        case .screenshots: return "Screenshots"
        }
    }

    var symbol: String {
        switch self {
        case .pictures: return "photo"
        case .portraits: return "person.crop.square"
        case .titles: return "textformat.size"
        case .backgrounds: return "mountain.2"
        case .characters: return "figure.stand"
        case .videos: return "film"
        case .screenshots: return "camera.viewfinder"
        }
    }

    var isVideo: Bool { self == .videos }
}

struct MediaItem: Identifiable, Hashable {
    let url: URL
    let kind: MediaKind
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isEncrypted: Bool { RPGMakerCrypto.isEncrypted(url) }
}

enum MediaIndex {
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "rpgmvp", "png_"]
    private static let videoExtensions: Set<String> = ["webm", "mp4", "m4v", "mov", "ogv"]

    /// Every picture and video in the game, grouped by kind. RPG Maker folders map to their own tabs; other
    /// games put every image in Pictures. Screenshots from the player come from the game's gallery folder.
    static func scan(_ game: Game) -> [MediaKind: [MediaItem]] {
        var result: [MediaKind: [MediaItem]] = [:]
        func add(_ url: URL, _ kind: MediaKind) { result[kind, default: []].append(MediaItem(url: url, kind: kind)) }

        let root = Paths.folder(for: game)
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var seen = 0
            for case let url as URL in walker {
                seen += 1
                if seen > 60000 { break }
                let ext = url.pathExtension.lowercased()
                let path = url.path.lowercased()
                if videoExtensions.contains(ext) {
                    add(url, .videos)
                    continue
                }
                guard imageExtensions.contains(ext) else { continue }
                if path.contains("/img/") {
                    if path.contains("/img/pictures/") { add(url, .pictures) }
                    else if path.contains("/img/faces/") { add(url, .portraits) }
                    else if path.contains("/img/titles1/") || path.contains("/img/titles2/") { add(url, .titles) }
                    else if path.contains("/img/parallaxes/") || path.contains("/img/battlebacks") { add(url, .backgrounds) }
                    else if path.contains("/img/sv_actors/") || path.contains("/img/enemies/") || path.contains("/img/sv_enemies/") {
                        add(url, .characters)
                    }
                } else if game.engine == .renpy {
                    // Ren'Py: the menu art goes to Titles, everything else to Pictures; placeholders are skipped.
                    if path.contains("/_placeholders/") { continue }
                    if path.contains("/game/gui/") { add(url, .titles) } else { add(url, .pictures) }
                } else if !game.engine.isRPGMaker, !path.contains("/node_modules/") {
                    add(url, .pictures)
                }
            }
        }
        result[.screenshots] = Gallery.shots(for: game).map { MediaItem(url: $0.url, kind: .screenshots) }
        for (kind, items) in result {
            result[kind] = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        if let shots = result[.screenshots] {
            result[.screenshots] = shots.sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
        }
        return result
    }

    /// A PNG copy of an item in the temp folder (decrypted when needed), for sharing.
    static func exportable(_ item: MediaItem, key: [UInt8]?) -> URL? {
        guard item.isEncrypted else { return item.url }
        guard let image = RPGMakerCrypto.image(at: item.url, key: key), let data = image.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(item.name + ".png")
        try? data.write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Save profiles

/// A named set of save files. The active profile's files live in the game's save/ folder (where the game reads
/// them); the others wait in Profiles/<game-uuid>/<profile-uuid>/. Switching backs up first and copies before
/// it deletes, so no save is lost.
struct SaveProfile: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var created: Date = Date()
}

struct ProfileSummary: Identifiable, Hashable {
    let profile: SaveProfile
    let isActive: Bool
    let count: Int
    let newest: Date?
    var id: UUID { profile.id }
}

enum SaveProfiles {
    static let root: URL = {
        let dir = Paths.support.appendingPathComponent("Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The profiles of a game; a game that never used profiles has one, "Profile 1".
    static func list(_ game: Game) -> [SaveProfile] {
        if let profiles = game.profiles, !profiles.isEmpty { return profiles }
        return [SaveProfile(id: game.activeProfile ?? defaultID(game), name: "Profile 1", created: game.addedAt)]
    }

    static func active(_ game: Game) -> SaveProfile {
        let all = list(game)
        return all.first { $0.id == game.activeProfile } ?? all[0]
    }

    /// A stable id for the implicit first profile.
    static func defaultID(_ game: Game) -> UUID {
        game.activeProfile ?? game.id
    }

    static func parkedFolder(_ game: Game, _ profileID: UUID) -> URL {
        root.appendingPathComponent(game.id.uuidString, isDirectory: true)
            .appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    static func summaries(_ game: Game) -> [ProfileSummary] {
        let activeID = active(game).id
        return list(game).map { profile in
            let isActive = profile.id == activeID
            let folder = isActive ? Paths.saveFolder(for: game) : parkedFolder(game, profile.id)
            var count = 0
            var newest: Date?
            for file in SaveArchive.files(in: folder) where !file.relative.hasSuffix(SaveArchive.displacedSuffix) {
                count += 1
                let date = (try? file.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let date, date > (newest ?? .distantPast) { newest = date }
            }
            return ProfileSummary(profile: profile, isActive: isActive, count: count, newest: newest)
        }
    }

    /// Parks the active profile's saves and moves `target`'s saves into save/. Runs off the main thread.
    static func switchFiles(_ game: Game, from current: UUID, to target: UUID) throws {
        guard current != target else { return }
        let fm = FileManager.default
        let saves = Paths.saveFolder(for: game)
        try SaveArchive.backUp(game, label: "before-profile-switch-\(Paths.timestamp())")

        // 1. Copy the current saves out (replacing an old parked copy).
        let parked = parkedFolder(game, current)
        let staging = parked.deletingLastPathComponent().appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: parked.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: saves.path) {
            try fm.copyItem(at: saves, to: staging)
        } else {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        }
        try? fm.removeItem(at: parked)
        try fm.moveItem(at: staging, to: parked)

        // 2. Only now clear save/ and bring the target's files in.
        try? fm.removeItem(at: saves)
        let incoming = parkedFolder(game, target)
        if fm.fileExists(atPath: incoming.path) {
            try fm.copyItem(at: incoming, to: saves)
            try? fm.removeItem(at: incoming)
        } else {
            try fm.createDirectory(at: saves, withIntermediateDirectories: true)
        }
        AppLog.log("switched save profile of \(game.name)")
    }

    /// Removes a parked (inactive) profile's files into Rescued Saves.
    static func discardParked(_ game: Game, _ profileID: UUID, name: String) {
        let folder = parkedFolder(game, profileID)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let target = Paths.rescuedSaves.appendingPathComponent("\(Paths.safeName(game.name))-\(Paths.safeName(name))-\(Paths.timestamp())", isDirectory: true)
        try? FileManager.default.moveItem(at: folder, to: target)
    }

    static func removeAll(for game: Game) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(game.id.uuidString, isDirectory: true))
    }
}

// MARK: - Mods

/// A mod: a folder whose files lay over the game's files (paths relative to the folder that holds index.html,
/// so "js/plugins/Foo.js" or "img/pictures/Bar.png"), or a single plugin .js. Game mods win over global mods.
struct ModEntry: Identifiable, Hashable {
    let name: String
    let url: URL
    let isGlobal: Bool
    var enabled: Bool
    var fileCount: Int
    var isPlugin: Bool
    var id: String { (isGlobal ? "global/" : "game/") + name }
}

struct ModConfig: Codable {
    var useGlobal: Bool = true
    var disabled: [String] = []
    /// 10.2.0: load order, mod ids ("game/<name>", "global/<name>"), highest priority first. Mods not listed follow,
    /// the game's own before global ones, by name.
    var order: [String]? = nil
}

enum ModStore {
    static let root: URL = {
        let dir = Paths.support.appendingPathComponent("Mods", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var globalFolder: URL { folder(root.appendingPathComponent("Global", isDirectory: true)) }

    static func gameFolder(_ game: Game) -> URL {
        folder(root.appendingPathComponent("Games", isDirectory: true).appendingPathComponent(game.id.uuidString, isDirectory: true))
    }

    private static func folder(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func configURL(_ game: Game?) -> URL {
        root.appendingPathComponent(game.map { "\($0.id.uuidString).json" } ?? "global.json")
    }

    static func config(_ game: Game?) -> ModConfig {
        guard let data = try? Data(contentsOf: configURL(game)),
              let config = try? JSONDecoder().decode(ModConfig.self, from: data) else { return ModConfig() }
        return config
    }

    static func setConfig(_ config: ModConfig, for game: Game?) {
        if let data = try? JSONEncoder().encode(config) { try? data.write(to: configURL(game), options: .atomic) }
    }

    /// The mods in a game's folder (game != nil) or the global folder.
    static func mods(_ game: Game?) -> [ModEntry] {
        let base = game.map { gameFolder($0) } ?? globalFolder
        let disabled = Set(config(game).disabled)
        let kids = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        return kids
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let files = SaveArchive.files(in: url)
                let plugin = FileManager.default.fileExists(atPath: url.appendingPathComponent(".nexplay-plugin").path)
                return ModEntry(name: url.lastPathComponent, url: url, isGlobal: game == nil,
                                enabled: !disabled.contains(url.lastPathComponent), fileCount: files.count, isPlugin: plugin)
            }
    }

    static func setEnabled(_ mod: ModEntry, _ enabled: Bool, game: Game?) {
        var config = self.config(game)
        config.disabled.removeAll { $0 == mod.name }
        if !enabled { config.disabled.append(mod.name) }
        setConfig(config, for: game)
    }

    static func delete(_ mod: ModEntry) {
        try? FileManager.default.removeItem(at: mod.url)
    }

    /// The mods that apply to a game, highest priority first.
    static func active(for game: Game) -> [ModEntry] {
        ordered(for: game).filter { $0.enabled }
    }

    /// 10.2.0: every mod of the game (and the global ones when the game uses them), on or off, in load order:
    /// the first one wins where mods change the same file.
    static func ordered(for game: Game) -> [ModEntry] {
        let config = self.config(game)
        var list = mods(game)
        if config.useGlobal {
            // A global mod switched off for this game only.
            list += mods(nil).map { mod in
                var copy = mod
                if config.disabled.contains(mod.id) { copy.enabled = false }
                return copy
            }
        }
        let order = config.order ?? []
        return list.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.id) ?? Int.max
            let ib = order.firstIndex(of: b.element.id) ?? Int.max
            if ia != ib { return ia < ib }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Saves a new load order (highest priority first).
    static func setOrder(_ ids: [String], for game: Game) {
        var config = self.config(game)
        config.order = ids
        setConfig(config, for: game)
    }

    /// Turns a global mod on or off for one game (the global switch stays as it is for other games).
    static func setEnabled(_ mod: ModEntry, _ enabled: Bool, inGame game: Game) {
        guard mod.isGlobal else {
            setEnabled(mod, enabled, game: game)
            return
        }
        if enabled && !mods(nil).contains(where: { $0.name == mod.name && $0.enabled }) {
            setEnabled(mod, true, game: nil)
        }
        var config = self.config(game)
        config.disabled.removeAll { $0 == mod.id }
        if !enabled { config.disabled.append(mod.id) }
        setConfig(config, for: game)
    }

    /// Renames a mod folder; keeps its place in every load order and its on/off state.
    static func rename(_ mod: ModEntry, to newName: String, game: Game?) -> Bool {
        let name = Paths.safeName(newName.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty, name != mod.name else { return false }
        let target = mod.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path),
              (try? FileManager.default.moveItem(at: mod.url, to: target)) != nil else { return false }
        let prefix = mod.isGlobal ? "global/" : "game/"
        var config = self.config(game)
        config.disabled = config.disabled.map { $0 == mod.name ? name : ($0 == mod.id ? prefix + name : $0) }
        config.order = config.order?.map { $0 == mod.id ? prefix + name : $0 }
        setConfig(config, for: game)
        return true
    }

    /// The readme a mod came with (kept when its files were moved up), nil when it had none.
    static func readme(of mod: ModEntry) -> String? {
        let fm = FileManager.default
        let kept = mod.url.appendingPathComponent(".nexplay-readme.txt")
        if let text = try? String(contentsOf: kept, encoding: .utf8), !text.isEmpty { return text }
        let names = (try? fm.contentsOfDirectory(atPath: mod.url.path)) ?? []
        for name in names where isReadme(name) {
            if let text = readText(mod.url.appendingPathComponent(name)) { return text }
        }
        return nil
    }

    static func isReadme(_ name: String) -> Bool {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        guard ["txt", "md", "markdown", "nfo"].contains(ext) else { return false }
        return lower.contains("read") || lower.contains("install") || lower.contains("changelog") || lower.contains("説明")
            || lower.contains("about") || lower.contains("mod")
    }

    private static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count < 512_000 else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        let sjis = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.shiftJIS.rawValue)))
        return String(data: data, encoding: sjis) ?? String(data: data, encoding: .windowsCP1252)
    }

    /// Adds a picked folder, .zip or .js file as a mod. Runs off the main thread.
    static func add(_ source: URL, game: Game?) throws -> String {
        let fm = FileManager.default
        let base = game.map { gameFolder($0) } ?? globalFolder
        let name = Paths.safeName(source.deletingPathExtension().lastPathComponent)
        // 10.2.0: a mod with the same name is a new version of it: it replaces the old one and keeps its place in the
        // load order and its on/off state. It is unpacked beside the old one first, so a broken archive keeps the old.
        let target = base.appendingPathComponent(".nexplay-adding-\(UUID().uuidString)", isDirectory: true)
        let final = base.appendingPathComponent(name, isDirectory: true)
        defer { try? fm.removeItem(at: target) }
        let ext = source.pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        _ = fm.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            try fm.copyItem(at: source, to: target)
        } else if ext == "zip" {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            do {
                try fm.unzipItem(at: source, to: target)
            } catch {
                // 10.1.0: names that aren't UTF-8 (Japanese mods) and ZIPs ZIPFoundation can't read go through libarchive.
                try? fm.removeItem(at: target)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try ArchiveExtractor.extract(source, to: target, cancel: ImportCancel(), status: { _ in })
            }
            GameScanner.tidy(target)
        } else if ModStore.archiveExtensions.contains(ext) {
            // 10.1.0: mods shipped as 7z, RAR, TAR...
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try ArchiveExtractor.extract(source, to: target, cancel: ImportCancel(), status: { _ in })
            GameScanner.tidy(target)
        } else if ext == "js", let game, let folder = ModStore.gameModFolder(game), ModStore.isLoaderMod(source) {
            // 10.2.2: a script for the game's own mod loader (Karryn's Prison and other games with www/mods and
            // "#MODS TXT LINES" declarations) goes into that folder, not into NexPlay's plugin list.
            let mods = target.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: mods, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: mods.appendingPathComponent(source.lastPathComponent))
        } else if ext == "js" {
            let plugins = target.appendingPathComponent("js/plugins", isDirectory: true)
            try fm.createDirectory(at: plugins, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: plugins.appendingPathComponent(source.lastPathComponent))
            try Data().write(to: target.appendingPathComponent(".nexplay-plugin"))
        } else {
            // 10.2.0: any other single file (a picture, a data .json, a .rb or .rpy script, a .pck...): flatten puts
            // it where the game has a file of that name, else where its engine expects it.
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target.appendingPathComponent(source.lastPathComponent))
        }
        flatten(target, game: game)
        if let game, game.engine == .renpy {
            // Ren'Py mods often ship .rpa archives: unpacked like the game's own at import.
            let gameDir = target.appendingPathComponent("game", isDirectory: true)
            if fm.fileExists(atPath: gameDir.path) { _ = try? RenPyArchive.unpackAll(in: gameDir, cancel: nil) }
        }
        let count = SaveArchive.files(in: target).count
        guard count > 0 else { throw ImportError.unsupported("empty") }
        try? Data().write(to: target.appendingPathComponent(".nexplay-root"))
        let updated = fm.fileExists(atPath: final.path)
        if updated { try fm.removeItem(at: final) }
        try fm.moveItem(at: target, to: final)
        AppLog.log("mod: \(updated ? "updated" : "added") \(name) (\(count) files) for \(game?.name ?? "every game")")
        return name
    }

    /// The folder the game's own mod loader reads (relative to the game's entry folder), nil when it has none.
    static func gameModFolder(_ game: Game) -> String? {
        let base = Paths.entryDirectory(for: game)
        for name in ["mods", "Mods"] {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: base.appendingPathComponent(name).path, isDirectory: &isDirectory), isDirectory.boolValue {
                return name
            }
        }
        return nil
    }

    /// A .js written for a game's own mod loader rather than RPG Maker's plugin list.
    static func isLoaderMod(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = String(decoding: handle.readData(ofLength: 8192), as: UTF8.self)
        return head.contains("#MODS TXT LINES") || head.contains("// #MODS")
    }

    /// 10.1.0: archive types a mod can come in besides ZIP.
    static let archiveExtensions: Set<String> = ["7z", "rar", "tar", "gz", "tgz", "xz", "bz2"]

    /// Folders RPG Maker games keep their files in.
    private static let gameFolders: Set<String> = ["js", "img", "audio", "data", "fonts", "movies", "css", "icon", "effects",
                                                   "www", "game", "graphics", "tyrano"]

    /// 10.1.0: the folder inside a mod whose layout matches the game's: the shallowest folder (up to 5 levels down)
    /// that holds js/, img/, data/... directly. "<Mod>/www/js", "<Mod>/<Mod>/www/data" and a readme or Game.exe
    /// beside the files all work. The mod folder itself when nothing matches.
    /// 10.2.0: for a known game: the folder inside the mod whose entries match the most names in the game's own
    /// folder (any engine: js/img for RPG Maker, game/ for Ren'Py, data/tyrano for TyranoScript, the .pck or the
    /// page folders for HTML5 games, Data/Graphics for XP/VX/Ace, the .exe's folder for PC games). Falls back to
    /// `contentRoot(of:)`.
    static func contentRoot(of mod: URL, game: Game) -> URL {
        let fm = FileManager.default
        let base = Paths.entryDirectory(for: game)
        let gameNames = Set(((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).map { $0.lowercased() })
        guard !gameNames.isEmpty else { return contentRoot(of: mod) }
        var best: (url: URL, score: Int)?
        var level: [URL] = [mod]
        for _ in 0..<7 {
            var next: [URL] = []
            for folder in level {
                let kids = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? []
                let score = kids.filter { gameNames.contains($0.lastPathComponent.lowercased()) && !isReadme($0.lastPathComponent) }.count
                if score > (best?.score ?? 0) { best = (folder, score) }
                next += kids.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.lastPathComponent != "__MACOSX" }
            }
            if next.isEmpty { break }
            level = next
        }
        return best?.url ?? contentRoot(of: mod)
    }

    static func contentRoot(of mod: URL) -> URL {
        let fm = FileManager.default
        // 10.2.0: a mod added since 10.2.0 was already lined up with its game when it was added.
        if fm.fileExists(atPath: mod.appendingPathComponent(".nexplay-root").path) { return mod }
        var level: [URL] = [mod]
        for _ in 0..<6 {
            var next: [URL] = []
            for folder in level {
                let kids = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])) ?? [])
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .filter { $0.lastPathComponent != "__MACOSX" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                if kids.contains(where: { gameFolders.contains($0.lastPathComponent.lowercased()) }) { return folder }
                next += kids
            }
            if next.isEmpty { break }
            level = next
        }
        return mod
    }

    /// A mod packed as "<Mod>/www/js/...", "<Mod>/<Mod>/js/..." or with extra files around is moved up so its
    /// files start at js/, img/... (10.1.0: any depth up to 5, extra files beside the folders are left out).
    /// Loose .js files with no js/ folder become plugin files in js/plugins.
    private static func flatten(_ folder: URL, game: Game?) {
        let fm = FileManager.default
        let readmeText = collectReadme(folder)
        defer {
            if let readmeText {
                try? readmeText.write(to: folder.appendingPathComponent(".nexplay-readme.txt"), atomically: true, encoding: .utf8)
            }
        }
        let root = game.map { contentRoot(of: folder, game: $0) } ?? contentRoot(of: folder)
        if root.standardizedFileURL.path != folder.standardizedFileURL.path {
            let holding = folder.deletingLastPathComponent().appendingPathComponent(".nexplay-mod-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.moveItem(at: root, to: holding)
                try fm.removeItem(at: folder)
                try fm.moveItem(at: holding, to: folder)
            } catch {
                AppLog.log("mod: couldn't move \(folder.lastPathComponent)'s files up: \(error.localizedDescription)")
            }
            return
        }
        if let game { placeLooseFiles(in: folder, game: game) }
        let kids = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if kids.contains(where: { gameFolders.contains($0.lastPathComponent.lowercased()) }) { return }
        if let game, game.engine == .renpy {
            // Ren'Py mods are often loose .rpy/.rpyc/.rpa files (and pictures) meant for game/.
            let gameDir = folder.appendingPathComponent("game", isDirectory: true)
            try? fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
            for kid in kids where !isReadme(kid.lastPathComponent) {
                try? fm.moveItem(at: kid, to: gameDir.appendingPathComponent(kid.lastPathComponent))
            }
            return
        }
        if let game, game.engine.isRuby || game.runtime == .windows || game.engine == .windows { return }
        let scripts = kids.filter { $0.pathExtension.lowercased() == "js" }
        guard !scripts.isEmpty else { return }
        let plugins = folder.appendingPathComponent("js/plugins", isDirectory: true)
        try? fm.createDirectory(at: plugins, withIntermediateDirectories: true)
        for script in scripts {
            if script.lastPathComponent.lowercased() == "plugins.js" {
                try? fm.moveItem(at: script, to: folder.appendingPathComponent("js/plugins.js"))
            } else {
                try? fm.moveItem(at: script, to: plugins.appendingPathComponent(script.lastPathComponent))
            }
        }
        if !fm.fileExists(atPath: folder.appendingPathComponent("js/plugins.js").path) {
            try? Data().write(to: folder.appendingPathComponent(".nexplay-plugin"))
        }
    }

    /// 10.2.0: files lying loose at the top of a mod go where the game has a file of the same name (one only), e.g.
    /// Actors.json → data/Actors.json, Actor1.png → img/faces/Actor1.png, Scripts.rvdata2 → Data/Scripts.rvdata2.
    private static func placeLooseFiles(in folder: URL, game: Game) {
        let fm = FileManager.default
        let kids = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        let loose = kids.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !isReadme($0.lastPathComponent) }
        guard !loose.isEmpty else { return }
        let base = Paths.entryDirectory(for: game)
        var where_: [String: String] = [:]
        var seen = Set<String>()
        if let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            var count = 0
            for case let url as URL in walker {
                count += 1
                if count > 80_000 { break }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let relative = GameScanner.relativePath(of: url, in: base)
                var names = [(url.lastPathComponent.lowercased(), relative)]
                // An encrypted game has img/x.png_ where the mod has x.png: the plain name goes beside it.
                let ext = url.pathExtension.lowercased()
                if let plain = ModPlan.encryptedToPlain[ext] {
                    let stem = (relative as NSString).deletingPathExtension
                    names.append(((url.deletingPathExtension().lastPathComponent + "." + plain).lowercased(), stem + "." + plain))
                }
                for (name, path) in names {
                    if seen.contains(name) {
                        if where_[name] != path { where_[name] = "" }
                    } else {
                        seen.insert(name)
                        where_[name] = path
                    }
                }
            }
        }
        var placed = 0
        for file in loose {
            guard let relative = where_[file.lastPathComponent.lowercased()], !relative.isEmpty, relative.contains("/") else { continue }
            let target = folder.appendingPathComponent(relative)
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: file, to: target)) != nil { placed += 1 }
        }
        if placed > 0 { AppLog.log("mod: put \(placed) loose file(s) where the game has them") }
    }

    /// Copies the readme(s) a mod came with to .nexplay-readme.txt before its files are moved up, so the Mods screen
    /// can show them.
    private static func collectReadme(_ folder: URL) -> String? {
        let fm = FileManager.default
        var texts: [String] = []
        var level = [folder]
        for _ in 0..<3 {
            var next: [URL] = []
            for dir in level {
                let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                for kid in kids {
                    if (try? kid.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        next.append(kid)
                    } else if isReadme(kid.lastPathComponent), let text = readText(kid), texts.count < 4 {
                        texts.append("— \(kid.lastPathComponent) —\n" + text)
                    }
                }
            }
            level = next
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    /// 10.1.0: one line per active mod for the game log at game start: how many of its files replace a game file,
    /// how many are new, and a warning when none match (wrong folder layout).
    static func summary(for game: Game) -> [String] {
        ModPlan.make(for: game)?.summary() ?? []
    }

    /// Lowercased path relative to the game folder -> the mod file that replaces or adds it. Built once at
    /// game start; nil when no mod applies.
    static func overlay(for game: Game) -> ((String) -> String?)? {
        ModPlan.make(for: game)?.overlay
    }

    /// 10.1.5: save files inside a mod (save/, *.rpgsave, *.rmmzsave) are never laid over the game. The game writes
    /// its saves into its own folder, but reads went to the mod's copy, so new saves seemed not to stick.
    static func isSaveFile(_ relative: String) -> Bool {
        let lower = relative.lowercased()
        if lower.hasPrefix("save/") || lower.contains("/save/") { return true }
        return lower.hasSuffix(".rpgsave") || lower.hasSuffix(".rmmzsave")
    }

    /// 10.1.6: the folder of save files a mod ships (a finished save, a 100 % save...), nil when it has none.
    static func saveFolder(of mod: ModEntry) -> URL? {
        SaveArchive.saveRoot(in: mod.url)
    }

    /// Script text of plugin mods for web games (no plugins.js there): injected at the end of the page.
    static func webScripts(for game: Game) -> [String] {
        guard !game.engine.isRPGMaker else { return [] }
        return active(for: game).filter { $0.isPlugin }.flatMap { mod -> [String] in
            SaveArchive.files(in: mod.url.appendingPathComponent("js/plugins"))
                .filter { $0.url.pathExtension.lowercased() == "js" }
                .compactMap { try? String(contentsOf: $0.url, encoding: .utf8) }
        }
    }

    static func removeAll(for game: Game) {
        try? FileManager.default.removeItem(at: gameFolder(game))
        try? FileManager.default.removeItem(at: configURL(game))
        try? FileManager.default.removeItem(at: ModPlan.cacheFolder(game.id))
    }
}
