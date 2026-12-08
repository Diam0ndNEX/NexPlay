import Foundation
import WebKit

/// Per-game web data stores. On iOS 17+ every game gets its own persistent store,
/// so clearing one game never touches another. On iOS 16 all games share the default store.
enum DataStores {
    @MainActor static func store(for game: Game) -> WKWebsiteDataStore {
        if #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: game.id)
        }
        return WKWebsiteDataStore.default()
    }

    @MainActor static func wipe(for game: Game) async {
        if #available(iOS 17.0, *) {
            // 10.1.7: WebKit's WKWebsiteDataStore.remove(forIdentifier:) stopped the app on the owner's iPad every time
            // (12-03 and twice on 12-08, also right after a fresh launch with no game open), so it is not called any
            // more. The store is a folder of its own (Library/WebKit/WebsiteDataStore/<id>); NexPlay removes that
            // folder itself, off the main thread. No web view of a deleted game is open at this point.
            let removed = await Task.detached(priority: .userInitiated) { removeStoreFolders(for: game.id) }.value
            AppLog.log("delete: web data of \(game.name): \(removed == 0 ? "none found" : "\(removed) folder(s) removed")")
        } else {
            let store = WKWebsiteDataStore.default()
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            let records = await store.dataRecords(ofTypes: types)
            let mine = records.filter { $0.displayName == game.host }
            if !mine.isEmpty { await store.removeData(ofTypes: types, for: mine) }
        }
    }

    /// The folders WebKit keeps a per-game store in (the id in upper and lower case, under Library/WebKit and
    /// Library/WebKit/<bundle id>). Returns how many were removed.
    nonisolated static func storeParents() -> [URL] {
        let fm = FileManager.default
        guard let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return [] }
        let webKit = library.appendingPathComponent("WebKit", isDirectory: true)
        var parents = [webKit.appendingPathComponent("WebsiteDataStore", isDirectory: true)]
        if let bundle = Bundle.main.bundleIdentifier {
            parents.append(webKit.appendingPathComponent(bundle, isDirectory: true)
                .appendingPathComponent("WebsiteDataStore", isDirectory: true))
        }
        return parents
    }

    /// 10.1.8: per-game store folders whose game is no longer in the library (left by deletes that skipped
    /// the web data step). Only folders named with a UUID are considered.
    nonisolated static func leftoverStoreFolders(keeping ids: Set<UUID>) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        for parent in storeParents() {
            let items = (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            for url in items {
                guard let id = UUID(uuidString: url.lastPathComponent), !ids.contains(id) else { continue }
                result.append(url)
            }
        }
        return result
    }

    nonisolated static func removeStoreFolders(for id: UUID) -> Int {
        let fm = FileManager.default
        let parents = storeParents()
        var removed = 0
        for parent in parents {
            for name in Set([id.uuidString, id.uuidString.lowercased()]) {
                let folder = parent.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: folder.path), (try? fm.removeItem(at: folder)) != nil { removed += 1 }
            }
        }
        return removed
    }
}

struct RestoreResult: Decodable {
    let restoredKeys: Int
    let restoredRecords: Int
    let skipped: [String]
}

struct MigrationResult: Decodable {
    let ok: Bool
    let written: [String]
    let log: [String]
}

enum SaveToolsError: LocalizedError {
    case badResult
    var errorDescription: String? { "The page returned something unexpected." }
}

