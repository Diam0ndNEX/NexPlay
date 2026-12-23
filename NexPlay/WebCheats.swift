import SwiftUI
import UIKit
import WebKit

// 9.13.0: the cheat engine for every web-view engine that had none: Twine (SugarCube, Harlowe), TyranoScript,
// Construct, plain HTML, Godot and Flash (Ruffle). The page side is WebCheatsScript (tools/webcheats/webcheats.js):
// named values (the engine's variables, the game's own globals, localStorage) with edit/+-/lock, a value scan over
// them, and a Cheat Engine style memory scanner for WebAssembly games. The sheet stays half height with the game
// usable above it, so a value can be changed in the game between two scans.

enum WebCheats {
    static func supports(_ game: Game) -> Bool {
        switch game.engine {
        case .twine, .tyrano, .web, .construct, .godot, .flash: return true
        default: return false
        }
    }

    static func detail(for engine: GameEngine) -> String {
        switch engine {
        case .twine: return "Story variables, passages, value scan, locks"
        case .tyrano: return "Game and system variables, value scan, skip/auto"
        case .godot, .flash: return "Memory scanner: find and change any number"
        case .construct: return "Global variables, game data, memory scan"
        default: return "Game data, saved data, value scan, memory scan, locks"
        }
    }
}

extension WebCheats {
    /// Harlowe keeps its modules in a private loader. The page NexPlay serves gets one extra assignment so the
    /// cheat engine can reach Harlowe's state: `requirejs=require=f=function` becomes
    /// `requirejs=require=f=window.__nexHarloweRequire=function`. Nil when the page has no Harlowe loader.
    static func hookHarlowe(_ data: Data) -> Data? {
        guard let html = String(data: data, encoding: .utf8), html.contains("requirejs=require="),
              let regex = try? NSRegularExpression(pattern: "requirejs=require=([A-Za-z_$][A-Za-z0-9_$]*)=function") else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range) else { return nil }
        let replaced = regex.replacementString(for: match, in: html, offset: 0,
                                               template: "requirejs=require=$1=window.__nexHarloweRequire=function")
        let patched = (html as NSString).replacingCharacters(in: match.range, with: replaced)
        return Data(patched.utf8)
    }
}

struct WebCheatRow: Decodable, Identifiable, Hashable {
    let s: String
    let p: [String]
    let n: String
    let t: String
    let v: String
    let k: Bool
    let e: Bool
    let l: Bool
    var id: String { s + "\u{2}" + p.joined(separator: "\u{1}") }
    var isNumber: Bool { t == "number" || ["i32", "i64", "f32", "f64", "i16", "u8"].contains(t) }
    var typeTitle: String {
        switch t {
        case "i32": return "Int 32"
        case "i64": return "Int 64"
        case "f32": return "Float"
        case "f64": return "Double"
        case "i16": return "Int 16"
        case "u8": return "Byte"
        case "bool": return "switch"
        case "string": return "text"
        default: return t
        }
    }
}

struct WebCheatReply: Decodable {
    struct Source: Decodable, Identifiable, Hashable {
        let id: String
        let title: String
        let note: String?
    }
    struct Memory: Decodable, Hashable {
        let i: Int
        let bytes: Int
    }
    struct Tool: Decodable, Identifiable, Hashable {
        let id: String
        let title: String
        let detail: String
    }
    let error: String?
    let msg: String?
    let rows: [WebCheatRow]?
    let count: Int?
    let overflow: Bool?
    let engine: String?
    let sources: [Source]?
    let memories: [Memory]?
    let worker: Bool?
    let tools: [Tool]?
    let passages: Int?
    let names: [String]?
}

final class WebCheatsFeature: PlayerFeature {
    override func userScripts(for game: Game) -> [WKUserScript] {
        guard WebCheats.supports(game) else { return [] }
        // Document start: it has to see the WebAssembly memories the engine creates.
        return [WKUserScript(source: WebCheatsScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true)]
    }

