import SwiftUI
import UIKit

// 11.0.0: macros: record what the on-screen buttons, a controller and the PC keyboard press, play it back once or in a
// loop (grinding, long menus, a combo). Everything goes through KeyRouter, so a macro presses exactly what the buttons
// press. Web-view engines only: the other cores have their own input. Saved in Macros/<game id>.json.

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

@MainActor
final class MacroFeature: PlayerFeature {
    private var recorder: MacroRecorder?
    private var player: Task<Void, Never>?
    /// Keys the running macro holds down.
    private var held: Set<Int> = []
    private weak var pill: UIButton?
    private var observer: NSObjectProtocol?

    override init(context: PlayerContext) {
        super.init(context: context)
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
    }

    var isRecording: Bool { recorder != nil }
    var isPlaying: Bool { player != nil }

    override func shutdown() {
        recorder = nil
        context.keyRouter?.onPress = nil
        stopPlaying()
        pill?.removeFromSuperview()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    // MARK: Record

    func startRecording() {
        guard let router = context.keyRouter else { return }
        stopPlaying()
        recorder = MacroRecorder()
        router.onPress = { [weak self] key, down in
            guard let self, self.recorder != nil else { return }
            self.recorder?.add(keyCode: key.keyCode, down: down, time: CACurrentMediaTime())
            if self.recorder?.isFull == true { self.stop() }
        }
        showPill("Recording. Tap to stop", symbol: "record.circle", color: .systemRed)
        context.gameLog.add("macro: recording")
    }

    private func finishRecording() {
        guard var recording = recorder else { return }
        recorder = nil
        context.keyRouter?.onPress = nil
        let steps = recording.finish(time: CACurrentMediaTime())
        guard !steps.isEmpty else {
            context.toast("Nothing was pressed, so no macro was saved")
            return
        }
        let id = context.game().id
        var list = MacroStore.load(id)
        let macro = GameMacro(name: "Macro \(list.count + 1)", steps: steps)
        list.append(macro)
        MacroStore.save(list, for: id)
        context.gameLog.add("macro: saved \(macro.name), \(macro.presses) presses, \(String(format: "%.1f", macro.duration)) s")
        context.toast("\(macro.name) saved: \(macro.presses) presses")
    }

    // MARK: Play

    func play(_ macro: GameMacro) {
        stop()
        guard !macro.steps.isEmpty else { return }
        showPill(macro.loops ? "\(macro.name) repeats. Tap to stop" : "\(macro.name). Tap to stop", symbol: "stop.circle.fill", color: .systemIndigo)
        let speed = max(0.25, macro.speed)
        player = Task { @MainActor [weak self] in
            repeat {
                let begin = CACurrentMediaTime()
                for step in macro.steps {
                    let wait = step.at / speed - (CACurrentMediaTime() - begin)
                    if wait > 0.001 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                    guard !Task.isCancelled, let self else { return }
                    self.press(step.keyCode, step.down)
                }
                // A breath between rounds, so a loop of one tap doesn't flood the game.
                try? await Task.sleep(nanoseconds: 120_000_000)
            } while macro.loops && !Task.isCancelled
            guard !Task.isCancelled else { return }
            self?.stopPlaying()
        }
    }

    private func press(_ keyCode: Int, _ down: Bool) {
        if down { held.insert(keyCode) } else { held.remove(keyCode) }
        context.keyRouter?.press(PadKey.fromKeyCode(keyCode), down)
    }

    private func stopPlaying() {
        player?.cancel()
        player = nil
        for keyCode in held { context.keyRouter?.press(PadKey.fromKeyCode(keyCode), false) }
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
        guard let host = context.webView?.superview else { return }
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
