import UIKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers

// Offline translation with MTool translation files (TranslateFile.json: original text → translation), an idea from
// ArkRPG. The hook wraps RPG Maker MV/MZ's text drawing; nothing is ever sent to an online service.

extension SettingsKey {
    /// Translation on for games that have no own setting (default off).
    static let translationEnabled = "translationEnabled"
}

enum TranslationStore {
    static let folder: URL = {
        let dir = Paths.support.appendingPathComponent("Translations", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func gameFolder(_ game: Game) -> URL {
        let dir = folder.appendingPathComponent(game.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// An imported dictionary wins over one that ships in the game folder.
    static func dictionaryURL(for game: Game) -> URL? {
        let imported = gameFolder(game).appendingPathComponent("TranslateFile.json")
        if FileManager.default.fileExists(atPath: imported.path) { return imported }
        let shipped = Paths.entryDirectory(for: game).appendingPathComponent("TranslateFile.json")
        if FileManager.default.fileExists(atPath: shipped.path) { return shipped }
        let root = Paths.folder(for: game).appendingPathComponent("TranslateFile.json")
        return FileManager.default.fileExists(atPath: root.path) ? root : nil
    }

    static func untranslatedURL(for game: Game) -> URL {
        gameFolder(game).appendingPathComponent("untranslated.json")
    }

    private static func key(_ game: Game) -> String { "translation.\(game.id.uuidString)" }

    /// Per-game override, else the app setting.
    static func isEnabled(for game: Game) -> Bool {
        guard game.engine.isRPGMaker else { return false }
        if let value = UserDefaults.standard.object(forKey: key(game)) as? Bool { return value }
        return UserDefaults.standard.bool(forKey: SettingsKey.translationEnabled)
    }

    static func setEnabled(_ value: Bool?, for game: Game) {
        if let value { UserDefaults.standard.set(value, forKey: key(game)) } else { UserDefaults.standard.removeObject(forKey: key(game)) }
    }

    /// Checks that a file is a JSON object of strings and copies it in as the game's dictionary.
    static func importDictionary(from url: URL, for game: Game) throws -> Int {
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let target = gameFolder(game).appendingPathComponent("TranslateFile.json")
        try data.write(to: target, options: .atomic)
        return object.count
    }

    static func loadUntranslated(for game: Game) -> [String] {
        guard let data = try? Data(contentsOf: untranslatedURL(for: game)),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    static func saveUntranslated(_ list: [String], for game: Game) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: untranslatedURL(for: game), options: .atomic)
        }
    }

    /// The collected untranslated lines as an MTool-style JSON object (each line maps to itself), ready to translate.
    static func exportUntranslated(for game: Game) throws -> URL {
        var object: [String: String] = [:]
        for line in loadUntranslated(for: game) { object[line] = line }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Paths.safeName(game.name))-untranslated.json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// The scheme handler serves the dictionary at /__nex/translate.json: machine translations (8.18.0) with the
    /// MTool dictionary on top (a person's translation wins over the machine's).
    /// 8.18.0: installed for every RPG Maker game and checked when the page asks, so turning translation on and
    /// restarting the game is enough. "null" = translation is off (the page script then does nothing).
    static func fileOverride(for game: Game) -> ((String) -> Data?)? {
        guard game.engine.isRPGMaker else { return nil }
        let gameID = game.id
        return { path in
            guard path == "__nex/translate.json" else { return nil }
            guard TranslationStore.isActive(for: game) else { return Data("null".utf8) }
            let machine = MachineTranslation.isEnabled(for: game)
            var merged: [String: Any] = machine ? MachineTranslation.load(gameID) : [:]
            if TranslationStore.isEnabled(for: game) || machine, let url = TranslationStore.dictionaryURL(for: game),
               let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                merged.merge(object) { _, own in own }
            }
            if machine { merged["__nexLive"] = "1" }
            if merged.isEmpty { return Data("{}".utf8) }
            return (try? JSONSerialization.data(withJSONObject: merged)) ?? Data("{}".utf8)
        }
    }

    /// The translation hook runs with a dictionary or with machine translation.
    static func isActive(for game: Game) -> Bool {
        isEnabled(for: game) || MachineTranslation.isEnabled(for: game)
    }
}

final class TranslationFeature: PlayerFeature {
    private var collected = Set<String>()
    private var dirty = false