    override func menuItems(for game: Game) -> [UIMenuElement] {
        guard WebCheats.supports(game) else { return [] }
        return [UIAction(title: "Cheat Engine…", image: UIImage(systemName: "wand.and.stars")) { [weak self] _ in
            self?.openEngine()
        }]
    }

    func openEngine() {
        guard WebCheats.supports(context.game()) else { return }
        context.gameLog.add("cheats: opening the cheat engine")
        let model = WebCheatModel(feature: self)
        let host = UIHostingController(rootView: WebCheatView(model: model))
        // Always dark, also when the app is light.
        host.overrideUserInterfaceStyle = .dark
        host.view.backgroundColor = UIColor(NexColor.dark(.ground))
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            // The game stays playable above the half-height sheet (change a value, then scan again).
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        context.present(host)
    }

    @MainActor
    func send(_ op: String, _ args: [String: Any] = [:]) async -> WebCheatReply? {
        guard let webView = context.webView else { return nil }
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(withJSONObject: args),
              let json = String(data: data, encoding: .utf8) else { return nil }
        do {
            let value = try await webView.callAsyncJavaScript(
                "return window.__nexWC ? window.__nexWC.call(op, args) : '';",
                arguments: ["op": op, "args": json], in: nil, contentWorld: .page)
            guard let text = value as? String, !text.isEmpty else {
                return WebCheatReply(error: "The cheat engine isn't in this page yet. Restart the game once.", msg: nil, rows: nil,
                                     count: nil, overflow: nil, engine: nil, sources: nil, memories: nil, worker: nil,
                                     tools: nil, passages: nil, names: nil)
            }
            return try JSONDecoder().decode(WebCheatReply.self, from: Data(text.utf8))
        } catch {
            context.gameLog.add("cheats: \(error.localizedDescription)")
            return WebCheatReply(error: error.localizedDescription, msg: nil, rows: nil, count: nil, overflow: nil, engine: nil,
                                 sources: nil, memories: nil, worker: nil, tools: nil, passages: nil, names: nil)
        }
    }
}

// MARK: - Model

