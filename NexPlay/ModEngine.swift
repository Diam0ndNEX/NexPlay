import Foundation

// 10.2.0: the mod engine. One plan per game start says, for every file a mod touches, what the game gets:
// - the file of the mod with the highest priority (load order set in Mods; top wins),
// - for RPG Maker data/*.json a merge of every mod that changed it (three-way against the game's own file, entry by
//   entry, so two mods that change different actors, items, events or maps both apply),
// - js/plugins.js: the game's list with every mod's plugins.js merged in and single-file plugin mods added with
//   their default parameters, in the order their @base/@orderAfter/@orderBefore ask for (PluginManager writes it),
// - plain pictures/sounds for a game whose files are encrypted (and the other way round) converted on the fly, so
//   a mod made from a decrypted copy just works,
// - Ren'Py: mod files go into game.zip (RenPyRuntime); loose .rpy/.rpa mods land in game/,
// - games that read files straight from disk (XP/VX/Ace, RPG Maker 2000/2003, Windows): the files are copied into
//   the game folder before it starts and put back exactly when a mod is turned off or removed (ModInstaller);
//   Ruby script mods (.rb) for XP/VX/Ace are loaded after the game's own scripts (ModPlan.rubyScript).
// Save files inside mods never lay over the game (ModStore.isSaveFile); ModsView offers Use Saves for them.

/// One file a mod brings.
struct ModSource {
    let modID: String
    let modName: String
    let url: URL
    /// Path inside the mod's content root, original case.
    let relative: String
}

/// What one mod does to a game, for the Mods screen.
struct ModReport {
    var replaces = 0
    var adds = 0
    var merged: [String] = []
    var converted = 0
    var saves = 0
    var scripts = 0
    var plugins: [String] = []
    var changesPluginList = false
    /// Other mod -> how many of this mod's files it overrides (it is higher in the load order).
    var overriddenBy: [String: Int] = [:]
    /// Other mod -> how many of its files this mod overrides.
    var overrides: [String: Int] = [:]
    var firstFiles: [String] = []
    /// New files that go into a folder the game already has (e.g. www/mods/ for games with their own mod loader).
    var addsIntoGameFolders = 0
    /// True when nothing of the mod lands in or next to the game's own files.
    var looksUnrelated: Bool {
        replaces == 0 && converted == 0 && plugins.isEmpty && scripts == 0 && merged.isEmpty && adds > 0 && addsIntoGameFolders == 0
    }

    var kind: String {
        if !plugins.isEmpty && replaces + adds <= plugins.count { return "Plugin" }
        if scripts > 0 && replaces + adds == 0 { return "Script" }
        if replaces + adds == 0 && saves > 0 { return "Save Pack" }
        if !merged.isEmpty && replaces + adds == merged.count { return "Data Patch" }
        if replaces > 0 && adds == 0 { return "Replacer" }
        if replaces == 0 && adds > 0 { return "Add-on" }
        return "Mod"
    }
}

final class ModPlan: @unchecked Sendable {
    let gameID: UUID
    let engine: GameEngine
    /// Entry folder relative to the game folder (original case), "" for the top.
    let entryFolder: String
    /// Lowercased entry folder + "/", "" for the top.
    let prefix: String
    /// The folder the mods lay over (where index.html / game/ / the .exe is).
    let base: URL
    /// Active mods, highest priority first.
    let mods: [ModEntry]
    /// Overlay key (lowercased, with prefix) -> sources, lowest priority first.
    private(set) var files: [String: [ModSource]] = [:]
    /// Encrypted <-> plain names of mod files (RPG Maker MV/MZ).
    private(set) var aliases: [String: ModSource] = [:]
    /// Mods' own js/plugins.js, lowest priority first.
    private(set) var pluginLists: [ModSource] = []
    /// Plugin files of single-file plugin mods, lowest priority first.
    private(set) var pluginFiles: [ModSource] = []
    /// Ruby script mods (.rb) for XP/VX/Ace, lowest priority first.
    private(set) var scripts: [ModSource] = []
    /// Save files the mods carry (never laid over the game).
    private(set) var saveCounts: [String: Int] = [:]
    let cryptoKey: [UInt8]?
    /// Files ModInstaller put into the game folder where the game had none (lowercased, relative to the game folder):
    /// for the plan they are still the mod's, not the game's.
    private let installedAdds: Set<String>
    /// 10.2.2: files the game itself wrote (settings files of mods and the like): from then on the game's copy is
    /// served, else its changes would never be read back. Kept in <game>/.nexplay-mods/written.json.
    private var written: Set<String>
    private let writtenURL: URL

    private let lock = NSLock()
    private var generated: [String: String] = [:]
    private var located: [String: URL?] = [:]

    var pluginsKey: String { prefix + "js/plugins.js" }