    override func userScripts(for game: Game) -> [WKUserScript] {
        // 8.18.0: always there for RPG Maker; the page asks the app whether translation is on (fileOverride).
        guard game.engine.isRPGMaker else { return [] }
        return [WKUserScript(source: TranslationScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)]
    }

    /// Read on every (re)load, so a setting changed in the game applies after Restart Game.
    private func refreshState() {
        let game = context.game()
        guard TranslationStore.isActive(for: game) else {
            machineOn = false
            return
        }
        if collected.isEmpty { collected = Set(TranslationStore.loadUntranslated(for: game)) }
        machineOn = MachineTranslation.isEnabled(for: game)
        if machineOn {
            if machine.isEmpty { machine = MachineTranslation.load(game.id) }
            context.gameLog.add("machine translation on (\(machine.count) texts translated so far)")
            prepare(game)
        } else {
            context.gameLog.add(TranslationStore.dictionaryURL(for: game) == nil
                                ? "translation on, but no TranslateFile.json yet: collecting untranslated text"
                                : "translation on with TranslateFile.json")
        }
    }

    override var messageNames: [String] { ["nexTranslate"] }

    override func receive(name: String, body: Any) {
        guard let lines = body as? [String] else { return }
        let before = collected.count
        for line in lines where !line.isEmpty && collected.count < 50_000 { collected.insert(line) }
        if collected.count != before { dirty = true }
        if machineOn { translateLive(lines) }
    }

    // MARK: 8.18.0 machine translation while playing

    private var machineOn = false
    private var machine: [String: String] = [:]
    private var failures: [String: Int] = [:]
    private var jobs: TranslationJobs?
    private var host: UIViewController?
    private var warned = false
    private var saveItem: DispatchWorkItem?
    /// The game's language, once its texts were read; lines that came before wait in `early`.
    private var source: Locale.Language?
    private var ready = false
    private var early: [String] = []
    private var preparing: Task<Void, Never>?

    /// 12.5.0: reads the game's texts, makes sure the language is on the device (iOS asks once) and translates ahead.
    private func prepare(_ game: Game) {
        guard preparing == nil else {
            // Restarted: what was already on its way is asked for again by the page.
            return
        }
        preparing = Task { @MainActor [weak self] in
            let texts = await Task.detached(priority: .utility) { GameTextExtractor.collect(for: game) }.value
            guard let self, !Task.isCancelled else { return }
            self.source = MachineTranslation.guessSource(texts) ?? MachineTranslation.guessSource(self.early)
            let name = MachineTranslation.languageName(self.source)
            switch await MachineTranslation.availability(from: self.source) {
            case .unsupported?:
                self.warn("iOS can't translate \(name) to English.")
                self.machineOn = false
                self.context.evaluate("window.__nexNoTranslation && window.__nexNoTranslation(\(Self.json(self.early)))")
                return
            case .supported?:
                self.context.gameLog.add("machine translation: \(name) isn't on this device yet, asking iOS to download it")
                NexBanner.show("\(name) is downloaded once for translation. Confirm it when iOS asks.", symbol: "arrow.down.circle", seconds: 6)
            default:
                break
            }
            guard !Task.isCancelled else { return }
            self.ready = true
            let waiting = self.early
            self.early = []
            self.translateLive(waiting)
            let missing = texts.filter { self.machine[$0] == nil }
            self.context.gameLog.add("machine translation: \(name), \(texts.count) texts in the game, \(missing.count) to do")
            guard !missing.isEmpty else { return }
            let started = Date()
            self.ensureHost().translate(missing, from: self.source, urgent: false, progress: { [weak self] english, _ in
                self?.take(english, gameID: game.id)
            }, done: { [weak self] all in
                self?.context.gameLog.add("machine translation: \(all.count) of \(missing.count) texts ready after \(Int(-started.timeIntervalSinceNow)) s")
            })
        }
    }

