import SwiftUI
import UIKit

// 11.0.0: macros: record what the on-screen buttons, a controller and the PC keyboard press, play it back once or in a
// loop (grinding, long menus, a combo). Everything goes through KeyRouter, so a macro presses exactly what the buttons
// press.
// 11.1.0: every engine: XP/VX/Ace, 2000/2003 and Windows games use the same MacroRunner through EngineExtras.
// Saved in Macros/<game id>.json.

enum MacroStore {
    static let folder: URL = {
        let dir = Paths.support.appendingPathComponent("Macros", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    static func load(_ id: UUID) -> [GameMacro] {
        (try? Data(contentsOf: url(id))).flatMap { try? JSONDecoder().decode([GameMacro].self, from: $0) } ?? []
    }

    static func save(_ macros: [GameMacro], for id: UUID) {
        if macros.isEmpty { delete(id); return }
        if let data = try? JSONEncoder().encode(macros) { try? data.write(to: url(id), options: .atomic) }
    }

    static func delete(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }
}

/// Records and plays macros for one running game, whatever the engine: `press` sends a key into the game, `heard` is
/// called for every key the player presses, `surface` is the view the red pill sits on.
@MainActor
final class MacroRunner {
    private let gameID: UUID
    private let surface: () -> UIView?
    private let press: (PadKey, Bool) -> Void
    private let toast: (String) -> Void
    private let log: (String) -> Void

    private var recorder: MacroRecorder?
    private var player: Task<Void, Never>?
    /// Keys the running macro holds down.
    private var held: Set<Int> = []
    private weak var pill: UIButton?
    private var observer: NSObjectProtocol?

    init(gameID: UUID, surface: @escaping () -> UIView?, press: @escaping (PadKey, Bool) -> Void,
         toast: @escaping (String) -> Void, log: @escaping (String) -> Void) {
        self.gameID = gameID
        self.surface = surface
        self.press = press
        self.toast = toast
        self.log = log
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
    }

    var isRecording: Bool { recorder != nil }
    var isPlaying: Bool { player != nil }

    func shutdown() {
        recorder = nil
        stopPlaying()
        pill?.removeFromSuperview()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    // MARK: Record

    func startRecording() {
        stopPlaying()
        recorder = MacroRecorder()
        showPill("Recording. Tap to stop", symbol: "record.circle", color: .systemRed)
        log("macro: recording")
    }

    func heard(_ key: PadKey, _ down: Bool) {
        guard recorder != nil else { return }
        recorder?.add(keyCode: key.keyCode, down: down, time: CACurrentMediaTime())
        if recorder?.isFull == true { stop() }
    }

    private func finishRecording() {
        guard var recording = recorder else { return }
        recorder = nil
        let steps = recording.finish(time: CACurrentMediaTime())
        guard !steps.isEmpty else {
            toast("Nothing was pressed, so no macro was saved")
            return
        }
        var list = MacroStore.load(gameID)
        let macro = GameMacro(name: "Macro \(list.count + 1)", steps: steps)
        list.append(macro)
        MacroStore.save(list, for: gameID)
        log("macro: saved \(macro.name), \(macro.presses) presses, \(String(format: "%.1f", macro.duration)) s")
        toast("\(macro.name) saved: \(macro.presses) presses")
    }

    // MARK: Play

    func play(_ macro: GameMacro) {
        stop()
        guard !macro.steps.isEmpty else { return }
        showPill(macro.loops ? "\(macro.name) repeats. Tap to stop" : "\(macro.name). Tap to stop", symbol: "stop.circle.fill", color: .systemIndigo)
        log("macro: playing \(macro.name)")
        let speed = max(0.25, macro.speed)
        player = Task { @MainActor [weak self] in
            repeat {
                let begin = CACurrentMediaTime()
                for step in macro.steps {
                    let wait = step.at / speed - (CACurrentMediaTime() - begin)
                    if wait > 0.001 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    guard !Task.isCancelled, let self else { return }
                    self.send(step.keyCode, step.down)
                }
                // A breath between rounds, so a loop of one tap doesn't flood the game.
                try? await Task.sleep(nanoseconds: 120_000_000)
            } while macro.loops && !Task.isCancelled
            guard !Task.isCancelled else { return }
            self?.log("macro: finished \(macro.name)")
            self?.stopPlaying()
        }
    }

    private func send(_ keyCode: Int, _ down: Bool) {
        if down { held.insert(keyCode) } else { held.remove(keyCode) }
        press(PadKey.fromKeyCode(keyCode), down)
    }

    private func stopPlaying() {
        player?.cancel()
        player = nil
        for keyCode in held { press(PadKey.fromKeyCode(keyCode), false) }
        held = []
        if !isRecording { pill?.removeFromSuperview() }
    }

    func stop() {
        if isRecording {
            finishRecording()
            pill?.removeFromSuperview()
        }
        stopPlaying()
    }

    // MARK: Pill

    private func showPill(_ text: String, symbol: String, color: UIColor) {
        pill?.removeFromSuperview()
        guard let host = surface() else { return }
        var config = UIButton.Configuration.filled()
        config.title = text
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 7
        config.cornerStyle = .capsule
        config.baseBackgroundColor = color.withAlphaComponent(0.88)
        config.baseForegroundColor = .white
        config.buttonSize = .small
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.stop() })
        button.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            button.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 8),
        ])
        pill = button
    }
}

