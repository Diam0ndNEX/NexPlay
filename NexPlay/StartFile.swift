import SwiftUI

// 9.1.0: Game Settings › Starts With. The owner picks the file a game starts with: a Windows program (.exe), a web
// page (.html/.htm), a Flash movie (.swf) or a Godot pack (.pck). Import's guess stays the default; choosing a file
// changes the entry (and, where the kind of file changes, the engine and runtime) of that game only.

enum StartFileKind: String, CaseIterable, Sendable {
    case program, page, flash, godot

    var title: String {
        switch self {
        case .program: return "Windows Programs"
        case .page: return "Web Pages"
        case .flash: return "Flash Movies"
        case .godot: return "Godot Packs"
        }
    }

    var symbol: String {
        switch self {
        case .program: return "pc"
        case .page: return "globe"
        case .flash: return "bolt.fill"
        case .godot: return "gamecontroller.fill"
        }
    }

    var runsOn: String {
        switch self {
        case .program: return "Runs on the Windows engine"
        case .page: return "Runs in the web player"
        case .flash: return "Runs on Ruffle (Flash)"
        case .godot: return "Runs on the Godot web runtime"
        }
    }

    static func of(_ path: String) -> StartFileKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "exe": return .program
        case "html", "htm": return .page
        case "swf": return .flash
        case "pck": return .godot
        default: return nil
        }
    }
}

struct StartFileChoice: Identifiable, Hashable, Sendable {
    let path: String
    let kind: StartFileKind
    let bytes: Int
    /// 9.1.1: the page an NW.js app's package.json starts (the real game when the .exe is only NW.js).
    var isAppStart = false
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
    /// Folder depth: shallower files are more likely the real start file.
    var depth: Int { path.split(separator: "/").count }
}

enum StartFile {
    /// Helpers and installers: still listed, but after the others.
    private static let helperWords = ["unins", "setup", "install", "vcredist", "dxsetup", "directx", "redist", "update",
                                      "patch", "crash", "launcherhelper", "notification_helper", "uninstall", "config"]

    /// Every file a game could start with, by kind, shallow and big first. Stops after 40 000 files.
    static func choices(in root: URL) -> [StartFileChoice] {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return []
        }
        var found: [StartFileChoice] = []
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > 40_000 { break }
            guard let kind = StartFileKind.of(url.path) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let full = url.resolvingSymlinksInPath().standardizedFileURL.path
            var relative = full.hasPrefix(base) ? String(full.dropFirst(base.count)) : url.lastPathComponent
            while relative.hasPrefix("/") { relative.removeFirst() }
            // Skip what can't be a game's start: pages inside node_modules, __MACOSX copies.
            let lower = relative.lowercased()
            if lower.contains("node_modules/") || lower.contains("__macosx/") { continue }
            var choice = StartFileChoice(path: relative, kind: kind, bytes: values?.fileSize ?? 0)
            if kind == .page {
                // The page an NW.js package.json starts (it may sit in a subfolder such as www/), or an RPG Maker
                // MV/MZ index.html: both are the game.
                var dir = url.deletingLastPathComponent()
                for _ in 0..<3 {
                    if let main = NWJSApp.mainPage(in: dir),
                       main.standardizedFileURL.path == url.standardizedFileURL.path {
                        choice.isAppStart = true
                        break
                    }
                    dir = dir.deletingLastPathComponent()
                }
                if GameScanner.rpgMakerEngine(forPage: url) != nil
                    && url.lastPathComponent.lowercased() == "index.html" {
                    choice.isAppStart = true
                }
            }
            found.append(choice)
        }
        return found.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                let order = StartFileKind.allCases
                return order.firstIndex(of: lhs.kind)! < order.firstIndex(of: rhs.kind)!
            }
            if lhs.isAppStart != rhs.isAppStart { return lhs.isAppStart }
            let lhsHelper = isHelper(lhs.name)
            let rhsHelper = isHelper(rhs.name)
            if lhsHelper != rhsHelper { return !lhsHelper }
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            return lhs.bytes > rhs.bytes
        }
    }

    static func isHelper(_ name: String) -> Bool {
        let lower = name.lowercased()
        return helperWords.contains { lower.contains($0) }
    }

    /// The file the game starts with now.
    static func current(for game: Game) -> String {
        if game.runtime == .windows || game.engine == .windows {
            if let program = WindowsGameFiles.program(for: game) { return program }
        }
        return game.entry
    }

    /// Makes `choice` the game's start file. Only this game's entry, engine, runtime and program change.
    static func apply(_ choice: StartFileChoice, to game: inout Game, folder: URL) {
        switch choice.kind {
        case .program:
            // 12.5.1: the Game.exe of an unpacked RPG Maker game: that game's own engine runs it, not Windows.
            if game.engine == .windows, let found = RPGMakerInside.find(beside: choice.path, in: folder) {
                RPGMakerInside.apply(found, to: &game)
                return
            }
            game.exePath = choice.path
            game.windowsInfo = WindowsPE.inspect(program: choice.path, in: folder)
            game.runtime = .windows
            // A plain page or another PC game becomes a PC game; a real engine (RPG Maker, Ren'Py...) keeps its
            // engine and only runs on Windows, so switching back keeps its own features.
            if game.engine == .web || game.engine == .windows {
                game.engine = .windows
                game.entry = choice.path
            }
        case .page:
            game.entry = choice.path
            game.runtime = .web
            // 9.1.1: an RPG Maker MV/MZ page becomes that engine again (saves, Play Assist, cheats...).
            if let maker = GameScanner.rpgMakerEngine(forPage: folder.appendingPathComponent(choice.path)) {
                game.engine = maker
            } else if game.engine == .windows || game.engine == .flash || game.engine == .godot
                        || game.engine.isRPGMaker {
                game.engine = .web
            }
        case .flash:
            game.entry = choice.path
            game.engine = .flash
            game.runtime = .web
        case .godot:
            game.entry = choice.path
            game.engine = .godot
            game.runtime = .web
        }
        // The remembered runtime belonged to the old start file.
        game.lastGoodRuntime = nil
    }
}