    private func translateLive(_ lines: [String]) {
        guard ready else { early.append(contentsOf: lines); return }
        let foreign = lines.filter { MachineTranslation.needsTranslation($0) }
        // Known since the page was loaded (translated ahead a moment ago).
        let known = foreign.reduce(into: [String: String]()) { $0[$1] = machine[$1] }
        if !known.isEmpty { push(known) }
        let fresh = foreign.filter { machine[$0] == nil }
        let hopeless = fresh.filter { failures[$0, default: 0] >= 2 }
        if !hopeless.isEmpty { giveUp(hopeless) }
        let wanted = fresh.filter { failures[$0, default: 0] < 2 }
        guard !wanted.isEmpty else { return }
        let gameID = context.game().id
        // The words of one screen: the source of the whole game, or of these when the game's files have none.
        let language = source ?? MachineTranslation.guessSource(wanted)
        ensureHost().translate(wanted, from: language, progress: { [weak self] english, missed in
            guard let self else { return }
            self.take(english, gameID: gameID)
            guard !missed.isEmpty else { return }
            for text in missed { self.failures[text, default: 0] += 1 }
            self.giveUp(missed)
            if english.isEmpty, let error = self.jobs?.lastError { self.warn(error) }
        })
    }

    private func take(_ english: [String: String], gameID: UUID) {
        guard !english.isEmpty else { return }
        machine.merge(english) { _, new in new }
        push(english)
        scheduleSave(gameID)
    }

    /// The page doesn't wait for these any longer.
    private func giveUp(_ texts: [String]) {
        context.evaluate("window.__nexNoTranslation && window.__nexNoTranslation(\(Self.json(texts)))")
    }

    private func warn(_ text: String) {
        guard !warned else { return }
        warned = true
        context.gameLog.add("machine translation: \(text)")
        NexBanner.show("Translation: \(text)", symbol: "character.bubble", seconds: 5)
    }

    private static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "[]" }
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    private func push(_ result: [String: String]) {
        guard let data = try? JSONSerialization.data(withJSONObject: result),
              let json = String(data: data, encoding: .utf8) else { return }
        context.evaluate("window.__nexAddTranslations && window.__nexAddTranslations(\(json))")
    }

    private func scheduleSave(_ gameID: UUID) {
        // 12.5.0: not put off by every new step, or nothing would be kept while the whole game is translated.
        guard saveItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.saveItem = nil
            let snapshot = self.machine
            DispatchQueue.global(qos: .utility).async { TranslationFeature.persist(snapshot, gameID: gameID) }
        }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
    }

    /// The invisible view that owns the translation session, inside the player.
    private func ensureHost() -> TranslationJobs {
        if let jobs { return jobs }
        let jobs = TranslationJobs()
        self.jobs = jobs
        let hosting = UIHostingController(rootView: TranslationHostView(jobs: jobs))
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = false
        hosting.view.alpha = 0.02
        hosting.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let root = context.webView?.superview {
            let parent = sequence(first: root as UIResponder, next: { $0.next }).first { $0 is UIViewController } as? UIViewController
            parent?.addChild(hosting)
            root.addSubview(hosting.view)
            hosting.didMove(toParent: parent)
        }
        host = hosting
        return jobs
    }

    private func flush() {
        guard dirty else { return }
        dirty = false
        TranslationStore.saveUntranslated(collected.sorted(), for: context.game())
    }

    override func didFinishLoad() {
        flush()
        refreshState()
    }

    override func shutdown() {
        flush()
        preparing?.cancel()
        jobs?.cancel()
        if let host {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        host = nil
        if machineOn {
            saveItem?.cancel()
            TranslationFeature.persist(machine, gameID: context.game().id)
        }
    }

    func openSettings() {
        flush()
        let view = TranslationSettingsView(game: context.game(), onRestart: { [weak self] in self?.context.reload() },
                                           onTranslated: { [weak self] map in self?.addMachine(map) })
        context.present(NexCard.controller(view, halfHeight: false))
    }

    /// Translations made in the settings sheet go into the running game at once.
    func addMachine(_ map: [String: String]) {
        guard !map.isEmpty else { return }
        machine.merge(map) { _, new in new }
        push(map)
    }

    /// Translated names for the cheat engine (from the game's machine translations).
    func machineNames() -> [String: String] {
        machine.isEmpty ? MachineTranslation.load(context.game().id) : machine
    }

    /// Adds to what is on disk (Translate Whole Game may have written more meanwhile).
    nonisolated static func persist(_ map: [String: String], gameID: UUID) {
        guard !map.isEmpty else { return }
        var disk = MachineTranslation.load(gameID)
        disk.merge(map) { old, _ in old }
        MachineTranslation.save(disk, gameID: gameID)
    }

    override func menuItems(for game: Game) -> [UIMenuElement] {
        guard game.engine.isRPGMaker else { return [] }
        return [UIAction(title: "Translation…", image: UIImage(systemName: "character.bubble")) { [weak self] _ in
            self?.openSettings()
        }]
    }
}