/// Backs up, restores and clears a game's localStorage and IndexedDB by running JavaScript in its web view.
/// RPG Maker MV keeps saves in localStorage; MZ keeps them in IndexedDB. (In NW.js mode they are files: see SaveArchive.)
enum SaveTools {
    private static let helpers = #"""
    const wrap = (r) => new Promise((res, rej) => { r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); });
    const openDB = (name) => new Promise((res, rej) => {
        const r = indexedDB.open(name);
        r.onsuccess = () => res(r.result);
        r.onerror = () => rej(r.error);
        r.onblocked = () => rej(new Error('blocked'));
    });
    const done = (tx) => new Promise((res, rej) => { tx.oncomplete = res; tx.onerror = () => rej(tx.error); tx.onabort = () => rej(tx.error); });
    const listDBs = async () => (indexedDB.databases ? await indexedDB.databases() : []).filter(d => d.name);
    """#

    private static let exportScript = helpers + #"""
    const hasBinary = (v, depth) => {
        if (v instanceof Blob || v instanceof ArrayBuffer || ArrayBuffer.isView(v)) return true;
        if (depth <= 0 || v === null || typeof v !== 'object') return false;
        for (const k of Object.keys(v).slice(0, 50)) { if (hasBinary(v[k], depth - 1)) return true; }
        return false;
    };
    const out = { format: 'nexplay-saves', version: 1, exportedAt: new Date().toISOString(), localStorage: {}, indexedDB: [], binaryRecords: 0 };
    for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); out.localStorage[k] = localStorage.getItem(k); }
    for (const info of await listDBs()) {
        try {
            const db = await openDB(info.name);
            const entry = { name: info.name, version: db.version, stores: [] };
            for (const storeName of Array.from(db.objectStoreNames)) {
                const store = db.transaction(storeName, 'readonly').objectStore(storeName);
                const keys = await wrap(store.getAllKeys());
                const values = await wrap(store.getAll());
                for (const v of values) { if (hasBinary(v, 2)) out.binaryRecords++; }
                entry.stores.push({ name: storeName, keyPath: store.keyPath, autoIncrement: store.autoIncrement, keys, values });
            }
            db.close();
            out.indexedDB.push(entry);
        } catch (e) {
            out.indexedDB.push({ name: info.name, error: String(e) });
        }
    }
    return JSON.stringify(out);
    """#

    private static let restoreScript = helpers + #"""
    const data = JSON.parse(payload);
    if (data.format !== 'nexplay-saves' && data.format !== 'nexhtml-saves') throw new Error('This is not a NexPlay backup file.');
    let restoredKeys = 0, restoredRecords = 0;
    const skipped = [];
    for (const [k, v] of Object.entries(data.localStorage || {})) { localStorage.setItem(k, v); restoredKeys++; }
    const existing = new Set((await listDBs()).map(d => d.name));
    for (const info of (data.indexedDB || [])) {
        if (info.error || !existing.has(info.name)) { skipped.push(info.name); continue; }
        const db = await openDB(info.name);
        for (const s of info.stores) {
            if (!db.objectStoreNames.contains(s.name)) continue;
            const tx = db.transaction(s.name, 'readwrite');
            const store = tx.objectStore(s.name);
            const inline = store.keyPath !== null && store.keyPath !== undefined;
            for (let i = 0; i < s.values.length; i++) {
                if (inline) store.put(s.values[i]); else store.put(s.values[i], s.keys[i]);
                restoredRecords++;
            }
            await done(tx);
        }
        db.close();
    }
    return JSON.stringify({ restoredKeys, restoredRecords, skipped });
    """#

    private static let clearScript = helpers + #"""
    localStorage.clear();
    sessionStorage.clear();
    for (const info of await listDBs()) {
        await new Promise((res) => {
            const r = indexedDB.deleteDatabase(info.name);
            r.onsuccess = res; r.onerror = res; r.onblocked = res;
        });
    }
    return 'ok';
    """#

    /// Copies browser-mode saves into save/ files through the NW.js shim's fs. Never deletes the old data and never
    /// replaces a save file that already exists. MV: localStorage "RPG Global", "RPG Config", "RPG File<N>" →
    /// save/global.rpgsave, config.rpgsave, file<N>.rpgsave. MZ: localforage keys "rmmzsave.<gameId>.<name>" in
    /// IndexedDB → save/<name>.rmmzsave. The stored strings are written unchanged (same format as the files).
    private static let migrationScript = helpers + #"""
    const out = { ok: false, written: [], log: [] };
    if (typeof window.require !== 'function') { out.log.push('no NW.js shim on this page'); return JSON.stringify(out); }
    const fs = window.require('fs');
    const ext = engine === 'mz' ? '.rmmzsave' : '.rpgsave';
    const write = (name, value) => {
        const file = name + ext;
        if (typeof value !== 'string') { out.log.push('skipped ' + file + ': not text'); return; }
        try {
            if (fs.existsSync('/save/' + file)) { out.log.push('kept existing ' + file); return; }
            fs.writeFileSync('/save/' + file, value);
            out.written.push(file);
            out.log.push('migrated ' + file);
        } catch (e) {
            out.log.push('failed ' + file + ': ' + e.message);
        }
    };
    if (engine === 'mv') {
        for (let i = 0; i < localStorage.length; i++) {
            const k = localStorage.key(i);
            let m;
            if (k === 'RPG Global') write('global', localStorage.getItem(k));
            else if (k === 'RPG Config') write('config', localStorage.getItem(k));
            else if ((m = /^RPG File(\d+)$/.exec(k))) write('file' + m[1], localStorage.getItem(k));
        }
    } else {
        for (const info of await listDBs()) {
            try {
                const db = await openDB(info.name);
                for (const storeName of Array.from(db.objectStoreNames)) {
                    const store = db.transaction(storeName, 'readonly').objectStore(storeName);
                    const keys = await wrap(store.getAllKeys());
                    const values = await wrap(store.getAll());
                    for (let i = 0; i < keys.length; i++) {
                        const m = /^rmmzsave\.[^.]*\.(.+)$/.exec(String(keys[i]));
                        if (m) write(m[1], values[i]);
                    }
                }
                db.close();
            } catch (e) {
                out.log.push('could not read database ' + info.name + ': ' + e);
            }
        }
    }
    out.ok = true;
    return JSON.stringify(out);
    """#

    @MainActor
    private static func run(_ script: String, arguments: [String: Any] = [:], in webView: WKWebView) async throws -> String {
        let value = try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
        guard let string = value as? String else { throw SaveToolsError.badResult }
        return string
    }

    /// Returns the backup file contents and how many IndexedDB records hold binary data that JSON cannot carry.
    @MainActor
    static func exportBackup(from webView: WKWebView) async throws -> (data: Data, binaryRecords: Int) {
        let json = try await run(exportScript, in: webView)
        let data = Data(json.utf8)
        let binary = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["binaryRecords"] as? Int ?? 0
        return (data, binary)
    }

    @MainActor
    static func restore(_ backup: String, into webView: WKWebView) async throws -> RestoreResult {
        let json = try await run(restoreScript, arguments: ["payload": backup], in: webView)
        return try JSONDecoder().decode(RestoreResult.self, from: Data(json.utf8))
    }

    @MainActor
    static func clearAll(in webView: WKWebView) async throws {
        _ = try await run(clearScript, in: webView)
    }

    /// Copies browser-mode saves into save/ files. `isMZ` picks the MZ (IndexedDB) or MV (localStorage) source.
    @MainActor
    static func migrateBrowserSaves(isMZ: Bool, in webView: WKWebView) async throws -> MigrationResult {
        let json = try await run(migrationScript, arguments: ["engine": isMZ ? "mz" : "mv"], in: webView)
        return try JSONDecoder().decode(MigrationResult.self, from: Data(json.utf8))
    }

    /// Writes backup data to a temp file with a readable name, ready for the share sheet.
    static func writeBackupFile(_ data: Data, gameName: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Paths.safeName(gameName))-saves-\(formatter.string(from: Date())).json")
        try data.write(to: url, options: .atomic)
        return url
    }
}
