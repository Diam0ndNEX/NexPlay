import SwiftUI
import UIKit

// 11.1.0: macros and screen effects for the engines that draw outside the web view: XP/VX/VX Ace (mkxp), 2000/2003
// (EasyRPG) and Windows games. The player makes one, calls `heard` for every key its touch controls and controllers
// press, and shows `EngineExtrasDisplay` / `EngineExtrasMacros` in its in-game menu.

@MainActor
final class EngineExtras: ObservableObject {
    let gameID: UUID
    let macros: MacroRunner
    @Published private(set) var options: AssistOptions
    private let surface: () -> UIView?
    /// The effect goes right under this view (the touch controls); nil = on top.
    private let below: () -> UIView?
    private weak var layer: ScreenEffectView?

    init(game: Game, name: String, surface: @escaping () -> UIView?, below: @escaping () -> UIView?,
         press: @escaping (PadKey, Bool) -> Void) {
        gameID = game.id
        self.surface = surface
        self.below = below
        options = AssistOptions.load(for: game.id)
        TestLinkGame.press = press
        macros = MacroRunner(gameID: game.id, surface: surface, press: press,
                             toast: { NexBanner.show($0, symbol: "record.circle") }, log: { AppLog.log("\(name): \($0)") })
    }

    func heard(_ key: PadKey, _ down: Bool) { macros.heard(key, down) }

    func shutdown() {
        macros.shutdown()
        layer?.removeFromSuperview()
    }

    // MARK: Effects

    /// Call once the game's views are up, and after a change.
    func applyEffects() {
        let effect = ScreenEffect(rawValue: options.effect) ?? .none
        guard let host = surface() else { return }
        if layer == nil {
            guard effect != .none || options.warmth > 0 || options.dimming > 0 else { return }
            let view = ScreenEffectView(frame: host.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if let below = below(), below.superview === host { host.insertSubview(view, belowSubview: below) } else { host.addSubview(view) }
            layer = view
        }
        layer?.apply(effect: effect, strength: options.effectStrength, warmth: options.warmth, dimming: options.dimming)
    }

    func preview(_ edit: (inout AssistOptions) -> Void) {
        edit(&options)
        applyEffects()
    }

    func commit() {
        var stored = AssistOptions.load(for: gameID)
        stored.effect = options.effect
        stored.effectStrength = options.effectStrength
        stored.warmth = options.warmth
        stored.dimming = options.dimming
        stored.save(for: gameID)
    }
}

struct EngineExtrasDisplay: View {
    @ObservedObject var extras: EngineExtras

    var body: some View {
        ScreenEffectsSection(options: extras.options, preview: { edit in extras.preview(edit) }, commit: { extras.commit() })
    }
}

/// The macro page. `close` closes the menu; the macro starts once the game runs again.
struct EngineExtrasMacros: View {
    let extras: EngineExtras
    let close: () -> Void

    var body: some View {
        MacroListView(gameID: extras.gameID,
                      record: { start { extras.macros.startRecording() } },
                      play: { macro in start { extras.macros.play(macro) } })
    }

    private func start(_ action: @escaping () -> Void) {
        close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { action() }
    }
}

struct EngineExtrasMacroRow: View {
    let open: () -> Void

    var body: some View {
        NexMenuRow(title: "Macros", detail: "Record button presses and play them back, once or in a loop",
                   symbol: "record.circle", accessory: .chevron) { open() }
    }
}