/// 12.5.1: a PC game that turned out to be an RPG Maker game: imported as a packed .exe (before NexPlay could unpack those) and
/// unpacked by its own packer on the Windows engine. It runs on NexPlay's own engine then; Runs On still offers Windows.
enum RPGMakerInside {
    static func find(in folder: URL) -> DetectedGame? {
        if let ruby = ImportPipeline.detectRuby(in: folder) { return ruby }
        return EasyRPGCore.findDatabase(in: folder).map { DetectedGame(engine: .rpg2k, entry: $0) }
    }

    /// Only the game in the folder of the program at `path`.
    static func find(beside path: String, in folder: URL) -> DetectedGame? {
        let part = (path as NSString).deletingLastPathComponent
        guard !part.isEmpty else {
            return find(in: folder).flatMap { ($0.entry as NSString).deletingLastPathComponent.isEmpty ? $0 : nil }
        }
        guard let found = find(in: folder.appendingPathComponent(part)),
              (found.entry as NSString).deletingLastPathComponent.isEmpty else { return nil }
        return DetectedGame(engine: found.engine, entry: part + "/" + found.entry)
    }

    static func apply(_ found: DetectedGame, to game: inout Game) {
        game.engine = found.engine
        game.entry = found.entry
        game.runtime = nil
        game.lastGoodRuntime = nil
        game.windowsInfo = nil
        // The packer must not start again when Windows is chosen later: Game.exe beside the game does.
        game.exePath = ((found.entry as NSString).deletingLastPathComponent as NSString).appendingPathComponent(found.engine == .rpg2k ? "RPG_RT.exe" : "Game.exe")
        game.gamepad = true
    }

    /// Looks through PC games (all, or one) and changes those that hold an RPG Maker game.
    @MainActor static func check(_ store: LibraryStore, only id: UUID? = nil) async {
        let games = store.games.filter { $0.engine == .windows && (id == nil || $0.id == id) }
        for game in games {
            let folder = Paths.folder(for: game)
            guard let found = await Task.detached(priority: .utility, operation: { RPGMakerInside.find(in: folder) }).value else { continue }
            store.mutate(game.id) { changed in
                if changed.engine == .windows { RPGMakerInside.apply(found, to: &changed) }
            }
            WindowsGameFiles.forget(game)
            CoverCache.forget(game)
            AppLog.log("library: \(game.name) is an RPG Maker game (\(found.entry)), it runs on \(found.engine.badge) now")
        }
    }
}

/// The sheet behind Game Settings › Starts With.
struct StartFilePicker: View {
    @Environment(\.dismiss) private var dismiss
    let game: Game
    let onChoose: (StartFileChoice) -> Void

    @State private var choices: [StartFileChoice]?
    @State private var search = ""
    @State private var pending: StartFileChoice?

