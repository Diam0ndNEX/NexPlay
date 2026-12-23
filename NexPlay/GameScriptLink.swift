import Foundation
import WebKit

// 12.2.2: Test Link can ask the running game itself (`/api/script`): the owner's pictures vanish in Karryn's Prison in
// NexPlay's own player and as a Windows game alike, and only the game knows which pictures it holds. Web games answer
// through the web view. NW.js games on the Windows engine get a small script beside their page that reads questions from
// a file; it is put in like a mod (the original page is kept and put back). 12.3.0: the script also holds the repairs of
// GameFixScript.swift, so RPG Maker games on the Windows engine always get it; the questions stay a Test Link matter.
enum GameScriptLink {
    static let folderName = ".nexplay-mods/link"
    private static let scriptName = "nexplay-link.js"

    static func folder(_ game: Game) -> URL {
        Paths.folder(for: game).appendingPathComponent(folderName, isDirectory: true)
    }

    /// The page an NW.js game starts, relative to the game folder; nil for every other Windows game.
    static func page(of game: Game) -> String? {
        guard let program = WindowsGameFiles.program(for: game) else { return nil }
        let root = Paths.folder(for: game)
        let folder = root.appendingPathComponent(program).deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("nw.dll").path),
              let page = NWJSApp.mainPage(in: folder) else { return nil }
        return GameScanner.relativePath(of: page, in: root)
    }

    private static var testLinkOn: Bool { UserDefaults.standard.bool(forKey: SettingsKey.testLink) }

    /// RPG Maker games (their repairs) and, while Test Link is on, every NW.js game.
    static func isNeeded(for game: Game, page: String) -> Bool {
        if testLinkOn { return true }
        let js = Paths.folder(for: game).appendingPathComponent(page).deletingLastPathComponent().appendingPathComponent("js")
        return ["rpg_core.js", "rmmz_core.js", "rpg_windows.js", "plugins.js"].contains {
            FileManager.default.fileExists(atPath: js.appendingPathComponent($0).path)
        }
    }

    /// The files ModInstaller puts into the game: the page with one more script tag, and the script.
    /// `original`: where the page's own version is now.
    static func files(for game: Game, page: String, original: URL) -> [(relative: String, url: URL)] {
        guard let data = try? Data(contentsOf: original), let html = String(data: data, encoding: .utf8),
              let changed = GameLinkScript.page(html, script: scriptName) else { return [] }
        let made = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("GameLink/\(game.id.uuidString)", isDirectory: true)
        let windowsFolder = "C:/NexPlay/\(game.id.uuidString)/\(folderName)"
        let pageURL = made.appendingPathComponent("page.html")
        let scriptURL = made.appendingPathComponent(scriptName)
        do {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder(game), withIntermediateDirectories: true)
            try writeIfChanged(Data(changed.utf8), to: pageURL)
            var script = "// Written by NexPlay; taken out again when the game runs without the Windows engine.\n" + GameFixScript.source
            if testLinkOn { script += "\n" + GameLinkScript.source(folder: windowsFolder) }
            try writeIfChanged(Data(script.utf8), to: scriptURL)
        } catch {
            AppLog.log("test link: couldn't prepare \(game.name)'s page: \(error.localizedDescription)")
            return []
        }
        let slash = page.lastIndex(of: "/")
        let prefix = slash.map { String(page[...$0]) } ?? ""
        return [(relative: page, url: pageURL), (relative: prefix + scriptName, url: scriptURL)]
    }

    /// The date stays when nothing changed, so ModInstaller has nothing to copy.
    private static func writeIfChanged(_ data: Data, to url: URL) throws {
        if let old = try? Data(contentsOf: url), old == data { return }
        try data.write(to: url, options: .atomic)
    }

    /// Asks an NW.js game on the Windows engine; the script in its page answers within half a second.
    /// One question at a time: there is one file for it, and a second question used to wipe out the first (12.3.0).
    @MainActor private static var lastQuestion: Task<String, Never>?

    @MainActor
    static func askWindows(_ game: Game, _ code: String) async -> String {
        let before = lastQuestion
        let question = Task { () -> String in
            _ = await before?.value
            return await askNow(game, code)
        }
        lastQuestion = question
        return await question.value
    }

    private static func askNow(_ game: Game, _ code: String) async -> String {
        let folder = folder(game)
        let id = UUID().uuidString
        let answer = folder.appendingPathComponent("answer.json")
        guard let question = try? JSONSerialization.data(withJSONObject: ["id": id, "code": code]) else { return "error: not text" }
        do {
            try question.write(to: folder.appendingPathComponent("ask.json"), options: .atomic)
        } catch {
            return "error: \(error.localizedDescription)"
        }
        for _ in 0..<150 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let data = try? Data(contentsOf: answer),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               object["id"] as? String == id {
                return object["result"] as? String ?? ""
            }
        }
        return "error: the game didn't answer within 30 seconds"
    }

    @MainActor
    static func ask(_ webView: WKWebView, _ code: String) async -> String {
        do {
            let value = try await webView.callAsyncJavaScript(GameLinkScript.runner, arguments: ["code": code], in: nil, contentWorld: .page)
            return value as? String ?? ""
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }
}