    init(game: Game, mods: [ModEntry]) {
        gameID = game.id
        engine = game.engine
        let folder = (game.entry as NSString).deletingLastPathComponent
        entryFolder = folder
        prefix = folder.isEmpty ? "" : folder.lowercased() + "/"
        base = Paths.entryDirectory(for: game)
        self.mods = mods
        cryptoKey = game.engine.isRPGMaker ? RPGMakerCrypto.key(for: game) : nil
        installedAdds = ModInstaller.installedAdds(game)
        writtenURL = Paths.folder(for: game).appendingPathComponent(".nexplay-mods/written.json")
        if let data = try? Data(contentsOf: writtenURL), let list = try? JSONDecoder().decode([String].self, from: data) {
            written = Set(list)
        } else {
            written = []
        }
        build()
    }

    /// The plan for a game's next start, nil when no mod is on.
    static func make(for game: Game) -> ModPlan? {
        let mods = ModStore.active(for: game)
        guard !mods.isEmpty else { return nil }
        return ModPlan(game: game, mods: mods)
    }

    private func build() {
        for mod in mods.reversed() {
            let root = ModStore.contentRoot(of: mod.url)
            let pluginFolder = root.appendingPathComponent("js/plugins")
            for file in SaveArchive.files(in: root) where !file.relative.hasPrefix(".nexplay") {
                let source = ModSource(modID: mod.id, modName: mod.name, url: file.url, relative: file.relative)
                let lower = file.relative.lowercased()
                if ModStore.isSaveFile(file.relative) {
                    saveCounts[mod.id, default: 0] += 1
                    continue
                }
                if ModPlan.isJunk(lower) { continue }
                if engine.isRuby, lower.hasSuffix(".rb"), !lower.contains("/") || lower.hasPrefix("scripts/") {
                    scripts.append(source)
                    continue
                }
                let key = prefix + lower
                if engine.isRPGMaker && key == pluginsKey {
                    pluginLists.append(source)
                    continue
                }
                files[key, default: []].append(source)
                if mod.isPlugin, file.url.deletingLastPathComponent().standardizedFileURL.path == pluginFolder.standardizedFileURL.path,
                   lower.hasSuffix(".js") {
                    pluginFiles.append(source)
                }
            }
        }
        // 10.2.1: the encryption bridge (mod's img/x.png served for the game's img/x.rpgmvp) is off: on a PC such a
        // file is not used either, and mods like CC_Mod ship plain pictures that their own plugins (ImageReplacer)
        // use only in some scenes. Forcing them in everywhere showed wrong or broken CGs (Karryn's Prison).
        guard engine.isRPGMaker, ModPlan.bridgeEncryption else { return }
        for (key, sources) in files {
            guard let source = sources.last else { continue }
            for alias in ModPlan.cryptoAliases(of: key) where files[alias] == nil && aliases[alias] == nil {
                aliases[alias] = source
            }
        }
    }

    /// Readmes, thumbnails of the OS and the like never go into a game.
    static func isJunk(_ lower: String) -> Bool {
        let name = (lower as NSString).lastPathComponent
        if lower.hasPrefix("__macosx/") || name == ".ds_store" || name == "thumbs.db" || name == "desktop.ini" { return true }
        return false
    }

    static let bridgeEncryption = false

    static let plainToEncrypted: [String: [String]] = ["png": ["rpgmvp", "png_"], "ogg": ["rpgmvo", "ogg_"], "m4a": ["rpgmvm", "m4a_"]]
    static let encryptedToPlain: [String: String] = ["rpgmvp": "png", "png_": "png", "rpgmvo": "ogg", "ogg_": "ogg", "rpgmvm": "m4a", "m4a_": "m4a"]

    static func cryptoAliases(of key: String) -> [String] {
        let ext = (key as NSString).pathExtension
        let stem = (key as NSString).deletingPathExtension
        if let list = plainToEncrypted[ext] { return list.map { stem + "." + $0 } }
        if let plain = encryptedToPlain[ext] {
            // Both encrypted spellings point at the same picture.
            var out = [stem + "." + plain]
            for other in plainToEncrypted[plain] ?? [] where other != ext { out.append(stem + "." + other) }
            return out
        }
        return []
    }

    // MARK: - Serving