/// Web-view games: every press goes through KeyRouter.
@MainActor
final class MacroFeature: PlayerFeature {
    private var runner: MacroRunner?

    private func ready() -> MacroRunner {
        if let runner { return runner }
        let context = self.context
        let made = MacroRunner(gameID: context.game().id, surface: { context.webView?.superview },
                               press: { key, down in context.keyRouter?.press(key, down) },
                               toast: { context.toast($0) }, log: { context.gameLog.add($0) })
        runner = made
        return made
    }

    func startRecording() {
        let runner = ready()
        context.keyRouter?.onPress = { [weak runner] key, down in runner?.heard(key, down) }
        runner.startRecording()
    }

    func play(_ macro: GameMacro) { ready().play(macro) }

    /// 11.2.0: Test Link presses keys the same way.
    override func didFinishLoad() {
        let context = self.context
        TestLinkGame.press = { [weak context] key, down in context?.keyRouter?.press(key, down) }
        TestLinkGame.script = { [weak context] code in
            guard let webView = context?.webView else { return "error: the game is closed" }
            return await GameScriptLink.ask(webView, code)
        }
    }

    override func shutdown() {
        context.keyRouter?.onPress = nil
        runner?.shutdown()
        runner = nil
    }
}

/// The list in the Game Panel.
struct MacroListView: View {
    let gameID: UUID
    let record: () -> Void
    let play: (GameMacro) -> Void
    @State private var macros: [GameMacro] = []
    @State private var renaming: GameMacro?
    @State private var name = ""

    var body: some View {
        NexMenuSection("Macros") {
            NexMenuRow(title: "Record a Macro", detail: "The menu closes; every button you press is kept until you tap the red pill",
                       symbol: "record.circle") { record() }
        }
        ForEach(macros) { macro in
            NexMenuSection(macro.name) {
                NexMenuRow(title: "Play", detail: "\(macro.presses) presses, \(String(format: "%.1f", macro.duration / max(0.25, macro.speed))) s",
                           symbol: "play.fill") { play(macro) }
                NexMenuToggleRow(title: "Repeat Until Stopped", symbol: "repeat", isOn: macro.loops) { value in change(macro) { $0.loops = value } }
                NexMenuChipsRow(title: "Speed", symbol: "speedometer",
                                choices: [0.5, 1, 2, 4].map { NexMenuChoice(value: $0, title: String(format: "%g×", $0)) },
                                selected: macro.speed) { value in change(macro) { $0.speed = value } }
                NexMenuRow(title: "Rename", symbol: "pencil") {
                    name = macro.name
                    renaming = macro
                }
                NexMenuRow(title: "Delete", symbol: "trash", destructive: true) {
                    macros.removeAll { $0.id == macro.id }
                    MacroStore.save(macros, for: gameID)
                }
            }
        }
        NexMenuNote(text: "Records on-screen buttons and controllers that send keys. Playing starts when the menu has closed. Leaving NexPlay stops it.")
            .onAppear { macros = MacroStore.load(gameID) }
            .alert("Rename Macro", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let renaming, !trimmed.isEmpty { change(renaming) { $0.name = String(trimmed.prefix(40)) } }
                }
            }
    }

    private func change(_ macro: GameMacro, _ edit: (inout GameMacro) -> Void) {
        guard let index = macros.firstIndex(where: { $0.id == macro.id }) else { return }
        edit(&macros[index])
        MacroStore.save(macros, for: gameID)
    }
}
