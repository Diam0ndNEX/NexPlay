// NexPlay's code (not BCD's), 12.2.0. Compiled only with the Windows engine.
//
// Windows games in a window lose space to a title bar (Karryn's Prison on the owner's iPad: title bar above, scroll bar
// below). The Full Screen button presses the game's own key; NexPlay remembers the choice per game and presses the key by
// itself at the next start. NW.js games (RPG Maker MV and MZ) start that way unless the player chose the window.
// The engine's window census (Winios.h) says whether the game's window has a title bar. NexPlay has no Dock starts,
// the only other user of the census.

import Foundation

@MainActor
final class NexWindowsFullScreen {
    /// 12.3.0: DockStartScreen switches the census off at the start of every session that isn't its own, a moment after
    /// prepare(): NexPlay saw no window and never pressed the key. While this is true it leaves the census on.
    /// Main thread only, like DockStartScreen.
    nonisolated(unsafe) private(set) static var isLooking = false

    private let game: UUID
    private let name: String
    private let isNWJS: Bool
    private var rules: FullScreenRules
    private var timer: Timer?
    private var began = Date()
    private var looks = 0
    /// What the last look found, for the log.
    private var seen = "nothing"
    /// true while a menu covers the game: no key is pressed then.
    var isCovered: () -> Bool = { false }

    init(game: Game) {
        self.game = game.id
        name = game.name
        let program = WindowsGameFiles.program(for: game) ?? ""
        let folder = Paths.folder(for: game).appendingPathComponent(program).deletingLastPathComponent()
        isNWJS = FileManager.default.fileExists(atPath: folder.appendingPathComponent("nw.dll").path)
        rules = FullScreenRules(maxPresses: isNWJS ? 14 : 3)
    }

    /// Before the game starts, so that no window is missed.
    func prepare() {
        Self.isLooking = true
        winios_window_census_enable(1)
    }

    /// `choice`: what the player chose for this game before; nil = never.
    func start(choice: Bool?) {
        began = Date()
        guard choice ?? isNWJS else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        stopLooking()
        Self.isLooking = false
        winios_window_census_enable(0)
    }

    private func stopLooking() {
        timer?.invalidate()
        timer = nil
    }

    private func look() {
        guard timer != nil, !isCovered() else { return }
        looks += 1
        if looks == 20 && isWindowed == nil { AppLog.log("windows: \(name): full screen: no window of the game seen yet (\(seen))") }
        switch rules.step(windowed: isWindowed, now: Date().timeIntervalSince(began)) {
        case .wait: break
        case .press: pressKey(asked: false)
        case .done: stopLooking()
        }
    }

    /// The game's window has a title bar; nil: no window of the game yet.
    var isWindowed: Bool? {
        var raw = [winios_census_window](repeating: winios_census_window(), count: Int(WINIOS_CENSUS_MAX))
        let room = Int32(raw.count)
        let count = Int(winios_window_census(&raw, room))
        let windows = raw.prefix(max(0, min(count, raw.count))).map { window -> FullScreenRules.Window in
            let program = withUnsafeBytes(of: window.image) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            return FullScreenRules.Window(hasTitleBar: window.caption != 0, width: Int(window.w), height: Int(window.h),
                                          visible: window.visible != 0, program: program.lowercased())
        }
        seen = "\(windows.count) windows: " + windows.filter { $0.visible }.prefix(4).map { "\($0.program) \($0.width)x\($0.height)" }.joined(separator: ", ")
        var width: Int32 = 0
        var height: Int32 = 0
        winios_screen_size(&width, &height)
        return FullScreenRules.main(of: windows, screenWidth: Int(width), screenHeight: Int(height))?.hasTitleBar
    }

    /// The button in the ⋯ menu. `changed` gets the new state once the game has switched (true = full screen).
    func toggle(changed: @escaping (Bool) -> Void) {
        stopLooking()
        let before = isWindowed
        pressKey(asked: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let before, let after = self.isWindowed, before != after else { return }
            changed(!after)
        }
    }

    /// F4 in RPG Maker MV and MZ, Alt+Enter in most others.
    private func pressKey(asked: Bool) {
        let keys: [Int32] = isNWJS ? [0x73] : [0x12, 0x0D]
        for key in keys { winios_post_key(key, 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            for key in keys.reversed() { winios_post_key(key, 0) }
        }
        AppLog.log("windows: \(name): \(isNWJS ? "F4" : "Alt+Enter") for full screen (\(asked ? "button" : "by itself, try \(rules.presses)"))")
    }
}