    /// The file to serve for a lowercased path relative to the game folder, nil when no mod changes it.
    func resolve(_ key: String) -> String? {
        if engine.isRPGMaker && key == pluginsKey { return nil }
        // Files ModInstaller copied into the game folder are served from there (the game may have changed them).
        if installedAdds.contains(key) { return nil }
        lock.lock()
        let wasWritten = written.contains(key)
        lock.unlock()
        if wasWritten { return nil }
        if let sources = files[key], let top = sources.last {
            if needsMerge(key) {
                if let path = cached(key, sources: sources, make: { self.mergedJSON(key: key, sources: sources) }) { return path }
            }
            if ModPlan.isListFile(key), sources.count > 1 || locate(top.relative) != nil {
                if let path = cached(key, sources: sources, make: { self.mergedLines(sources: sources) }) { return path }
            }
            return top.url.path
        }
        if let source = aliases[key], let key2 = cryptoKey {
            let wantsEncrypted = ModPlan.encryptedToPlain[(key as NSString).pathExtension] != nil
            let isEncrypted = ModPlan.encryptedToPlain[source.url.pathExtension.lowercased()] != nil
            if wantsEncrypted == isEncrypted { return source.url.path }
            return cached(key, sources: [source]) {
                guard let data = try? Data(contentsOf: source.url) else { return nil }
                return wantsEncrypted ? ModPlan.encrypt(data, key: key2) : RPGMakerCrypto.decrypt(data, key: key2)
            }
        }
        return nil
    }

    var overlay: (String) -> String? { { [self] key in resolve(key) } }

    /// The scheme handler reports every file the game writes, deletes or moves (lowercased, relative to the game
    /// folder). A file a mod changes that the game then writes belongs to the game from then on.
    func noteWritten(_ key: String) {
        guard files[key] != nil || aliases[key] != nil else { return }
        lock.lock()
        let isNew = written.insert(key).inserted
        let list = Array(written)
        lock.unlock()
        guard isNew else { return }
        try? FileManager.default.createDirectory(at: writtenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(list.sorted()).write(to: writtenURL, options: .atomic)
    }

    /// Load lists that several mods each ship a copy of (mods.txt of RPG Maker mod loaders): every mod's lines count.
    static func isListFile(_ key: String) -> Bool {
        let name = (key as NSString).lastPathComponent
        return name == "mods.txt" || name == "modlist.txt" || name == "load_order.txt"
    }

    /// The game's lines, then each mod's new lines; a JSON line with a "name" replaces the line of the same name.
    private func mergedLines(sources: [ModSource]) -> Data? {
        var lines: [String] = []
        if let top = sources.last, let game = locate(top.relative), let text = ModPlan.readLines(game) { lines = text }
        func name(_ line: String) -> String? {
            guard let data = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t,")).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["name"] as? String
        }
        for source in sources {
            guard let text = ModPlan.readLines(source.url) else { return nil }
            for line in text where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if lines.contains(line) { continue }
                if let n = name(line), let index = lines.firstIndex(where: { name($0) == n }) {
                    lines[index] = line
                } else {
                    lines.append(line)
                }
            }
        }
        return lines.joined(separator: "\n").data(using: .utf8)
    }

    private static func readLines(_ url: URL) -> [String]? {
        guard let data = try? Data(contentsOf: url), data.count < 2_000_000 else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private func needsMerge(_ key: String) -> Bool {
        guard engine.isRPGMaker, key.hasSuffix(".json"), key.hasPrefix(prefix + "data/") else { return false }
        guard let relative = files[key]?.last?.relative else { return false }
        return locate(relative) != nil
    }

    /// Generated files live in Caches, named after the sources and their dates, so a plan made later (the local
    /// server, a restart) reuses them and a changed mod makes a new one.
    private func cached(_ key: String, sources: [ModSource], make: () -> Data?) -> String? {
        var stamp = key
        for source in sources {
            let values = try? source.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            stamp += "|\(source.url.path)|\(values?.fileSize ?? 0)|\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        }
        if engine.isRPGMaker, let gameFile = files[key]?.last.flatMap({ locate($0.relative) }) {
            let values = try? gameFile.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            stamp += "|game \(values?.fileSize ?? 0)|\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        }
        let name = String(format: "%016llx", ModPlan.fnv(stamp)) + "." + (key as NSString).pathExtension
        let url = ModPlan.cacheFolder(gameID).appendingPathComponent(name)
        lock.lock()
        defer { lock.unlock() }
        if let path = generated[key], FileManager.default.fileExists(atPath: path) { return path }
        if FileManager.default.fileExists(atPath: url.path) {
            generated[key] = url.path
            return url.path
        }
        guard let data = make() else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        generated[key] = url.path
        return url.path
    }

    static func cacheFolder(_ id: UUID) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("ModCache/\(id.uuidString)", isDirectory: true)
    }

    static func fnv(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    /// The game's own file for a mod path (any letter case), nil when the game has none.
    func locate(_ relative: String) -> URL? {
        lock.lock()
        if let known = located[relative.lowercased()] {
            lock.unlock()
            return known
        }
        lock.unlock()
        var found = ModPlan.locate(relative, in: base)
        let gameRelative = (entryFolder.isEmpty ? relative : entryFolder + "/" + relative).lowercased()
        if found != nil, installedAdds.contains(gameRelative) { found = nil }
        lock.lock()
        located[relative.lowercased()] = found
        lock.unlock()
        return found
    }

    static func locate(_ relative: String, in base: URL) -> URL? {
        let fm = FileManager.default
        let direct = base.appendingPathComponent(relative)
        if fm.fileExists(atPath: direct.path) { return direct }
        var current = base
        for part in relative.split(separator: "/").map(String.init) {
            let names = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            guard let match = names.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) else { return nil }
            current = current.appendingPathComponent(match)
        }
        return current
    }

    // MARK: - Encryption

    static let header: [UInt8] = [0x52, 0x50, 0x47, 0x4D, 0x56, 0, 0, 0, 0, 0x03, 0x01, 0, 0, 0, 0, 0]

    /// RPG Maker MV/MZ asset encryption: the header, then the file with its first 16 bytes XORed with the key.
    static func encrypt(_ data: Data, key: [UInt8]) -> Data? {
        guard key.count >= 16 else { return nil }
        var body = [UInt8](data)
        for i in 0..<min(16, body.count) { body[i] ^= key[i] }
        var out = Data(header)
        out.append(contentsOf: body)
        return out
    }

    // MARK: - JSON merge

    private func mergedJSON(key: String, sources: [ModSource]) -> Data? {
        guard let top = sources.last, let gameFile = locate(top.relative),
              let baseData = try? Data(contentsOf: gameFile), baseData.count < 60_000_000,
              let baseObject = try? JSONSerialization.jsonObject(with: baseData, options: [.fragmentsAllowed]) else { return nil }
        var current: Any = baseObject
        for source in sources {
            guard let data = try? Data(contentsOf: source.url), data.count < 60_000_000,
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                // A mod file that isn't JSON (or is broken) replaces the file as it is.
                return nil
            }
            current = ModPlan.merge(base: baseObject, mod: object, current: current)
        }
        return try? JSONSerialization.data(withJSONObject: current, options: [.fragmentsAllowed])
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        default: return (a! as AnyObject).isEqual(b! as AnyObject)
        }
    }