@MainActor
final class WebCheatModel: ObservableObject {
    enum ScanMode: String, CaseIterable, Identifiable {
        case exact, up, down, changed, same, upBy = "up_by", downBy = "down_by"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .exact: return "Exact Value"
            case .up: return "Increased"
            case .down: return "Decreased"
            case .changed: return "Changed"
            case .same: return "Unchanged"
            case .upBy: return "Increased By"
            case .downBy: return "Decreased By"
            }
        }
        var needsValue: Bool { self == .exact || self == .upBy || self == .downBy }
    }

    @Published var engine = ""
    @Published var sources: [WebCheatReply.Source] = []
    @Published var memories: [WebCheatReply.Memory] = []
    @Published var tools: [WebCheatReply.Tool] = []
    @Published var passageCount = 0
    @Published var worker = false
    @Published var loading = true
    @Published var busy = false
    @Published var status: String?
    @Published var statusIsError = false
    @Published var locks: [WebCheatRow] = []
    @Published var jsRows: [WebCheatRow] = []
    @Published var jsCount: Int?
    @Published var memRows: [WebCheatRow] = []
    @Published var memCount: Int?
    @Published var memOverflow = false
    private weak var feature: WebCheatsFeature?

    init(feature: WebCheatsFeature) {
        self.feature = feature
    }

    func say(_ text: String, error: Bool = false) {
        status = text
        statusIsError = error
        let shown = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.status == shown { self?.status = nil }
        }
    }

    /// One request; shows the error or message it brings back.
    func call(_ op: String, _ args: [String: Any] = [:], quiet: Bool = false) async -> WebCheatReply? {
        guard let feature else {
            say("The game isn't running.", error: true)
            return nil
        }
        busy = true
        let reply = await feature.send(op, args)
        busy = false
        guard let reply else {
            say("The game didn't answer.", error: true)
            return nil
        }
        if let error = reply.error {
            say(error, error: true)
            return nil
        }
        if let msg = reply.msg, !quiet { say(msg) }
        return reply
    }

    func reload() async {
        if let info = await call("info") {
            engine = info.engine ?? ""
            sources = info.sources ?? []
            memories = info.memories ?? []
            tools = info.tools ?? []
            passageCount = info.passages ?? 0
            worker = info.worker ?? false
        }
        await loadLocks()
        loading = false
    }

    var hasMemory: Bool { !memories.isEmpty }
    var memoryMB: Int { memories.reduce(0) { $0 + $1.bytes } / 1_048_576 }

    func rows(_ source: String, _ path: [String]) async -> [WebCheatRow] {
        await call("list", ["s": source, "p": path], quiet: true)?.rows ?? []
    }

    func set(_ row: WebCheatRow, _ text: String) async {
        _ = await call("set", ["s": row.s, "p": row.p, "value": text])
        await refreshAfterChange()
    }

    func add(_ row: WebCheatRow, _ delta: Double) async {
        _ = await call("add", ["s": row.s, "p": row.p, "delta": delta])
        await refreshAfterChange()
    }

    func toggle(_ row: WebCheatRow) async {
        _ = await call("set", ["s": row.s, "p": row.p, "value": row.v == "true" ? "false" : "true"])
        await refreshAfterChange()
    }

    func lock(_ row: WebCheatRow, on: Bool) async {
        _ = await call("lock", ["s": row.s, "p": row.p, "on": on, "name": row.n])
        await refreshAfterChange()
    }

    func setMany(_ rows: [WebCheatRow], _ text: String) async {
        let list: [[String: Any]] = rows.prefix(500).map { ["s": $0.s, "p": $0.p] }
        _ = await call("setMany", ["rows": list, "value": text])
        await refreshAfterChange()
    }

    func loadLocks() async {
        locks = await call("locks", quiet: true)?.rows ?? []
    }

    func unlockAll() async {
        _ = await call("unlockAll")
        await refreshAfterChange()
    }

    /// Scan results and locks show current values again after a change.
    func refreshAfterChange() async {
        await loadLocks()
        if jsCount != nil, let r = await call("jsResults", quiet: true) { jsRows = r.rows ?? [] }
        if memCount != nil, let r = await call("memResults", quiet: true) { memRows = r.rows ?? [] }
    }

    func jsScan(first: Bool, unknown: Bool = false, mode: ScanMode, value: String) async {
        let reply = first
            ? await call("jsFirst", unknown ? ["type": "unknown"] : ["value": value])
            : await call("jsNext", ["mode": mode.rawValue, "value": value])
        guard let reply else { return }
        jsCount = reply.count ?? 0
        jsRows = reply.rows ?? []
        say(resultText(reply.count ?? 0))
    }

    func jsReset() async {
        _ = await call("jsReset", quiet: true)
        jsCount = nil
        jsRows = []
    }

    func memScan(first: Bool, type: String, mode: ScanMode, value: String) async {
        let reply = first
            ? await call("memFirst", ["type": type, "value": value])
            : await call("memNext", ["mode": mode.rawValue, "value": value])
        guard let reply else { return }
        memCount = reply.count ?? 0
        memRows = reply.rows ?? []
        memOverflow = reply.overflow ?? false
        say(memOverflow ? "Over 2 million matches. Change the value in the game, then scan for the new value."
            : resultText(reply.count ?? 0))
    }

    func memReset() async {
        _ = await call("memReset", quiet: true)
        memCount = nil
        memRows = []
        memOverflow = false
    }

    private func resultText(_ count: Int) -> String {
        switch count {
        case 0: return "Nothing found. Check the value, or start again."
        case 1: return "Found it: 1 match."
        case 2...20: return "\(count) matches. Edit them, or change the value in the game and scan again."
        default: return "\(count) matches. Change the value in the game, then Next Scan."
        }
    }

    func passages() async -> [String] {
        await call("passages", quiet: true)?.names ?? []
    }

    func tool(_ id: String, _ arg: String = "") async {
        _ = await call("tool", ["id": id, "arg": arg])
        await refreshAfterChange()
    }
}

// MARK: - Screens

