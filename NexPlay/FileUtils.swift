import Foundation
import ZIPFoundation

enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("NexPlay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let games: URL = subfolder("Games")
    /// Save backups: Backups/<game-uuid>/<date>.zip
    static let backups: URL = subfolder("Backups")
    /// Saves kept when a game is deleted: Rescued Saves/<name>-<uuid>/
    static let rescuedSaves: URL = subfolder("Rescued Saves")
    /// Covers the user picked: Covers/<game-uuid>.png (wins over the game's own icon).
    static let covers: URL = subfolder("Covers")
    /// Screenshots taken in a game: Gallery/<game-uuid>/<date>.png
    static let gallery: URL = subfolder("Gallery")

    private static func subfolder(_ name: String) -> URL {
        let dir = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func folder(for game: Game) -> URL {
        games.appendingPathComponent(game.id.uuidString, isDirectory: true)
    }

    /// The folder that holds the game's entry page (for RPG Maker MV/MZ this is the "www" folder).
    static func entryDirectory(for game: Game) -> URL {
        folder(for: game).appendingPathComponent(game.entry).deletingLastPathComponent()
    }

    /// Where RPG Maker keeps file saves in NW.js mode (next to index.html, like on a PC).
    static func saveFolder(for game: Game) -> URL {
        entryDirectory(for: game).appendingPathComponent("save", isDirectory: true)
    }

    static func backupFolder(for game: Game) -> URL {
        backups.appendingPathComponent(game.id.uuidString, isDirectory: true)
    }

    static func coverURL(for game: Game) -> URL? {
        let custom = customCoverURL(for: game)
        if FileManager.default.fileExists(atPath: custom.path) { return custom }
        let url = entryDirectory(for: game).appendingPathComponent("icon/icon.png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func customCoverURL(for game: Game) -> URL {
        covers.appendingPathComponent(game.id.uuidString + ".png")
    }

    static func galleryFolder(for game: Game) -> URL {
        gallery.appendingPathComponent(game.id.uuidString, isDirectory: true)
    }

    /// A name that is safe to use as a file name.
    static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Game" : String(trimmed.prefix(80))
    }

    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}

enum MIME {
    private static let types: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8",
        "txt": "text/plain; charset=utf-8", "xml": "application/xml",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "svg": "image/svg+xml", "ico": "image/x-icon", "bmp": "image/bmp",
        "mp3": "audio/mpeg", "ogg": "audio/ogg", "oga": "audio/ogg", "wav": "audio/wav",
        "m4a": "audio/mp4", "aac": "audio/aac", "flac": "audio/flac", "opus": "audio/ogg; codecs=opus",
        "mp4": "video/mp4", "m4v": "video/mp4", "webm": "video/webm", "mov": "video/quicktime",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "wasm": "application/wasm", "rpgmvp": "application/octet-stream",
        "ogv": "video/ogg", "ogx": "application/ogg", "avif": "image/avif", "mpg": "video/mpeg", "mpeg": "video/mpeg",
        "mid": "audio/midi", "midi": "audio/midi", "mp2": "audio/mpeg", "weba": "audio/webm", "caf": "audio/x-caf",
        "csv": "text/csv; charset=utf-8", "map": "application/json; charset=utf-8", "webmanifest": "application/manifest+json",
        "eot": "application/vnd.ms-fontobject", "ttc": "font/collection", "tif": "image/tiff", "tiff": "image/tiff",
    ]

    static func type(for url: URL) -> String {
        types[url.pathExtension.lowercased()] ?? "application/octet-stream"
    }
}

enum ImportError: LocalizedError {
    case missing
    case unsupported(String)
    case noGame

    var errorDescription: String? {
        switch self {
        case .missing:
            return "The file could not be found."
        case .unsupported(let ext):
            let kind = ext.isEmpty ? "This file" : "A .\(ext) file"
            return "\(kind) can't be imported. Unpack archives like RAR or 7z first, then import the folder or a ZIP."
        case .noGame:
            return "No game found. NexPlay looks for an index.html (RPG Maker MV/MZ keep it in the \"www\" folder)."
        }
    }
}

struct DetectedGame {
    let engine: GameEngine
    let entry: String
}