    /// Event command lists and move routes change as a whole: mixing two mods' commands would make nonsense.
    static func isAtomic(_ array: [Any]) -> Bool {
        guard let first = array.first(where: { !($0 is NSNull) }) as? [String: Any] else { return false }
        return first["code"] != nil && (first["parameters"] != nil || first["indent"] != nil)
    }

    /// Three-way merge: what the mod changed against the game's file goes into `current` (the game plus every mod
    /// before it); what the mod left as the game had it stays as it is in `current`.
    static func merge(base: Any?, mod: Any, current: Any?) -> Any {
        if let base, same(base, mod) { return current ?? mod }
        if let m = mod as? [String: Any], let c = current as? [String: Any] {
            let b = base as? [String: Any] ?? [:]
            var out = c
            for (k, v) in m {
                out[k] = merge(base: b[k], mod: v, current: c[k])
            }
            return out
        }
        if let m = mod as? [Any], let c = current as? [Any], !isAtomic(m), !isAtomic(c) {
            let b = base as? [Any] ?? []
            var out = c
            for i in 0..<m.count {
                let bv: Any? = i < b.count ? b[i] : nil
                let cv: Any? = i < out.count ? out[i] : nil
                let value = merge(base: bv, mod: m[i], current: cv)
                if i < out.count {
                    out[i] = value
                } else {
                    while out.count < i { out.append(NSNull()) }
                    out.append(value)
                }
            }
            return out
        }
        return mod
    }

    // MARK: - Plugins (RPG Maker)

    var changesPlugins: Bool { !pluginLists.isEmpty || !pluginFiles.isEmpty }

    /// The game's plugin list with every mod's plugins.js and plugin file merged in.
    func mergePlugins(_ gameList: [[String: Any]]) -> [[String: Any]] {
        var list = gameList
        for source in pluginLists {
            guard let text = try? String(contentsOf: source.url, encoding: .utf8),
                  let modList = ModPlan.parsePluginList(text) else { continue }
            var previous: String?
            for entry in modList {
                guard let name = entry["name"] as? String else { continue }
                defer { previous = name }
                let original = gameList.first { ($0["name"] as? String) == name }
                if let index = list.firstIndex(where: { ($0["name"] as? String) == name }) {
                    if let original, ModPlan.same(original, entry) { continue }
                    list[index] = (ModPlan.merge(base: original, mod: entry, current: list[index]) as? [String: Any]) ?? entry
                } else {
                    let at = previous.flatMap { p in list.firstIndex { ($0["name"] as? String) == p } }.map { $0 + 1 } ?? list.count
                    list.insert(entry, at: at)
                }
            }
        }
        for source in pluginFiles {
            let name = (source.url.lastPathComponent as NSString).deletingPathExtension
            guard !list.contains(where: { ($0["name"] as? String) == name }) else { continue }
            let text = (try? String(contentsOf: source.url, encoding: .utf8)) ?? ""
            let header = ModPlan.pluginHeader(text)
            let entry: [String: Any] = ["name": name, "status": true,
                                        "description": header.description.isEmpty ? "Mod added in NexPlay" : header.description,
                                        "parameters": header.parameters]
            var at = list.count
            if let after = header.after.compactMap({ a in list.firstIndex { ($0["name"] as? String) == a } }).max() {
                at = after + 1
            }
            if let before = header.before.compactMap({ b in list.firstIndex { ($0["name"] as? String) == b } }).min(), before < at {
                at = before
            }
            list.insert(entry, at: at)
        }
        return list
    }