/// Per-game translation settings: machine translation (8.18.0), an MTool dictionary, collected text.
struct TranslationSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    let game: Game
    var onRestart: () -> Void = {}
    var onTranslated: ([String: String]) -> Void = { _ in }

    @State private var enabled = false
    @State private var machineOn = false
    @State private var machineCount = 0
    @State private var hasDictionary = false
    @State private var untranslatedCount = 0
    @State private var shareURL: URL?
    @State private var message: String?
    @State private var working = false
    @State private var step = ""
    @State private var status = ""
    @StateObject private var jobs = TranslationJobs()

    var body: some View {
        NavigationStack {
            NexForm {
                Section {
                    Toggle("Translate to English Automatically", isOn: Binding(
                        get: { machineOn },
                        set: { value in
                            machineOn = value
                            MachineTranslation.setEnabled(value, for: game)
                        }
                    ))
                    LabeledContent("Translated so far", value: "\(machineCount) texts")
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                    Button {
                        translateWholeGame()
                    } label: {
                        if working {
                            HStack {
                                ProgressView()
                                Text(step.isEmpty ? "Translating…" : step)
                            }
                        } else {
                            Label("Translate Whole Game Now", systemImage: "character.bubble.fill")
                        }
                    }
                    .disabled(working)
                    if working {
                        if jobs.total > 0 {
                            ProgressView(value: Double(jobs.done), total: Double(max(jobs.total, 1)))
                            Text("\(jobs.done) of \(jobs.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Button("Stop", role: .cancel) { jobs.cancel() }
                    }
                    if machineCount > 0 && !working {
                        Button("Delete Machine Translations", role: .destructive) {
                            MachineTranslation.clear(game.id)
                            refresh()
                        }
                    }
                } header: {
                    Text("English on This \(UIDevice.current.model)")
                } footer: {
                    Text("Uses Apple's on-device translation: iOS asks once to download the language, then nothing leaves this device. When the game starts, its texts are translated ahead in the background, and a message waits a moment until its English is there. Translate Whole Game does everything now, without playing. Turning this on or off applies when the game restarts.")
                }
                Section {
                    Toggle("Use an MTool Dictionary", isOn: Binding(
                        get: { enabled },
                        set: { value in
                            enabled = value
                            TranslationStore.setEnabled(value, for: game)
                        }
                    ))
                    LabeledContent("Dictionary", value: hasDictionary ? "TranslateFile.json" : "None")
                    LabeledContent("Collected untranslated lines", value: "\(untranslatedCount)")
                    Button("Import TranslateFile.json…") {
                        ImportPicker.pickCopy(types: [.json, .plainText, .item]) { urls in if let url = urls.first { importDictionary(url) } }
                    }
                    Button("Export Untranslated Lines…") { exportLines() }
                        .disabled(untranslatedCount == 0)
                    Button("Clear Collected Lines", role: .destructive) {
                        TranslationStore.saveUntranslated([], for: game)
                        refresh()
                    }
                    .disabled(untranslatedCount == 0)
                } header: {
                    Text("Dictionary")
                } footer: {
                    Text("An MTool translation file (TranslateFile.json: original text mapped to translated text), from the game folder or imported here. It wins over machine translation. Export the collected lines, translate the values elsewhere, then import the file back.")
                }
                Section {
                    Button("Restart Game to Apply") {
                        dismiss()
                        onRestart()
                    }
                }
            }
            .navigationTitle("Translation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { dismiss() } }
            }
            .onAppear { refresh() }
            .onDisappear { jobs.cancel() }
            .translationJobs(jobs)
            .sheet(item: Binding(
                get: { shareURL.map { ShareItem(url: $0) } },
                set: { if $0 == nil { shareURL = nil } }
            )) { item in ActivityView(items: [item.url]) }
            .alert("Translation", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }

    private func refresh() {
        enabled = TranslationStore.isEnabled(for: game)
        machineOn = MachineTranslation.isEnabled(for: game)
        machineCount = MachineTranslation.load(game.id).count
        hasDictionary = TranslationStore.dictionaryURL(for: game) != nil
        untranslatedCount = TranslationStore.loadUntranslated(for: game).count
    }

    private func translateWholeGame() {
        working = true
        step = "Reading the game's texts…"
        status = ""
        let game = self.game
        Task { @MainActor in
            let texts = await Task.detached(priority: .userInitiated) { GameTextExtractor.collect(for: game) }.value
            let known = MachineTranslation.load(game.id)
            let wanted = texts.filter { known[$0] == nil }
            let source = MachineTranslation.guessSource(texts)
            if texts.isEmpty {
                working = false
                step = ""
                message = "No Japanese, Chinese, Korean or Russian text found in the game's data folder."
                return
            }
            if let availability = await MachineTranslation.availability(from: source), availability == .unsupported {
                working = false
                step = ""
                message = "iOS can't translate \(MachineTranslation.languageName(source)) to English."
                return
            }
            step = "Translating \(MachineTranslation.languageName(source)) to English…"
            var unsaved: [String: String] = [:]
            let result: [String: String] = await withCheckedContinuation { continuation in
                jobs.translate(wanted, from: source, progress: { english, _ in
                    unsaved.merge(english) { _, new in new }
                    if unsaved.count > 400 {
                        TranslationFeature.persist(unsaved, gameID: game.id)
                        unsaved = [:]
                    }
                    onTranslated(english)
                }, done: { continuation.resume(returning: $0) })
            }
            TranslationFeature.persist(unsaved, gameID: game.id)
            if !machineOn {
                machineOn = true
                MachineTranslation.setEnabled(true, for: game)
            }
            working = false
            step = ""
            refresh()
            let left = wanted.count - result.count
            if let error = jobs.lastError, result.isEmpty, !wanted.isEmpty {
                message = "Nothing was translated: \(error)"
            } else {
                status = "\(result.count) new texts in English" + (left > 0 ? ", \(left) not done yet (run it again to go on)." : ".")
                message = "Done. The game shows English from now on."
            }
        }
    }

    private func importDictionary(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let count = try TranslationStore.importDictionary(from: url, for: game)
            if !enabled {
                enabled = true
                TranslationStore.setEnabled(true, for: game)
            }
            message = "Imported \(count) entries. Restart the game to see them."
        } catch {
            message = "That file is not a translation dictionary (a JSON object of texts)."
        }
        refresh()
    }

    private func exportLines() {
        do {
            shareURL = try TranslationStore.exportUntranslated(for: game)
        } catch {
            message = error.localizedDescription
        }
    }
}