struct WebCheatView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case values = "Values", scan = "Scan", memory = "Memory", locked = "Locked", tools = "Tools"
        var id: String { rawValue }
    }

    @ObservedObject var model: WebCheatModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .values
    @State private var chose = false

    private var tabs: [Tab] {
        Tab.allCases.filter { item in
            switch item {
            case .memory: return model.hasMemory
            case .tools: return !model.tools.isEmpty || model.passageCount > 0
            default: return true
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabStrip
                content
            }
            .background(NexColor.dark(.ground).ignoresSafeArea())
            .overlay(alignment: .bottom) { statusBar }
            .navigationTitle(model.engine.isEmpty ? "Cheat Engine" : "\(model.engine) Cheats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.colorScheme, .dark)
        .task {
            await model.reload()
            // Games with no named values (Godot, Flash) open on the memory scanner.
            if !chose, model.sources.isEmpty, model.hasMemory { tab = .memory }
            chose = true
        }
    }

    private var tabStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tabs) { item in
                        Button { tab = item } label: {
                            HStack(spacing: 4) {
                                Text(item.rawValue)
                                if item == .locked, !model.locks.isEmpty {
                                    Text("\(model.locks.count)").font(.caption2.weight(.bold))
                                        .padding(.horizontal, 5).background(Color.orange, in: Capsule())
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(tab == item ? NexColor.accent : NexColor.dark(.surfaceRaised), in: Capsule())
                            .foregroundStyle(tab == item ? Color.white : NexColor.dark(.text))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            if model.busy { ProgressView().padding(.trailing, 16) }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        if model.loading {
            Spacer()
            ProgressView()
            Spacer()
        } else {
            switch tab {
            case .values: WebCheatSourcesTab(model: model)
            case .scan: WebCheatScanTab(model: model, memory: false)
            case .memory: WebCheatScanTab(model: model, memory: true)
            case .locked: WebCheatLockedTab(model: model)
            case .tools: WebCheatToolsTab(model: model)
            }
        }
    }

    @ViewBuilder private var statusBar: some View {
        if let text = model.status {
            Text(text)
                .font(.footnote.weight(.semibold))
                .lineLimit(5)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(model.statusIsError ? Color.red.opacity(0.9) : Color.black.opacity(0.88),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .allowsHitTesting(false)
        }
    }
}

struct WebCheatSourcesTab: View {
    @ObservedObject var model: WebCheatModel

    var body: some View {
        if model.sources.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: model.hasMemory ? "memorychip" : "questionmark.folder").font(.largeTitle).foregroundStyle(NexColor.dark(.textSoft))
                Text(emptyText).font(.subheadline).foregroundStyle(NexColor.dark(.textSoft)).multilineTextAlignment(.center).padding(.horizontal, 24)
                Spacer()
            }
        } else {
            NexList { ForEach(model.sources) { source in
                NavigationLink {
                    WebCheatRowsView(model: model, title: source.title, source: source.id, path: [])
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.title).font(.body.weight(.semibold))
                        if let note = source.note { Text(note).font(.caption).foregroundStyle(NexColor.dark(.textSoft)) }
                    }
                }
            } }
        }
    }

    private var emptyText: String {
        if model.worker { return "This Construct game runs its logic in a background worker, where nothing can reach it. Use Memory if it is listed." }
        if model.hasMemory { return "This game keeps its values inside WebAssembly. Use the Memory tab: scan for a number you see in the game." }
        return "No values found yet. Play a little, then tap ↻."
    }
}