    static func parsePluginList(_ text: String) -> [[String: Any]]? {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return list.compactMap { $0 as? [String: Any] }
    }

    struct PluginHeader {
        var description = ""
        var parameters: [String: String] = [:]
        var after: [String] = []
        var before: [String] = []
    }

    /// The first /*: ... */ block of a plugin: @plugindesc, top-level @param defaults, @base/@orderAfter/@orderBefore.
    static func pluginHeader(_ text: String) -> PluginHeader {
        var header = PluginHeader()
        guard let open = text.range(of: "/*:") else { return header }
        let rest = text[open.upperBound...]
        let close = rest.range(of: "*/")?.lowerBound ?? rest.endIndex
        let block = rest[..<close]
        var current: String?
        for raw in block.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("*") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("@") else { continue }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let tag = parts[0].lowercased()
            let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            switch tag {
            case "@plugindesc":
                if header.description.isEmpty { header.description = value }
            case "@param":
                current = value
                if !value.isEmpty, header.parameters[value] == nil { header.parameters[value] = "" }
            case "@default":
                if let current { header.parameters[current] = value }
            case "@base", "@orderafter":
                if !value.isEmpty { header.after.append(value) }
            case "@orderbefore":
                if !value.isEmpty { header.before.append(value) }
            default:
                break
            }
        }
        return header
    }

    // MARK: - Ren'Py

    /// Files under game/ the mods bring, path inside game/ -> file (highest priority wins).
    func renpyFiles() -> [(relative: String, url: URL)] {
        let lead = prefix + "game/"
        var out: [(relative: String, url: URL)] = []
        for (key, sources) in files where key.hasPrefix(lead) {
            guard let top = sources.last else { continue }
            let relative = String(top.relative.dropFirst("game/".count))
            if !relative.isEmpty { out.append((relative, top.url)) }
            _ = key
        }
        return out.sorted { $0.relative < $1.relative }
    }

    // MARK: - Games that read from disk

    /// Path relative to the game folder (lowercased) -> (path to write, mod file), for ModInstaller.
    func installFiles(addsOnly: Bool = false) -> [String: (relative: String, url: URL)] {
        var out: [String: (relative: String, url: URL)] = [:]
        for (key, sources) in files {
            guard let top = sources.last else { continue }
            // Web games: only files the game doesn't have go into its folder (so the game's own mod loader, folder
            // listings and fs calls see them, as on a PC); replaced and merged files stay served by the overlay.
            if addsOnly && locate(top.relative) != nil { continue }
            let relative = entryFolder.isEmpty ? top.relative : entryFolder + "/" + top.relative
            out[key] = (relative, top.url)
        }
        return out
    }

    /// XP/VX/Ace: Ruby that loads the script mods once every game script is defined (first rgss_main, Graphics.freeze
    /// or Graphics.update, whichever comes first). Ruby 1.8 compatible. nil when there are none.
    func rubyScript() -> String? {
        guard !scripts.isEmpty else { return nil }
        let list = scripts.map { "'" + $0.url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'" }
        return """
        # Written by NexPlay: script mods of this game, loaded after the game's own scripts.
        module NexPlayMods
          FILES = [\(list.joined(separator: ", "))]
          @done = false
          def self.load_all
            return if @done
            @done = true
            FILES.each do |path|
              begin
                code = File.open(path, 'rb') { |io| io.read }
                code.force_encoding('UTF-8') if code.respond_to?(:force_encoding)
                code = code.sub(/\\A\\xEF\\xBB\\xBF/n, '') rescue code
                eval(code, TOPLEVEL_BINDING, File.basename(path))
                puts "[nexplay] mod script loaded: " + File.basename(path)
              rescue Exception => error
                puts "[nexplay] mod script " + File.basename(path) + " failed: " + error.message.to_s
              end
            end
          end
        end
        module Kernel
          if method_defined?(:rgss_main) || private_method_defined?(:rgss_main)
            alias nexplay_mods_rgss_main rgss_main
            def rgss_main(*args, &block)
              NexPlayMods.load_all
              nexplay_mods_rgss_main(*args, &block)
            end
          end
        end
        module Graphics
          class << self
            alias nexplay_mods_freeze freeze
            def freeze(*args)
              NexPlayMods.load_all
              nexplay_mods_freeze(*args)
            end
            alias nexplay_mods_update update
            def update(*args)
              NexPlayMods.load_all
              nexplay_mods_update(*args)
            end
          end
        end

        """
    }

    /// Writes the script for mkxp.json's preloadScript; nil when the game has no script mods.
    static func rubyScriptFile(for game: Game) -> String? {
        guard game.engine.isRuby, let plan = make(for: game), let text = plan.rubyScript() else { return nil }
        let url = Paths.support.appendingPathComponent("mkxp-mods-\(game.id.uuidString).rb")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            AppLog.log("mods: \(plan.scripts.count) script mod(s) load after the game's scripts")
            return url.path
        } catch {
            return nil
        }
    }

    // MARK: - Reports

    func reports() -> [String: ModReport] {
        var out: [String: ModReport] = [:]
        for mod in mods { out[mod.id] = ModReport() }
        for (key, sources) in files {
            guard let top = sources.last else { continue }
            let mergedFile = sources.count > 1 && needsMerge(key)
            let exists = locate(top.relative) != nil
            for source in sources {
                var report = out[source.modID] ?? ModReport()
                if exists {
                    report.replaces += 1
                } else {
                    report.adds += 1
                    let parent = (source.relative as NSString).deletingLastPathComponent
                    if !parent.isEmpty, locate(parent) != nil { report.addsIntoGameFolders += 1 }
                }
                if report.firstFiles.count < 400 { report.firstFiles.append(source.relative) }
                if mergedFile || (needsMerge(key) && exists) {
                    report.merged.append(source.relative)
                } else if source.modID != top.modID {
                    report.overriddenBy[top.modName, default: 0] += 1
                }
                out[source.modID] = report
            }
            if !mergedFile {
                for source in sources where source.modID != top.modID {
                    out[top.modID]?.overrides[source.modName, default: 0] += 1
                }
            }
        }
        for (alias, source) in aliases where files[alias] == nil {
            _ = alias
            out[source.modID]?.converted += 1
        }
        for (id, count) in saveCounts { out[id]?.saves = count }
        for source in scripts { out[source.modID]?.scripts += 1 }
        for source in pluginFiles { out[source.modID]?.plugins.append((source.url.lastPathComponent as NSString).deletingPathExtension) }
        for source in pluginLists { out[source.modID]?.changesPluginList = true }
        for id in Array(out.keys) {
            // Each encrypted picture has two aliases (MV and MZ spelling): count pictures, not names.
            if let count = out[id]?.converted { out[id]?.converted = count / 2 + count % 2 }
        }
        return out
    }

    /// Game log lines at game start.
    func summary() -> [String] {
        let all = reports()
        var lines: [String] = []
        for (index, mod) in mods.enumerated() {
            guard let report = all[mod.id] else { continue }
            var line = "mod #\(index + 1) \(mod.name)\(mod.isGlobal ? " (global)" : ""): \(report.kind), \(report.replaces) replace, \(report.adds) new"
            if !report.merged.isEmpty { line += ", \(report.merged.count) merged (\(report.merged.prefix(3).joined(separator: ", ")))" }
            if report.converted > 0 { line += ", \(report.converted) converted to the game's encryption" }
            if !report.plugins.isEmpty { line += ", plugins \(report.plugins.joined(separator: ", "))" }
            if report.changesPluginList { line += ", merges its plugins.js" }
            if report.scripts > 0 { line += ", \(report.scripts) script(s)" }
            if report.saves > 0 { line += ", \(report.saves) save files left out (Mods › Use Saves)" }
            if !report.overriddenBy.isEmpty {
                line += "; loses \(report.overriddenBy.values.reduce(0, +)) file(s) to " + report.overriddenBy.keys.sorted().joined(separator: ", ")
            }
            if report.looksUnrelated {
                line += ". None of its files is in the game: check the mod is for this game (first file: \(report.firstFiles.first ?? "-"))"
            }
            lines.append(line)
        }
        return lines
    }
}

