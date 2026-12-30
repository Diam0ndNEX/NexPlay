import Foundation

// 7.1.0: what a Windows game needs, read from its program's PE header and import table at import time, so NexPlay can
// say before Play whether the Windows runtime is likely to draw it. DXMT translates Direct3D 10/11 to Metal; other
// graphics APIs are less certain. A program that imports a DLL shipped next to it (UnityPlayer.dll, a game engine DLL)
// is judged by that DLL's imports too.

/// The result of a PE scan, kept on the game (`Game.windowsInfo`).
struct WindowsInfo: Codable, Hashable {
    /// 32 or 64; 0 when unknown.
    var bits: Int
    /// The graphics API the game uses: "Direct3D 12", "Direct3D 11", "Direct3D 10", "Direct3D 9", "Direct3D 8",
    /// "Vulkan", "OpenGL", "DirectDraw", "GDI" or "Unknown".
    var api: String
    /// A .NET program (CLR header).
    var dotNet: Bool
    /// An engine recognised from the folder (Unity, Godot, GameMaker, Unreal, RPG Maker 2000/2003, ...), or nil.
    var engine: String?

    enum Outlook: String { case likely, uncertain, unlikely }

    var outlook: Outlook {
        switch api {
        // 12.1.0: seen running at 60 frames per second on the owner's iPad: Direct3D 9 and 11, OpenGL, SDL; 32 and 64 bits.
        case "Direct3D 11", "Direct3D 10", "Direct3D 9", "OpenGL", "SDL": return .likely
        case "DirectDraw", "GDI", "Direct3D 8": return .unlikely
        default: return .uncertain
        }
    }

    /// 12.4.0: once the game was played for two minutes the guess is over.
    func summary(played: TimeInterval) -> String {
        guard played >= Self.provenAfter else { return summary }
        return summary.replacingOccurrences(of: "Should work", with: "Runs").replacingOccurrences(of: "Uncertain", with: "Runs")
            .replacingOccurrences(of: "Unlikely", with: "Runs")
    }

    static let provenAfter: TimeInterval = 120

    /// "Should work (Direct3D 11, 64-bit)" and the like.
    var summary: String {
        var parts = [api]
        if bits != 0 { parts.append("\(bits)-bit") }
        if dotNet { parts.append(".NET") }
        if let engine { parts.insert(engine, at: 0) }
        let detail = parts.joined(separator: ", ")
        switch outlook {
        case .likely: return "Should work (\(detail))"
        case .uncertain: return "Uncertain (\(detail))"
        case .unlikely: return "Unlikely (\(detail))"
        }
    }
}

enum WindowsPE {
    struct Header {
        var bits = 0
        var imports: [String] = []
        var dotNet = false
    }

    /// Reads the PE header, import names and CLR flag of one program or DLL. Nil when it isn't a PE file.
    static func read(_ url: URL) -> Header? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func bytes(_ offset: UInt64, _ count: Int) -> Data {
            do {
                try handle.seek(toOffset: offset)
                return try handle.read(upToCount: count) ?? Data()
            } catch { return Data() }
        }
        func u16(_ data: Data, _ at: Int) -> Int {
            guard at >= 0, at + 2 <= data.count else { return 0 }
            return Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8
        }
        func u32(_ data: Data, _ at: Int) -> Int { u16(data, at) | u16(data, at + 2) << 16 }