enum GameScanner {
    /// Removes junk that ZIPs made on a Mac carry along.
    static func tidy(_ root: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: root.appendingPathComponent("__MACOSX"))
        try? fm.removeItem(at: root.appendingPathComponent(".DS_Store"))
    }

    /// Path of `url` relative to `root`, comparing resolved paths (iOS reports /var as /private/var).
    static func relativePath(of url: URL, in root: URL) -> String {
        let base = root.resolvingSymlinksInPath().path
        let full = url.resolvingSymlinksInPath().path
        guard full.hasPrefix(base) else { return url.lastPathComponent }
        var rel = String(full.dropFirst(base.count))
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    /// Finds the game inside an imported folder. Looks up to three folders deep, so "Game/www/index.html" works.
    /// RPG Maker MV/MZ wins, then Godot web exports, Construct, TyranoScript, Twine, then any HTML page
    /// (index.html first, else the page whose name matches the folder, else the largest page).
    static func detect(in root: URL) -> DetectedGame? {
        let fm = FileManager.default
        var level: [URL] = [root]
        var plain: (dir: URL, page: URL)?

        func entry(_ page: URL) -> String { relativePath(of: page, in: root) }

        // 9.1.1: five folders deep (was three): "Archive/Game/data/www/index.html" is an RPG Maker MV game inside an
        // NW.js wrapper folder of a release ZIP.
        for _ in 0...5 {
            var next: [URL] = []
            for dir in level {
                let pages = htmlFiles(in: dir)
                let index = pages.first { $0.lastPathComponent.lowercased() == "index.html" }
                if let index {
                    if fm.fileExists(atPath: dir.appendingPathComponent("js/rmmz_core.js").path) {
                        return DetectedGame(engine: .rpgMZ, entry: entry(index))
                    }
                    if fm.fileExists(atPath: dir.appendingPathComponent("js/rpg_core.js").path) {
                        return DetectedGame(engine: .rpgMV, entry: entry(index))
                    }
                }
                // 9.1.1: an NW.js app's package.json names its start page (credits/readme pages beside it lose).
                if let main = NWJSApp.mainPage(in: dir) {
                    if let maker = rpgMakerEngine(forPage: main) { return DetectedGame(engine: maker, entry: entry(main)) }
                    if isConstruct(main.deletingLastPathComponent()) { return DetectedGame(engine: .construct, entry: entry(main)) }
                    if isTyrano(main.deletingLastPathComponent()) { return DetectedGame(engine: .tyrano, entry: entry(main)) }
                    if isTwine(main) { return DetectedGame(engine: .twine, entry: entry(main)) }
                    return DetectedGame(engine: .web, entry: entry(main))
                }
                if !pages.isEmpty {
                    if let godot = godotPage(in: dir, pages: pages) {
                        return DetectedGame(engine: .godot, entry: entry(godot))
                    }
                    let start = index ?? preferredPage(pages, folder: dir)
                    if isConstruct(dir) { return DetectedGame(engine: .construct, entry: entry(start)) }
                    if isTyrano(dir) { return DetectedGame(engine: .tyrano, entry: entry(start)) }
                    if let story = pages.first(where: { isTwine($0) }) {
                        return DetectedGame(engine: .twine, entry: entry(story))
                    }
                    if plain == nil { plain = (dir, start) }
                }
                let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? []
                next += kids.filter {
                    let name = $0.lastPathComponent.lowercased()
                    return name != "__macosx" && name != "node_modules"
                        && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }
            }
            level = next
        }
        if let plain { return DetectedGame(engine: .web, entry: entry(plain.page)) }
        return nil
    }

    /// 9.1.1: RPG Maker MV/MZ when `page` sits beside js/rpg_core.js (MV) or js/rmmz_core.js (MZ).
    static func rpgMakerEngine(forPage page: URL) -> GameEngine? {
        let dir = page.deletingLastPathComponent()
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("js/rmmz_core.js").path) { return .rpgMZ }
        if fm.fileExists(atPath: dir.appendingPathComponent("js/rpg_core.js").path) { return .rpgMV }
        return nil
    }

    /// A Godot web export: an HTML page next to a .pck and a .wasm (Godot 3 and 4).
    private static func godotPage(in dir: URL, pages: [URL]) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let lower = names.map { $0.lowercased() }
        guard let pck = lower.first(where: { $0.hasSuffix(".pck") }), lower.contains(where: { $0.hasSuffix(".wasm") }) else {
            return nil
        }
        let base = String(pck.dropLast(4))
        if let same = pages.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == base }) { return same }
        if let index = pages.first(where: { $0.lastPathComponent.lowercased() == "index.html" }) { return index }
        return pages.first
    }

    /// A Godot desktop build (a .pck or a Godot .exe without a web page). It can't run in a web view.
    static func isDesktopGodot(_ root: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return false }
        var count = 0
        for case let url as URL in walker {
            count += 1
            if count > 3000 { break }
            if url.pathExtension.lowercased() == "pck" { return true }
        }
        return false
    }

    private static func isConstruct(_ dir: URL) -> Bool {
        let fm = FileManager.default
        return ["c2runtime.js", "scripts/c3runtime.js", "scripts/c3main.js", "scripts/main.js"].contains {
            fm.fileExists(atPath: dir.appendingPathComponent($0).path)
        } && (fm.fileExists(atPath: dir.appendingPathComponent("data.json").path)
              || fm.fileExists(atPath: dir.appendingPathComponent("data.js").path)
              || fm.fileExists(atPath: dir.appendingPathComponent("c2runtime.js").path))
    }

    private static func isTyrano(_ dir: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: dir.appendingPathComponent("tyrano").path)
            && fm.fileExists(atPath: dir.appendingPathComponent("data/scenario").path)
    }

    /// Twine 2 stories are one HTML file holding a <tw-storydata> element.
    private static func isTwine(_ page: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: page) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 4_000_000)) ?? Data()
        return data.range(of: Data("<tw-storydata".utf8)) != nil
    }

    /// The page to start: one named like the folder or "game"/"main"/"play", else the largest.
    private static func preferredPage(_ pages: [URL], folder: URL) -> URL {
        let folderName = folder.lastPathComponent.lowercased()
        let wanted = [folderName, "game", "main", "play", "start", "story"]
        for name in wanted {
            if let page = pages.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == name }) {
                return page
            }
        }
        let sized = pages.map { page -> (URL, Int) in
            let size = (try? page.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return (page, size)
        }
        return sized.max { $0.1 < $1.1 }?.0 ?? pages[0]
    }

    static func htmlFiles(in dir: URL) -> [URL] {
        let kids = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return kids
            .filter { ["html", "htm"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// RPG Maker games name themselves in data/System.json; other games use their page title.
    static func title(for found: DetectedGame, in root: URL) -> String? {
        let entryURL = root.appendingPathComponent(found.entry)
        let dir = entryURL.deletingLastPathComponent()

        if found.engine.isRPGMaker,
           let data = try? Data(contentsOf: dir.appendingPathComponent("data/System.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = object["gameTitle"] as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 9.7.1: TyranoScript names itself in data/system/Config.tjs (`;System.title = "..."`); its page title is
        // "Loading TyranoScript" in every game.
        if found.engine == .tyrano, let name = tyranoTitle(in: dir) {
            return name
        }
        guard let title = htmlTitle(at: entryURL) else { return nil }
        // A loading-screen title ("Loading...", "Loading TyranoScript") is not the game's name: use the folder name.
        if title.lowercased().hasPrefix("loading") { return nil }
        return title
    }

    /// 9.7.1: `;System.title = "Name"` from TyranoScript's data/system/Config.tjs, or nil.
    static func tyranoTitle(in dir: URL) -> String? {
        let config = dir.appendingPathComponent("data/system/Config.tjs")
        guard let data = try? Data(contentsOf: config) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) ?? ""
        guard let regex = try? NSRegularExpression(pattern: "^\\s*;?\\s*System\\.title\\s*=\\s*\"?([^\"\\r\\n;]+)\"?",
                                                   options: [.anchorsMatchLines]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let name = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func htmlTitle(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 65_536)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: "<title[^>]*>(.*?)</title>",
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        let title = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    static func size(of directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0)
        }
        return total
    }
}

// MARK: - NW.js apps (9.1.1)

/// 9.1.1: HTML5 games shipped as NW.js desktop apps: an .exe with nw.dll beside it and the game as loose files with a
/// package.json (or packed in package.nw, a ZIP). The page named by package.json's "main" is the game; it runs in the
/// web player with NexPlay's NW.js shim, which is far lighter than running Chromium inside Wine.
enum NWJSApp {
    /// The page package.json in `dir` starts (its "main", when that is an existing .html/.htm), or nil.
    static func mainPage(in dir: URL) -> URL? {
        let manifest = dir.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: manifest),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var main = object["main"] as? String else { return nil }
        for prefix in ["app://./", "app://", "chrome-extension://", "file://", "./"] where main.hasPrefix(prefix) {
            main = String(main.dropFirst(prefix.count))
        }
        if let cut = main.firstIndex(where: { $0 == "?" || $0 == "#" }) { main = String(main[..<cut]) }
        main = main.removingPercentEncoding ?? main
        while main.hasPrefix("/") { main.removeFirst() }
        let ext = (main as NSString).pathExtension.lowercased()
        guard ext == "html" || ext == "htm", !main.contains("..") else { return nil }
        let page = dir.appendingPathComponent(main)
        return FileManager.default.fileExists(atPath: page.path) ? page : nil
    }

    /// True when the folder of `page` (or one above it, up to the game folder) holds a package.json: the page belongs
    /// to an NW.js app and needs the NW.js shim (require, nw.*, process).
    static func pageNeedsShim(_ page: URL, root: URL) -> Bool {
        let fm = FileManager.default
        let stop = root.resolvingSymlinksInPath().standardizedFileURL.path
        var dir = page.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for _ in 0..<6 {
            if fm.fileExists(atPath: dir.appendingPathComponent("package.json").path) { return true }
            if dir.path == stop || dir.path.count <= stop.count { break }
            dir = dir.deletingLastPathComponent()
        }
        return false
    }

    /// 9.1.3: the NW.js app folder of a page, relative to the game folder (NW.js's working folder).
    /// 9.3.1: RPG Maker MV builds carry two package.json files: the project's own one copied into www/ ("main":
    /// "index.html") and the real one beside the .exe ("main": "www/index.html"). NW.js uses the one beside the .exe,
    /// so the highest folder whose package.json starts this page wins; with no such file, the nearest package.json
    /// from the page's folder up; with none at all, the page's folder.
    static func appFolder(entryFolder: String, root: URL, pageName: String = "index.html") -> String {
        let fm = FileManager.default
        let page = entryFolder.isEmpty ? pageName : entryFolder + "/" + pageName
        let pageURL = root.appendingPathComponent(page).standardizedFileURL
        var parts = entryFolder.split(separator: "/").map(String.init)
        var nearest: String?
        var starting: String?
        while true {
            var dir = root
            for part in parts { dir.appendPathComponent(part) }
            if fm.fileExists(atPath: dir.appendingPathComponent("package.json").path) {
                let here = parts.joined(separator: "/")
                if nearest == nil { nearest = here }
                if let main = mainPage(in: dir),
                   main.standardizedFileURL.path.lowercased() == pageURL.path.lowercased() {
                    starting = here // keep walking up: the highest one that starts the page wins
                }
            }
            if parts.isEmpty { break }
            parts.removeLast()
        }
        return starting ?? nearest ?? entryFolder
    }

    /// Unpacks every package.nw (a ZIP, up to 5 folders deep) into its own folder when that folder has no
    /// package.json yet, so the game's files become loose files NexPlay can serve. The .nw file is removed after.
    static func unpackPackages(in root: URL, cancel: ImportCancel) throws {
        let fm = FileManager.default
        var level = [root]
        var found: [URL] = []
        for _ in 0...4 {
            var next: [URL] = []
            for dir in level {
                let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? []
                for kid in kids {
                    let isDir = (try? kid.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if isDir {
                        next.append(kid)
                    } else if kid.lastPathComponent.lowercased() == "package.nw" {
                        found.append(kid)
                    }
                }
            }
            level = next
        }
        for package in found {
            try cancel.check()
            let dir = package.deletingLastPathComponent()
            if fm.fileExists(atPath: dir.appendingPathComponent("package.json").path) { continue }
            do {
                _ = try ImportPipeline.extractZip(package, to: dir, cancel: cancel)
                try? fm.removeItem(at: package)
                AppLog.log("import: unpacked NW.js package \(package.lastPathComponent) in \(dir.lastPathComponent)")
            } catch PipelineError.cancelled {
                throw PipelineError.cancelled
            } catch {
                AppLog.log("import: couldn't unpack \(package.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