/// Mods for games that read their files from disk: copied into the game folder before the game starts, the game's
/// own files kept in <game>/.nexplay-mods/originals and put back when the mod is turned off, removed or reordered.
enum ModInstaller {
    private struct Installed: Codable {
        var relative: String
        var source: String
        var size: Int
        var date: Double
        var hadOriginal: Bool
    }

    /// Files put in where the game had none, lowercased and relative to the game folder.
    static func installedAdds(_ game: Game) -> Set<String> {
        let url = stateFolder(game).appendingPathComponent("installed.json")
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode([String: Installed].self, from: data) else { return [] }
        return Set(state.filter { !$0.value.hadOriginal }.map { $0.key })
    }

    private static func stateFolder(_ game: Game) -> URL {
        Paths.folder(for: game).appendingPathComponent(".nexplay-mods", isDirectory: true)
    }

    /// Brings the game folder in line with the mods. Safe to repeat. Web games (addsOnly) get only the files the game
    /// doesn't have; games that read from disk get every file.
    static func sync(game: Game, install: Bool, addsOnly: Bool = false, onWindows: Bool = false) {
        let fm = FileManager.default
        let root = Paths.folder(for: game)
        let folder = stateFolder(game)
        let stateURL = folder.appendingPathComponent("installed.json")
        let originals = folder.appendingPathComponent("originals", isDirectory: true)
        var state: [String: Installed] = [:]
        if let data = try? Data(contentsOf: stateURL), let decoded = try? JSONDecoder().decode([String: Installed].self, from: data) {
            state = decoded
        }
        var desired: [String: (relative: String, url: URL)] = [:]
        if install, let plan = ModPlan.make(for: game) {
            for (_, file) in plan.installFiles(addsOnly: addsOnly) { desired[file.relative.lowercased()] = file }
        }
        // 12.2.2: NexPlay's script in the page of an NW.js game on the Windows engine (GameScriptLink.swift): the repairs
        // for RPG Maker games (12.3.0) and, while Test Link is on, its questions.
        if install, onWindows, let page = GameScriptLink.page(of: game), GameScriptLink.isNeeded(for: game, page: page) {
            let key = page.lowercased()
            let saved = originals.appendingPathComponent(state[key]?.relative ?? page)
            let original = desired[key]?.url ?? (state[key]?.hadOriginal == true ? saved : root.appendingPathComponent(page))
            for file in GameScriptLink.files(for: game, page: page, original: original) { desired[file.relative.lowercased()] = file }
        }
        if state.isEmpty && desired.isEmpty { return }
        var restored = 0
        var installed = 0
        // Put back what is no longer wanted, or now comes from another mod.
        for (key, entry) in state where desired[key] == nil || desired[key]?.url.path != entry.source {
            let target = ModPlan.locate(entry.relative, in: root) ?? root.appendingPathComponent(entry.relative)
            try? fm.removeItem(at: target)
            if entry.hadOriginal {
                let saved = originals.appendingPathComponent(entry.relative)
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: saved, to: target)
            }
            state[key] = nil
            restored += 1
        }
        for (key, file) in desired {
            let values = try? file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            let date = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            if let entry = state[key], entry.size == size, entry.date == date,
               fm.fileExists(atPath: (ModPlan.locate(entry.relative, in: root) ?? root.appendingPathComponent(entry.relative)).path) {
                continue
            }
            let existing = ModPlan.locate(file.relative, in: root)
            let target = existing ?? root.appendingPathComponent(file.relative)
            let relative = existing.map { GameScanner.relativePath(of: $0, in: root) } ?? file.relative
            var hadOriginal = state[key]?.hadOriginal ?? false
            if state[key] == nil, let existing {
                let saved = originals.appendingPathComponent(relative)
                do {
                    try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: saved)
                    try fm.moveItem(at: existing, to: saved)
                    hadOriginal = true
                } catch {
                    AppLog.log("mods: couldn't set aside \(relative): \(error.localizedDescription); skipped")
                    continue
                }
            }
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.copyItem(at: file.url, to: target)
                state[key] = Installed(relative: relative, source: file.url.path, size: size, date: date, hadOriginal: hadOriginal)
                installed += 1
            } catch {
                AppLog.log("mods: couldn't copy \(relative): \(error.localizedDescription)")
                if hadOriginal && state[key] == nil {
                    try? fm.moveItem(at: originals.appendingPathComponent(relative), to: target)
                }
            }
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if state.isEmpty {
                try? fm.removeItem(at: folder)
            } else {
                try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
            }
        } catch {
            AppLog.log("mods: couldn't record the installed files: \(error.localizedDescription)")
        }
        if installed > 0 || restored > 0 {
            AppLog.log("mods: \(game.name): \(installed) file(s) put in, \(restored) game file(s) put back")
        }
    }
}