        let dos = bytes(0, 64)
        guard dos.count == 64, dos[dos.startIndex] == 0x4d, dos[dos.startIndex + 1] == 0x5a else { return nil }
        let peOffset = u32(dos, 60)
        guard peOffset > 0, peOffset < 16 << 20 else { return nil }
        let head = bytes(UInt64(peOffset), 24 + 240)
        guard head.count >= 24 + 96, u32(head, 0) == 0x4550 else { return nil }
        let sections = u16(head, 6)
        let optionalSize = u16(head, 20)
        let optional = 24
        let magic = u16(head, optional)
        var result = Header()
        let directories: Int
        switch magic {
        case 0x10b: result.bits = 32; directories = optional + 96
        case 0x20b: result.bits = 64; directories = optional + 112
        default: return result
        }
        func directory(_ index: Int) -> (rva: Int, size: Int) {
            (u32(head, directories + index * 8), u32(head, directories + index * 8 + 4))
        }
        let table = bytes(UInt64(peOffset + 24 + optionalSize), min(sections, 96) * 40)
        func fileOffset(_ rva: Int) -> Int? {
            for i in 0..<min(sections, 96) {
                let base = i * 40
                let virtualAddress = u32(table, base + 12)
                let size = max(u32(table, base + 8), u32(table, base + 16))
                let raw = u32(table, base + 20)
                if rva >= virtualAddress, rva < virtualAddress + size { return rva - virtualAddress + raw }
            }
            return nil
        }
        result.dotNet = directory(14).rva != 0
        let imports = directory(1)
        if imports.rva != 0, let start = fileOffset(imports.rva) {
            let descriptors = bytes(UInt64(start), min(max(imports.size, 20), 20 * 512))
            var at = 0
            while at + 20 <= descriptors.count {
                let nameRVA = u32(descriptors, at + 12)
                if nameRVA == 0 { break }
                if let nameOffset = fileOffset(nameRVA) {
                    let raw = bytes(UInt64(nameOffset), 128)
                    let end = raw.firstIndex(of: 0) ?? raw.endIndex
                    if let name = String(data: raw[raw.startIndex..<end], encoding: .ascii), !name.isEmpty {
                        result.imports.append(name.lowercased())
                    }
                }
                at += 20
            }
        }
        return result
    }

    /// Scans a game's program (and DLLs it imports from its own folder) and its folder.
    static func inspect(program: String, in root: URL) -> WindowsInfo? {
        let exe = root.appendingPathComponent(program)
        guard let main = read(exe) else { return nil }
        var imports = Set(main.imports)
        var dotNet = main.dotNet
        let folder = exe.deletingLastPathComponent()
        let local = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var byName: [String: String] = [:]
        for name in local { byName[name.lowercased()] = name }
        for dll in main.imports {
            guard let name = byName[dll], let sub = read(folder.appendingPathComponent(name)) else { continue }
            imports.formUnion(sub.imports)
            dotNet = dotNet || sub.dotNet
        }
        let names = Set(local.map { $0.lowercased() })
        let engine = engine(names: names, folder: folder)
        // Unity's and Unreal's programs name opengl32.dll or nothing; both choose Direct3D 11 on Windows.
        let named = api(imports)
        var chosen = ["Unity", "Unreal", "GameMaker"].contains(engine ?? "") && ["OpenGL", "GDI", "Unknown"].contains(named) ? "Direct3D 11" : named
        if ["GDI", "Unknown", "SDL"].contains(chosen) {
            // 12.1.0: .NET games load their graphics while they run.
            dotNet = dotNet || isDotNet(main, names: names, exe: exe)
            if usesWgpu(program: program, in: root) {
                chosen = "Direct3D 12"
            } else if openGLReason(program: program, in: root) != nil {
                chosen = "OpenGL"
            } else if dotNet, !names.isDisjoint(with: ["fna3d.dll", "sharpdx.direct3d11.dll", "vortice.direct3d11.dll"]) {
                chosen = "Direct3D 11"
            }
        }
        return WindowsInfo(bits: main.bits, api: chosen, dotNet: dotNet, engine: engine)
    }

    /// 12.1.0: the game's name as the program itself says it (version information: ProductName, else FileDescription), so
    /// "nx.exe" and "love.exe" aren't called "nx" and "love". Nil when there is none or it names an engine or a tool.
    static func productName(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func bytes(_ offset: Int, _ count: Int) -> [UInt8] {
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil, let data = try? handle.read(upToCount: count) else { return [] }
            return [UInt8](data)
        }
        func number(_ data: [UInt8], _ at: Int, _ size: Int) -> Int {
            guard at >= 0, at + size <= data.count else { return 0 }
            return (0..<size).reduce(0) { $0 | Int(data[at + $1]) << ($1 * 8) }
        }
        let dos = bytes(0, 64)
        guard dos.count == 64, dos[0] == 0x4d, dos[1] == 0x5a else { return nil }
        let pe = number(dos, 60, 4)
        let head = bytes(pe, 24)
        guard head.count == 24, number(head, 0, 4) == 0x4550 else { return nil }
        let table = bytes(pe + 24 + number(head, 20, 2), min(number(head, 6, 2), 96) * 40)
        for section in stride(from: 0, to: table.count - 39, by: 40) where Array(table[section..<section + 5]) == Array(".rsrc".utf8) {
            let resources = bytes(number(table, section + 20, 4), min(number(table, section + 16, 4), 32 << 20))
            for key in ["ProductName", "FileDescription"] {
                guard let name = versionText(key, in: Data(resources)), isGameName(name) else { continue }
                // Games made with LÖVE usually still carry its name.
                if name == "LÖVE", !url.lastPathComponent.lowercased().hasPrefix("love") { return nil }
                return name
            }
        }
        return nil
    }

    /// The text after a key of the version information: UTF-16, the key, a zero, zeros up to a multiple of four, the text, a zero.
    static func versionText(_ key: String, in data: Data) -> String? {
        guard let wide = (key + "\0").data(using: .utf16LittleEndian), let found = data.range(of: wide) else { return nil }
        var at = found.upperBound
        while at + 1 < data.endIndex, data[at] == 0, data[at + 1] == 0, at - found.upperBound < 4 { at += 2 }
        var units: [UInt16] = []
        while at + 1 < data.endIndex, units.count < 120 {
            let unit = UInt16(data[at]) | UInt16(data[at + 1]) << 8
            if unit == 0 { break }
            units.append(unit)
            at += 2
        }
        let text = String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func isGameName(_ name: String) -> Bool {
        let lower = name.lowercased().filter { !"®™©".contains($0) }
        let others = ["unity", ".net", "unreal", "godot", "gamemaker", "createprocess", "nw.js", "nwjs", "electron", "chromium", "microsoft", "adobe flash",
                      "ren'py", "rpg maker", "rpg_rt", "installer", "setup", "launcher", "bootstrap", "java", "python", "application", "game", "mygame",
                      "my game", "todo", "<", "windows", "sdl", "win32", "win64", "x64"]
        return name.count > 1 && name.count <= 60 && !others.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix("<") })
    }

    /// 12.0.1: why this program needs the engine's OpenGL driver, or nil. The engine gives a game no OpenGL unless asked,
    /// and such a game then stops with "couldn't create window". A game that can use Direct3D doesn't need it.
    static func openGLReason(program: String, in root: URL) -> String? {
        let exe = root.appendingPathComponent(program)
        guard let main = read(exe) else { return nil }
        let folder = exe.deletingLastPathComponent()
        let local = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var byName: [String: String] = [:]
        for name in local { byName[name.lowercased()] = name }
        var imports = Set(main.imports)
        var texts = [exe]
        for dll in main.imports {
            guard let name = byName[dll] else { continue }
            let url = folder.appendingPathComponent(name)
            if let sub = read(url) { imports.formUnion(sub.imports) }
            if !isLibrary(dll) { texts.append(url) }
        }
        let names = Set(byName.keys)
        let direct = openGLReason(imports: imports, names: names, engine: engine(names: names, folder: folder), words: ["SDL_GL_CreateContext"])
        if direct == nil, isDotNet(main, names: names, exe: exe) {
            // Its import table names nothing; the game's own libraries do.
            var words: Set<String> = []
            for (dll, name) in byName where dll.hasSuffix(".dll") && !isLibrary(dll) && !isSystem(dll) {
                words.formUnion(mentions(["glBindVertexArray"], in: folder.appendingPathComponent(name)))
                if !words.isEmpty { break }
            }
            return dotNetOpenGLReason(names: names, words: words)
        }
        // The text is only read when the import table leaves the question open.
        guard direct != nil else { return nil }
        var words: Set<String> = []
        for url in texts { words.formUnion(mentions(glWords, in: url)) }
        return openGLReason(imports: imports, names: names, engine: engine(names: names, folder: folder), words: words)
    }

    static let glWords: Set<String> = ["SDL_GL_CreateContext", "SDL_CreateRenderer", "D3D11CreateDevice", "Direct3DCreate9", "SDL_RENDER_DRIVER", "#version"]

    /// 12.1.0: a game on .NET, the program itself or a Godot .NET export (its runtime is in data_<name>...).
    static func isDotNet(program: String, in root: URL) -> Bool {
        let exe = root.appendingPathComponent(program)
        guard let main = read(exe) else { return false }
        let folder = exe.deletingLastPathComponent()
        let local = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if isDotNet(main, names: Set(local.map { $0.lowercased() }), exe: exe) { return true }
        return local.contains { $0.lowercased().hasPrefix("data_")
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).appendingPathComponent("coreclr.dll").path) }
    }

    /// 12.1.0: the .NET version a game runs on (6, 8, ...), from its runtimeconfig.json or the copy packed into a one-file
    /// program. Nil when it says nothing (.NET Framework, Mono).
    static func dotNetVersion(program: String, in root: URL) -> Int? {
        let exe = root.appendingPathComponent(program)
        let config = exe.deletingPathExtension().appendingPathExtension("runtimeconfig.json")
        if let data = try? Data(contentsOf: config), let version = dotNetVersion(in: data) { return version }
        let size = (try? exe.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size < 400 << 20, let data = try? Data(contentsOf: exe, options: .alwaysMapped) else { return nil }
        return dotNetVersion(in: data)
    }

    /// `"tfm": "net8.0"` (netcoreapp3.1 = 3).
    static func dotNetVersion(in data: Data) -> Int? {
        guard let key = data.range(of: Data("\"tfm\"".utf8)) else { return nil }
        let text = String(decoding: data[key.upperBound..<min(key.upperBound + 40, data.endIndex)], as: UTF8.self)
        guard let name = text.split(separator: "\"", omittingEmptySubsequences: true).dropFirst().first, name.hasPrefix("net") else { return nil }
        return Int(name.drop { !$0.isNumber }.prefix { $0.isNumber })
    }

    /// 12.1.0: a .NET program: the CLR header, .NET's own files beside it (a starter program), or .NET packed into it.
    private static func isDotNet(_ main: Header, names: Set<String>, exe: URL) -> Bool {
        main.dotNet || names.contains("coreclr.dll") || names.contains("hostfxr.dll")
            || names.contains(exe.deletingPathExtension().lastPathComponent.lowercased() + ".runtimeconfig.json")
            || !mentions(["DOTNET_"], in: exe).isEmpty
    }

    /// The rule for .NET games. SDL's own drawing never names glBindVertexArray, a game's OpenGL code always does.
    static func dotNetOpenGLReason(names: Set<String>, words: Set<String>) -> String? {
        if !names.isDisjoint(with: ["fna3d.dll", "sharpdx.dll", "sharpdx.direct3d11.dll", "vortice.direct3d11.dll", "unityplayer.dll"]) { return nil }
        if let library = ["opentk.dll", "opentk.graphics.dll", "silk.net.opengl.dll", "glfw3.dll"].first(where: { names.contains($0) }) { return library }
        if names.contains("monogame.framework.dll"), names.contains("sdl2.dll") { return "MonoGame with SDL" }
        return words.contains("glBindVertexArray") ? ".NET with OpenGL" : nil
    }

    private static func isSystem(_ dll: String) -> Bool {
        ["system.", "microsoft.", "clr", "coreclr", "mscor", "netstandard", "host", "windowsbase", "presentation"].contains(where: { dll.hasPrefix($0) })
    }

    /// The rule on its own (tools/tests/logic). `words` = which of `glWords` the program's text holds.
    static func openGLReason(imports: Set<String>, names: Set<String>, engine: String?, words: Set<String>) -> String? {
        // These choose Direct3D by themselves although their programs import opengl32.dll.
        if let engine, ["Unity", "Unreal", "GameMaker"].contains(engine) { return nil }
        if names.contains("love.dll") { return "LÖVE" }
        let direct3D: Set<String> = ["d3d12.dll", "d3d11.dll", "dxgi.dll", "d3d10.dll", "d3d10_1.dll", "d3d9.dll", "vulkan-1.dll"]
        if !imports.isDisjoint(with: direct3D) { return nil }
        let linked = ["opengl32.dll", "glfw3.dll", "glew32.dll", "freeglut.dll", "glut32.dll"].first(where: { imports.contains($0) })
        if let linked {
            // Both are named: Direct3D is the usual first choice, unless the names come from an SDL built into the program.
            // A program with OpenGL's shader language in it that knows no Direct3D 11 draws with OpenGL (Allegro names both).
            let both = words.contains("D3D11CreateDevice") || (words.contains("Direct3DCreate9") && !words.contains("#version"))
            if !both || words.contains("SDL_RENDER_DRIVER") || words.contains("SDL_GL_CreateContext") { return linked }
            return nil
        }
        if imports.contains("sdl2.dll") || imports.contains("sdl3.dll") {
            if words.contains("SDL_GL_CreateContext") && !words.contains("SDL_CreateRenderer") { return "SDL with OpenGL" }
        }
        return nil
    }

    /// 12.5.3: a Rust game that draws with wgpu (Bevy and others). It loads Direct3D 12 while it runs, so the import table
    /// doesn't show it; the name of wgpu's Direct3D part is in every such program.
    static func usesWgpu(program: String, in root: URL) -> Bool {
        let exe = root.appendingPathComponent(program)
        guard let main = read(exe), main.bits == 64 else { return false }
        // Rust's standard library links one of these; other programs aren't read through.
        let rust: Set<String> = ["bcryptprimitives.dll", "bcrypt.dll", "api-ms-win-core-synch-l1-2-0.dll"]
        guard !rust.isDisjoint(with: main.imports) else { return false }
        let size = (try? exe.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        // Programs built for testing are large.
        guard size > 0, size < 800 << 20, let data = try? Data(contentsOf: exe, options: .alwaysMapped) else { return false }
        return data.range(of: Data("wgpu_hal".utf8)) != nil
    }

    /// 12.5.3: a program started out of a Rust project (.../target/debug/game.exe) looks for its assets folder beside itself,
    /// but there it is in the project; only `cargo run` tells it so. The folder that holds "assets", relative to `root`, or nil.
    static func cargoAssetFolder(program: String, in root: URL) -> String? {
        let parts = program.split(separator: "/").map(String.init)
        guard let target = parts.lastIndex(of: "target"), target < parts.count - 2 else { return nil }
        func isFolder(_ path: [String]) -> Bool {
            var folder: ObjCBool = false
            let url = path.reduce(root) { $0.appendingPathComponent($1) }
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
        }
        func folders(_ path: [String]) -> [String] {
            let url = path.reduce(root) { $0.appendingPathComponent($1) }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.filter { $0 != "target" && !$0.hasPrefix(".") && isFolder(path + [$0]) }.sorted()
        }
        if isFolder(Array(parts.dropLast()) + ["assets"]) { return nil }
        let project = Array(parts[..<target])
        if isFolder(project + ["assets"]) { return project.joined(separator: "/") }
        // A workspace: the game is one of its crates (game/assets or crates/game/assets).
        var found: [[String]] = []
        for first in folders(project) {
            if isFolder(project + [first, "assets"]) { found.append(project + [first]) }
            for second in folders(project + [first]) where isFolder(project + [first, second, "assets"]) {
                found.append(project + [first, second])
            }
        }
        func plain(_ name: String) -> String { name.lowercased().replacingOccurrences(of: "-", with: "_") }
        let name = plain(String((parts.last ?? "").dropLast(4)))
        let own = found.first { plain($0.last ?? "") == name } ?? (found.count == 1 ? found.first : nil)
        return own?.joined(separator: "/")
    }

    private static func isLibrary(_ dll: String) -> Bool {
        ["sdl2", "sdl3", "glfw", "glew", "freeglut", "glut32", "msvc", "vcruntime", "ucrt", "api-ms"].contains(where: { dll.hasPrefix($0) })
    }

    /// Which of the words the file's text holds. Files over 200 MB count as holding none.
    private static func mentions(_ words: Set<String>, in url: URL) -> Set<String> {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0, size < 200 << 20, let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        return words.filter { word in
            data.range(of: Data(word.utf8)) != nil || word.data(using: .utf16LittleEndian).flatMap { data.range(of: $0) } != nil
        }
    }

    private static func api(_ imports: Set<String>) -> String {
        if imports.contains("d3d12.dll") { return "Direct3D 12" }
        if imports.contains("d3d11.dll") || imports.contains("dxgi.dll") { return "Direct3D 11" }
        if imports.contains("d3d10.dll") || imports.contains("d3d10_1.dll") { return "Direct3D 10" }
        if imports.contains("d3d9.dll") { return "Direct3D 9" }
        if imports.contains("vulkan-1.dll") { return "Vulkan" }
        if imports.contains("opengl32.dll") { return "OpenGL" }
        if imports.contains("d3d8.dll") { return "Direct3D 8" }
        if imports.contains("ddraw.dll") { return "DirectDraw" }
        // 11.1.1: SDL picks its graphics while it runs (Direct3D 9 or 11), so the import table shows only GDI.
        if imports.contains("sdl2.dll") || imports.contains("sdl3.dll") { return "SDL" }
        if imports.contains("gdi32.dll") && imports.contains("user32.dll") { return "GDI" }
        return "Unknown"
    }

    private static func engine(names: Set<String>, folder: URL) -> String? {
        if names.contains("unityplayer.dll") || names.contains(where: { $0.hasSuffix("_data") }) { return "Unity" }
        if names.contains(where: { $0.hasSuffix(".pck") }) { return "Godot" }
        if names.contains("data.win") { return "GameMaker" }
        if names.contains("engine") && names.contains(where: { $0 == "binaries" || $0.hasSuffix(".uproject") }) { return "Unreal" }
        if names.contains("rpg_rt.exe") || names.contains("rpg_rt.ldb") { return "RPG Maker 2000/2003" }
        if names.contains("game.ini") && names.contains(where: { $0.hasPrefix("game.rgss") }) { return "RPG Maker XP/VX/Ace" }
        if names.contains("nw.dll") || names.contains("nw_elf.dll") { return "NW.js" }
        if names.contains(where: { $0.hasSuffix(".wolf") }) || names.contains("data.wolf") { return "WOLF RPG" }
        if names.contains("renpy") { return "Ren'Py" }
        return nil
    }
}