/// A list of values with search, kind chips, +/- buttons, lock and drill-down.
struct WebCheatRowsView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case all = "All", stats = "Stats", numbers = "Numbers", flags = "Switches", text = "Text", groups = "Groups"
        var id: String { rawValue }
    }

    @ObservedObject var model: WebCheatModel
    let title: String
    let source: String
    let path: [String]
    @State private var rows: [WebCheatRow] = []
    @State private var search = ""
    @State private var kind: Kind = .all
    @State private var bulk = false

    static let statWords = ["money", "gold", "cash", "coin", "dollar", "gem", "point", "score", "xp", "exp", "energy",
                            "stamina", "affection", "love", "trust", "relation", "rep", "corrupt", "lust", "hp", "mp",
                            "health", "level", "lvl", "str", "int", "dex", "charisma", "skill", "day", "time", "like",
                            "bond", "sanity", "stress", "hunger", "mood", "ammo", "life", "lives", "karma", "arousal"]

    private var shown: [WebCheatRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return rows.filter { row in
            switch kind {
            case .all: break
            case .stats:
                let low = row.n.lowercased()
                if !(row.isNumber && Self.statWords.contains(where: { low.contains($0) })) { return false }
            case .numbers: if !row.isNumber { return false }
            case .flags: if row.t != "bool" { return false }
            case .text: if row.t != "string" { return false }
            case .groups: if !row.k { return false }
            }
            if query.isEmpty { return true }
            return row.n.localizedCaseInsensitiveContains(query) || row.v.localizedCaseInsensitiveContains(query)
        }
    }

    private var matchingNumbers: [WebCheatRow] {
        search.trimmingCharacters(in: .whitespaces).isEmpty && kind != .stats ? [] : shown.filter { $0.isNumber }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(NexColor.dark(.textSoft))
                TextField("Search by name or value", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(10)
            .background(NexColor.dark(.surfaceRaised), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Kind.allCases) { item in
                        Button { kind = item } label: {
                            Text(item.rawValue)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(kind == item ? NexColor.accent : NexColor.dark(.surfaceRaised), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 6)
            if !matchingNumbers.isEmpty {
                Button { bulk = true } label: {
                    Label("Set \(min(matchingNumbers.count, 500)) numbers shown…", systemImage: "number.circle")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .padding(.bottom, 4)
            }
            if shown.isEmpty {
                Spacer()
                Text(rows.isEmpty ? "Nothing here yet." : "Nothing matches.").font(.subheadline).foregroundStyle(NexColor.dark(.textSoft))
                Spacer()
            } else {
                NexList { ForEach(shown) { row in
                    WebCheatRowView(model: model, row: row) { Task { await load() } }
                } }
                .refreshable { await load() }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .nexSheet(isPresented: $bulk, height: 280) {
            WebCheatValueSheet(title: "Set \(min(matchingNumbers.count, 500)) numbers to", note: "Every number shown gets this value.",
                               initial: "9999") { text in
                let targets = matchingNumbers
                Task {
                    await model.setMany(targets, text)
                    await load()
                }
            }
        }
    }

    private func load() async {
        rows = await model.rows(source, path)
    }
}

struct WebCheatRowView: View {
    @ObservedObject var model: WebCheatModel
    let row: WebCheatRow
    let refresh: () -> Void
    @State private var editing = false

    var body: some View {
        Group {
            if row.k {
                NavigationLink {
                    WebCheatRowsView(model: model, title: row.n, source: row.s, path: row.p)
                } label: {
                    HStack(spacing: 10) {
                        title
                        Spacer(minLength: 8)
                        Text(row.v).font(.caption).lineLimit(1).foregroundStyle(NexColor.accentSoft)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    title
                    Spacer(minLength: 8)
                    control
                }
            }
        }
        .contextMenu { menu }
        .nexSheet(isPresented: $editing, height: 280) {
            WebCheatValueSheet(title: row.n,
                               note: row.t == "string" ? "Text, saved exactly as typed." : (row.isNumber ? "A number." : "A value: 5, true, \"text\" or JSON."),
                               initial: row.v) { text in
                Task {
                    await model.set(row, text)
                    refresh()
                }
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.n).font(.body).lineLimit(2)
                if row.l { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.orange) }
            }
            Text(row.typeTitle).font(.caption2).foregroundStyle(NexColor.dark(.textSoft))
        }
    }

    @ViewBuilder private var control: some View {
        if row.t == "bool" {
            Toggle("", isOn: Binding(get: { row.v == "true" }, set: { _ in
                Task {
                    await model.toggle(row)
                    refresh()
                }
            }))
            .labelsHidden()
        } else if row.isNumber {
            HStack(spacing: 6) {
                Button { change(-1) } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.borderless)
                Button { editing = true } label: {
                    Text(row.v).font(.body.monospacedDigit()).frame(minWidth: 44).lineLimit(1)
                }
                .buttonStyle(.borderless)
                Button { change(1) } label: { Image(systemName: "plus.circle.fill") }.buttonStyle(.borderless)
                Menu {
                    Button("+10") { change(10) }
                    Button("+100") { change(100) }
                    Button("+1000") { change(1000) }
                    Button("+100000") { change(100000) }
                    Button("-10") { change(-10) }
                    Button("-100") { change(-100) }
                    Button("Set to 999999") { set("999999") }
                    Button(row.l ? "Unlock Value" : "Lock Value (freeze)") { lock() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        } else if row.e {
            Button { editing = true } label: {
                Text(row.v.isEmpty ? "(empty)" : row.v).font(.callout).lineLimit(1).foregroundStyle(NexColor.accentSoft)
            }
            .buttonStyle(.borderless)
        } else {
            Text(row.v).font(.caption).foregroundStyle(NexColor.dark(.textSoft)).lineLimit(1)
        }
    }

    @ViewBuilder private var menu: some View {
        if row.e {
            Button { editing = true } label: { Label("Edit Value", systemImage: "pencil") }
            Button { lock() } label: { Label(row.l ? "Unlock Value" : "Lock Value (freeze)", systemImage: row.l ? "lock.open" : "lock") }
        }
        Button { UIPasteboard.general.string = row.n } label: { Label("Copy Name", systemImage: "doc.on.doc") }
    }

    private func change(_ delta: Double) {
        Task {
            await model.add(row, delta)
            refresh()
        }
    }

    private func set(_ text: String) {
        Task {
            await model.set(row, text)
            refresh()
        }
    }

    private func lock() {
        Task {
            await model.lock(row, on: !row.l)
            refresh()
        }
    }
}

/// Value scan (named values) or memory scan (WebAssembly), Cheat Engine style.
struct WebCheatScanTab: View {
    @ObservedObject var model: WebCheatModel
    let memory: Bool
    @State private var value = ""
    @State private var mode: WebCheatModel.ScanMode = .exact
    @State private var type = "auto"

    private static let types: [(String, String)] = [("auto", "Auto"), ("i32", "Int 32"), ("i64", "Int 64"), ("f32", "Float"),
                                                    ("f64", "Double"), ("i16", "Int 16"), ("u8", "Byte")]

    private var count: Int? { memory ? model.memCount : model.jsCount }
    private var rows: [WebCheatRow] { memory ? model.memRows : model.jsRows }

    var body: some View {
        VStack(spacing: 8) {
            if memory {
                Text("\(model.memoryMB) MB of game memory. Scan for a number you see (gold, HP), change it in the game, scan again.")
                    .font(.caption).foregroundStyle(NexColor.dark(.textSoft)).padding(.horizontal, 16)
            } else {
                Text("Searches every value the game keeps in its scripts and saved data.")
                    .font(.caption).foregroundStyle(NexColor.dark(.textSoft)).padding(.horizontal, 16)
            }
            HStack(spacing: 8) {
                TextField(count == nil || mode.needsValue ? "Value" : "No value needed", text: $value)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(NexColor.dark(.surfaceRaised), in: RoundedRectangle(cornerRadius: 12))
                if memory && count == nil {
                    Picker("Type", selection: $type) {
                        ForEach(Self.types, id: \.0) { item in Text(item.1).tag(item.0) }
                    }
                    .pickerStyle(.menu)
                }
                if count != nil {
                    Picker("Mode", selection: $mode) {
                        ForEach(WebCheatModel.ScanMode.allCases) { item in Text(item.title).tag(item) }
                    }
                    .pickerStyle(.menu)
                }
            }
            .padding(.horizontal, 16)
            HStack(spacing: 8) {
                if count == nil {
                    Button { scan(first: true) } label: { Label("First Scan", systemImage: "magnifyingglass") }
                        .buttonStyle(.borderedProminent)
                    if !memory {
                        Button { Task { await model.jsScan(first: true, unknown: true, mode: .exact, value: "") } } label: {
                            Text("Unknown Value")
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Button { scan(first: false) } label: { Label("Next Scan", systemImage: "arrow.right.circle") }
                        .buttonStyle(.borderedProminent)
                    Button(role: .destructive) {
                        Task {
                            if memory {
                                await model.memReset()
                            } else {
                                await model.jsReset()
                            }
                        }
                        mode = .exact
                    } label: { Text("New Scan") }
                    .buttonStyle(.bordered)
                }
                if let count { Text("\(count) found").font(.footnote.monospacedDigit()).foregroundStyle(NexColor.dark(.textSoft)) }
            }
            .disabled(model.busy)
            if rows.isEmpty {
                Spacer()
                Text(count == nil ? help : "No matches.").font(.footnote).foregroundStyle(NexColor.dark(.textSoft))
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
                Spacer()
            } else {
                NexList { ForEach(rows) { row in
                    WebCheatRowView(model: model, row: row) {}
                } }
            }
        }
        .padding(.top, 4)
    }

    private var help: String {
        memory
            ? "1. Type the value you see (gold: 120) and First Scan.\n2. Change it in the game (spend gold).\n3. Type the new value, Next Scan.\n4. Edit or lock what is left. Unknown values: First Scan any number, then Increased/Decreased."
            : "Type a number you see in the game and First Scan. Change it in the game, then Next Scan with the new value or Increased/Decreased. Unknown Value starts with every number."
    }

    private func scan(first: Bool) {
        let text = value
        let chosen = mode
        let chosenType = type
        Task {
            if memory {
                await model.memScan(first: first, type: chosenType, mode: chosen, value: text)
            } else {
                await model.jsScan(first: first, mode: chosen, value: text)
            }
        }
    }
}

struct WebCheatLockedTab: View {
    @ObservedObject var model: WebCheatModel

    var body: some View {
        VStack {
            if model.locks.isEmpty {
                Spacer()
                Text("Nothing is locked. Use ⋯ › Lock Value on any number to freeze it.")
                    .font(.footnote).foregroundStyle(NexColor.dark(.textSoft)).multilineTextAlignment(.center).padding(.horizontal, 24)
                Spacer()
            } else {
                NexList { ForEach(model.locks) { row in
                    WebCheatRowView(model: model, row: row) {}
                } }
                Button(role: .destructive) { Task { await model.unlockAll() } } label: {
                    Label("Unlock All", systemImage: "lock.open")
                }
                .buttonStyle(.bordered)
                .padding(.bottom, 8)
            }
        }
        .task { await model.loadLocks() }
    }
}

struct WebCheatToolsTab: View {
    @ObservedObject var model: WebCheatModel

    var body: some View {
        NexList {
            if model.passageCount > 0 {
                NavigationLink {
                    WebCheatPassagesView(model: model)
                } label: {
                    Label("Go to Passage (\(model.passageCount))", systemImage: "arrow.triangle.turn.up.right.diamond")
                }
            }
            ForEach(model.tools) { tool in
                Button {
                    Task { await model.tool(tool.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.title).font(.body.weight(.semibold))
                        Text(tool.detail).font(.caption).foregroundStyle(NexColor.dark(.textSoft))
                    }
                }
            }
        }
    }
}

struct WebCheatPassagesView: View {
    @ObservedObject var model: WebCheatModel
    @State private var names: [String] = []
    @State private var search = ""

    var body: some View {
        NexList { ForEach(names.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { name in
            Button(name) { Task { await model.tool("goto", name) } }
        } }
        .searchable(text: $search)
        .navigationTitle("Go to Passage")
        .navigationBarTitleDisplayMode(.inline)
        .task { names = await model.passages() }
    }
}

struct WebCheatValueSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let note: String
    let initial: String
    let save: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).lineLimit(2)
            Text(note).font(.caption).foregroundStyle(NexColor.dark(.textSoft))
            TextField("Value", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(NexColor.dark(.surfaceRaised), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Set") {
                    save(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .environment(\.colorScheme, .dark)
        .onAppear { text = initial }
    }
}