extension ModPlan {
    /// A PIXI/TexturePacker sprite sheet (.json with frames and meta.image) whose picture isn't beside it.
    static func sheetMissingPicture(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize, size < 8_000_000,
              let data = try? Data(contentsOf: url), data.first == UInt8(ascii: "{"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["frames"] != nil, let meta = object["meta"] as? [String: Any],
              let image = meta["image"] as? String, !image.isEmpty, !image.contains("://") else { return false }
        let picture = url.deletingLastPathComponent().appendingPathComponent(image)
        return !FileManager.default.fileExists(atPath: picture.path)
    }
}

/// 10.2.5: before 10.2.4 the NW.js shim wrote a Blob as the 13 characters "[object Blob]". Games and mods that save
/// pictures they made (FastCutIns' sprite sheets in Karryn's Prison) were left with broken pictures and a cache that
/// says they are done, so no CG showed. Once per game: such files are deleted, and so is FastCutIns' conversion
/// cache (.fast-cut-ins), so the game makes them again.
enum BrokenWriteRepair {
    /// 10.5.3: Karryn's Prison started hanging in Scene_Boot (2 minutes at 10 FPS, then out of memory, every start)
    /// after 10.4.2's crashes interrupted FastCutIns while it was writing its sprite sheets. Once per game: if
    /// FastCutIns output is present (`.fast-cut-ins` caches, `karryn_fast` folders), all of it is removed so
    /// FastCutIns builds it again from the game's own pictures, the way the first start after 10.2.6 did.
    static func resetFastCutInsOnce(game: Game) {
        let key = "fastCutInsReset3-\(game.id.uuidString)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let fm = FileManager.default
        let root = Paths.folder(for: game)
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var remove: [URL] = []
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > 300_000 { break }
            let name = url.lastPathComponent
            if name == ".nexplay-mods" { walker.skipDescendants(); continue }
            if name == ".fast-cut-ins" { remove.append(url); continue }
            if name == "karryn_fast", (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                remove.append(url)
                walker.skipDescendants()
            }
        }
        guard remove.contains(where: { $0.lastPathComponent == ".fast-cut-ins" }) else { return }
        for url in remove { try? fm.removeItem(at: url) }
        AppLog.log("repair: \(game.name): removed FastCutIns' sprite sheets and caches (\(remove.count) items) left half-written by crashes; FastCutIns builds them again")
    }