    var body: some View {
        NavigationStack {
            Group {
                if let choices {
                    if choices.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.questionmark").font(.system(size: 40))
                            Text("No .exe, web page, .swf or .pck file in this game.").font(NexType.body)
                        }
                        .foregroundStyle(NexColor.textSoft)
                        .multilineTextAlignment(.center)
                        .padding(30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        list(choices)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Starts With")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetCloseButton { dismiss() } }
            }
        }
        .task {
            let root = Paths.folder(for: game)
            choices = await Task.detached(priority: .userInitiated) { StartFile.choices(in: root) }.value
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("Start With \(pending?.name ?? "This File")") {
                if let pending { onChoose(pending) }
                NexHaptics.success()
                pending = nil
                dismiss()
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var current: String { StartFile.current(for: game) }

    private var confirmTitle: String {
        guard let pending else { return "" }
        if pending.kind == .program && game.engine == .windows,
           RPGMakerInside.find(beside: pending.path, in: Paths.folder(for: game)) != nil { return "RPG Maker Game" }
        return pending.kind.runsOn
    }

    private var confirmMessage: String {
        guard let pending else { return "" }
        var text = "\(game.name) will start with \(pending.path)."
        if pending.kind == .program && game.engine == .windows,
           let found = RPGMakerInside.find(beside: pending.path, in: Paths.folder(for: game)) {
            return "This is an RPG Maker game (\(found.engine.badge)), so \(game.name) will run on NexPlay's own engine for it instead of Windows."
        }
        if pending.kind == .program && game.engine != .web && game.engine != .windows {
            text += " The game stays \(game.engine.badge) but runs on Windows; pick a web page here to go back."
        }
        if pending.isAppStart {
            text += " This is the game's own start page (it ships as an NW.js app), so it runs in the web player instead of Windows."
        }
        if pending.kind == .program && StartFile.isHelper(pending.name) {
            text += " This looks like an installer or helper, not the game itself."
        }
        return text
    }

    private func list(_ choices: [StartFileChoice]) -> some View {
        let shown = filter(choices)
        return ScrollView {
            VStack(alignment: .leading, spacing: NexMetrics.spacingL) {
                currentCard
                if choices.count > 8 { searchField }
                ForEach(StartFileKind.allCases, id: \.self) { kind in
                    let group = shown.filter { $0.kind == kind }
                    if !group.isEmpty {
                        NexSectionHeader(title: kind.title, symbol: kind.symbol)
                        VStack(spacing: 0) {
                            ForEach(Array(group.prefix(200).enumerated()), id: \.element.id) { position, choice in
                                row(choice)
                                if position < min(group.count, 200) - 1 {
                                    Rectangle().fill(NexColor.stroke).frame(height: 0.5).padding(.leading, 52)
                                }
                            }
                        }
                        .background(NexColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                Text("Changing this only changes which file NexPlay opens. Nothing in the game folder is moved or deleted.")
                    .font(NexType.caption)
                    .foregroundStyle(NexColor.textSoft)
            }
            .padding(NexMetrics.spacingL)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var currentCard: some View {
        let kind = StartFileKind.of(current)
        return HStack(spacing: 12) {
            Image(systemName: kind?.symbol ?? "doc")
                .font(.title3)
                .foregroundStyle(NexColor.accent)
                .frame(width: 44, height: 44)
                .background(NexColor.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Starts with now").font(NexType.caption).foregroundStyle(NexColor.textSoft)
                Text((current as NSString).lastPathComponent)
                    .font(NexType.heading).foregroundStyle(NexColor.text).lineLimit(1)
                Text(kind?.runsOn ?? game.engine.badge)
                    .font(NexType.caption).foregroundStyle(NexColor.textSoft)
            }
            Spacer(minLength: 0)
        }
        .nexCard(padding: NexMetrics.spacingM)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(NexColor.textSoft)
            TextField("Search files", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(NexColor.textSoft)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(NexColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func filter(_ choices: [StartFileChoice]) -> [StartFileChoice] {
        let query = search.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return choices }
        return choices.filter { $0.path.localizedCaseInsensitiveContains(query) }
    }

    private func row(_ choice: StartFileChoice) -> some View {
        let isCurrent = choice.path == current
        return Button {
            if !isCurrent { pending = choice }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: choice.kind.symbol)
                    .foregroundStyle(isCurrent ? NexColor.accent : NexColor.textSoft)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(choice.name)
                            .font(NexType.body)
                            .foregroundStyle(NexColor.text)
                            .lineLimit(1)
                        if choice.isAppStart {
                            Text("Game Page")
                                .font(NexType.captionStrong)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(NexColor.success.opacity(0.2), in: Capsule())
                                .foregroundStyle(NexColor.success)
                        }
                        if StartFile.isHelper(choice.name) {
                            Text("Helper")
                                .font(NexType.captionStrong)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(NexColor.warning.opacity(0.2), in: Capsule())
                                .foregroundStyle(NexColor.warning)
                        }
                    }
                    Text(subtitle(choice))
                        .font(NexType.caption)
                        .foregroundStyle(NexColor.textSoft)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(NexColor.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func subtitle(_ choice: StartFileChoice) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(choice.bytes), countStyle: .file)
        let folder = choice.folder.isEmpty ? "game folder" : choice.folder
        return "\(size) · \(folder)"
    }
}