    /// 10.5.3: what the game's mods folders hold at start (count and size of the biggest), in the app log, so a slow
    /// or crashing start can be traced to a folder that grew.
    static func logFolders(game: Game) {
        let fm = FileManager.default
        let root = Paths.folder(for: game)
        var mods: [URL] = []
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            var seen = 0
            for case let url as URL in walker {
                seen += 1
                if seen > 20_000 { break }
                if url.lastPathComponent == ".nexplay-mods" { walker.skipDescendants(); continue }
                if url.lastPathComponent.lowercased() == "mods",
                   (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    mods.append(url)
                    walker.skipDescendants()
                }
            }
        }
        for folder in mods.prefix(3) {
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            var rows: [(String, Int, Int64)] = []
            var totalFiles = 0
            var totalBytes: Int64 = 0
            for child in children {
                var files = 0
                var bytes: Int64 = 0
                if let walker = fm.enumerator(at: child, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                    for case let url as URL in walker {
                        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                              values.isRegularFile == true else { continue }
                        files += 1
                        bytes += Int64(values.fileSize ?? 0)
                        if files > 200_000 { break }
                    }
                }
                totalFiles += files
                totalBytes += bytes
                rows.append((child.lastPathComponent, files, bytes))
            }
            rows.sort { $0.2 > $1.2 }
            let top = rows.prefix(6).map { "\($0.0) \($0.1) files \($0.2 >> 20) MB" }.joined(separator: ", ")
            AppLog.log("folders: \(game.name) \(folder.lastPathComponent)/: \(totalFiles) files \(totalBytes >> 20) MB; biggest: \(top)")
        }
    }

    static func runOnce(game: Game) {
        // v2 (10.2.6): also sprite sheets whose picture was never written (the shim's WriteStream.close() did nothing).
        let key = "brokenWriteRepair2-\(game.id.uuidString)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let fm = FileManager.default
        let root = Paths.folder(for: game)
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return }
        var broken: [URL] = []
        var caches: [URL] = []
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > 300_000 { break }
            let name = url.lastPathComponent
            if name == ".nexplay-mods" { walker.skipDescendants(); continue }
            if name == ".fast-cut-ins" { caches.append(url); continue }
            let ext = url.pathExtension.lowercased()
            if ext == "json", ModPlan.sheetMissingPicture(url) {
                broken.append(url)
                continue
            }
            guard ["png", "webp", "jpg", "jpeg", "json", "rpgmvp", "png_"].contains(ext),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize, size <= 64 else { continue }
            if let data = try? Data(contentsOf: url), String(decoding: data, as: UTF8.self).hasPrefix("[object ") {
                broken.append(url)
            }
        }
        guard !broken.isEmpty else { return }
        for url in broken { try? fm.removeItem(at: url) }
        for url in caches { try? fm.removeItem(at: url) }
        AppLog.log("repair: \(game.name): removed \(broken.count) broken file(s) written before 10.2.4 and \(caches.count) FastCutIns cache file(s); the game makes them again")
    }
}
