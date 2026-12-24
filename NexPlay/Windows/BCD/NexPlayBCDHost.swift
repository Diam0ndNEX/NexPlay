// NexPlay 8.0.0: NexPlay's side of the merged Windows engine. Not part of BCD.
// BCD's app code (Wine, FEX and DXMT glue, sessions, settings) is compiled into NexPlay from NexPlay/Windows/BCD. This
// file takes the place of BCD's @main app (MadeiraApp.swift, whose init and WindowGroup are copied below) and of its
// front end (library, home, launchers): NexPlay's library starts a game, NexPlay's loading screen covers the start, and
// BCD's session engine (ContentView's session path) runs it. Only compiled in builds with the Windows engine
// (NEXPLAY_WINDOWS, NexPlayWindows.yml).
// Adapted from BCD's MadeiraApp.swift (GPL-3.0-only with BCD's additional terms; portions GPL-3.0-or-later from
// Madeira by Will Faust and Connor Gow). Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games).
import Combine
import Foundation
import GameController
import SwiftUI
import UIKit

/// The engine's process-wide set-up and the calls NexPlay makes into BCD's code.
@MainActor
enum NexWindowsHost {
    private static var started = false
    /// 12.0.0: BCD's log and feedback server is never used (LogUpload.swift, FeedbackUpload.swift).
    nonisolated static let uploadsOff = true
    /// 12.4.0: so nobody is asked to send a log either (BCDSessionRecorderLive.swift).
    nonisolated static let asksForLogs = false
    /// 8.7.9: NexPlay's Windows panel is on screen. BCD's touch-controls window (+101) took every touch while BCD's menu or
    /// starting screen was up, so the panel under it showed but its buttons did nothing (ContentView.ControlsWindow).
    nonisolated(unsafe) static var panelOpen = false
    /// 8.7.10: NexPlay's Windows game screen is up. BCD's touch-controls window (+101) lives on after a session and, with
    /// this false, passes every touch on (it took the library's Back, Play and menu buttons before).
    nonisolated(unsafe) static var sessionOnScreen = false

    /// MadeiraApp's init and its WindowGroup's onAppear, once per app run, at the first Windows game. Not at NexPlay's
    /// launch: BCD's controller services take over GameController's handlers, which NexPlay's library uses.
    static func startOnce() {
        if started { return }
        started = true
        AppLog.log("windows: starting the engine (BCD \(WindowsEngine.version ?? "unknown"))")
        // The Metal Performance HUD's insights cover the game; off unless bcd.cfg turns them on (MadeiraApp.init).
        setenv("MTL_HUD_INSIGHTS_ENABLED", "0", 0)
        // 12.0.0 (BCD 0.1.1023): one-time flags of BCD's test builds with two Wine versions; Wine 12 is the only engine.
        UserDefaults.standard.removeObject(forKey: "bcd.wine12.once")
        UserDefaults.standard.removeObject(forKey: "bcd.wine12.library.once")
        // Read the screen on the main thread; library entries take their default resolution from it.
        _ = ResolutionChoices.screen
        // Games keep running in the background only when Windows Games' settings say so (BackgroundRun.swift).
        BackgroundRun.shared.start()
        BCDLibraryController.duoNavigation = BCDDuoFeatures.active
        // MadeiraApp's onAppear: external drives, controllers, the controller hub and keyboard/mouse.
        ExternalDrives.shared.mountAll()
        GamepadInput.shared.start()
        BCDControllerHub.shared.start(.live)
        HardwareInput.shared.start()
        applyTapPointer()
    }

    /// The player chose what a finger on the game does (in-game menu or Settings), so NexPlay leaves it alone.
    static let pointerChosenKey = "nexPointerChosen"

    /// 9.0.1: BCD's default pointer is a trackpad (a finger moves a cursor, a tap clicks where that cursor is), so a tap on
    /// a menu button clicked somewhere else and games looked frozen. NexPlay uses "tap where you touch".
    /// 12.1.0: at every start until the player chooses: set only once, it was back to the trackpad on the owner's iPad.
    private static func applyTapPointer() {
        guard !UserDefaults.standard.bool(forKey: pointerChosenKey), InputSettings.shared.mode == .absolute else { return }
        InputSettings.shared.mode = .touch
        AppLog.log("windows: pointer set to tap where you touch (was trackpad)")
    }

    /// 8.7.10: the last lines of the engine's own log (Documents/bcd-log.txt: Wine and the game's output) into NexPlay's
    /// app log, so Copy Last 200 Log Lines shows why a game closed. Safe to call from any thread.
    nonisolated static func dumpEngineLog(_ why: String, lines: Int = 60) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("bcd-log.txt")
        // 8.13.8: the same old log was dumped after every unclean launch (even crashes outside Windows games):
        // skip it when the file has not changed since it was last dumped.
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let stamp = modified.map { String($0.timeIntervalSince1970) } ?? ""
        if !stamp.isEmpty, UserDefaults.standard.string(forKey: "engineLogDumpedStamp") == stamp {
            AppLog.log("engine log (\(why)): unchanged since it was last shown, not repeated")
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        UserDefaults.standard.set(stamp, forKey: "engineLogDumpedStamp")
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 24_000 ? size - 24_000 : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return }
        let tail = text.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines)
        AppLog.log("engine log (\(why)), last \(tail.count) lines:")
        for line in tail { AppLog.log("  | " + String(line.prefix(260))) }
    }

    /// The orientations BCD's session lock allows, or nil when no lock is on (NexPlay's AppDelegate asks).
    static var orientationOverride: UIInterfaceOrientationMask? {
        let lock = BCDOrientationLock.shared
        return lock.choice.locked ? lock.supported : nil
    }

    /// Makes (or updates) BCD's library entry for a program on the Windows drive (relative to C:). True when the library
    /// has it. Entries under NexPlay/ whose program is gone are removed first. (7.0.0's nexplay_bcd_add_game.)
    static func addGame(relativePath: String, title: String, arguments: String?) -> Bool {
        let model = LibraryModel.shared
        let fm = FileManager.default
        for old in model.entries where old.desktop != true && old.relativePath.lowercased().hasPrefix("nexplay/")
            && !fm.fileExists(atPath: LibraryModel.drive.appendingPathComponent(old.relativePath).path) {
            model.remove(old.id)
        }
        let key = relativePath.lowercased()
        var entry: LibraryEntry
        if let existing = model.entries.first(where: { $0.desktop != true && $0.relativePath.lowercased() == key }) {
            entry = existing
        } else if let inspected = try? LibraryModel.inspect(LibraryModel.drive.appendingPathComponent(relativePath)) {
            entry = inspected
        } else {
            entry = LibraryEntry(title: title, relativePath: relativePath, bits: 0)
        }
        entry.title = title
        entry.relativePath = relativePath
        if let arguments { entry.arguments = arguments }
        applyTapPointer()
        entry.touchControls = touchAtStart(entry.touchControls, path: key)
        model.save(entry)
        return model.entries.contains(where: { $0.relativePath.lowercased() == key })
    }

    /// This start shows the touch controls because NexPlay chose so, not the player.
    private(set) static var touchIsAutomatic = false

    /// 12.0.1: BCD starts every game without touch controls until they are turned on in its menu, so a first start on an
    /// iPad or iPhone had no way to press a key. NexPlay shows them unless a controller or (with "Hide Controls With
    /// Keyboard") a keyboard is connected. A player's own choice stays: it differs from what NexPlay chose last.
    private static func touchAtStart(_ now: Bool, path: String) -> Bool {
        let store = "nexWindowsTouchAuto"
        var chosen = UserDefaults.standard.dictionary(forKey: store) as? [String: Bool] ?? [:]
        touchIsAutomatic = now == (chosen[path] ?? false)
        guard touchIsAutomatic else { return now }
        let hidesWithKeyboard = UserDefaults.standard.object(forKey: SettingsKey.hidePadWithKeyboard) as? Bool ?? true
        let wanted = GCController.controllers().isEmpty && !(hidesWithKeyboard && GCKeyboard.coalesced != nil)
        chosen[path] = wanted
        UserDefaults.standard.set(chosen, forKey: store)
        AppLog.log("windows: touch controls \(wanted ? "on" : "off (controller or keyboard connected)")")
        return wanted
    }

    /// Turns JIT on with NexPlay's JIT (the only one in the app). `completion` gets the result and a message.
    static func enableJIT(_ completion: @escaping (Bool, String) -> Void) {
        JITManager.shared.enable { ok in
            let message = ok ? "JIT is on." : (JITManager.shared.error ?? "JIT couldn't be turned on. Open Settings > JIT & Performance.")
            completion(ok, message)
        }
    }
}

/// BCD's session screen as NexPlay shows it: ContentView (its session path) with the modifiers MadeiraApp put on it.
struct NexWindowsRoot: View {
    var body: some View {
        ContentView()
            .modifier(BCDSystemColorSchemeWatcher())
            .modifier(BCDThemeTint())
            .modifier(ClaimGamepadEvents())
    }
}

/// What ContentView shows while no session runs (BCD's front end in BCD). NexPlay's loading screen lies above it,
/// so it is only black.
struct NexWindowsIdleView: View {
    let enableJIT: () -> Void

    var body: some View {
        Color.black.ignoresSafeArea()
    }
}

/// One Windows game start: BCD's session screen and what it reports back to WindowsLaunchController.
@MainActor
final class NexWindowsSession {
    enum Event {
        case stage(String)
        case started
        case ended
        case failed(String)
        /// 8.3.1: a second Windows game this launch (Wine runs once per launch).
        case needsRestart(String)
        /// 8.3.1: BCD's in-game menu opened (true) or closed: NexPlay's Windows panel shows instead of BCD's.
        case menu(Bool)
    }

    let controller: UIViewController
    private var watchers: Set<AnyCancellable> = []
    private var running = false
    private let onEvent: (Event) -> Void

    init(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
        NexWindowsHost.startOnce()
        let host = UIHostingController(rootView: NexWindowsRoot())
        host.view.backgroundColor = .black
        controller = host
        let library = LibraryModel.shared
        library.error = nil
        library.$current
            .receive(on: DispatchQueue.main)
            .sink { [weak self] current in
                Task { @MainActor in self?.sessionChanged(current != nil) }
            }
            .store(in: &watchers)
        library.$error
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                guard let error, !error.isEmpty else { return }
                Task { @MainActor in self?.report(error) }
            }
            .store(in: &watchers)
        // One Wine session per app run: BCD's restart alert becomes NexPlay's error card.
        library.$restartNotice
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in
                guard let notice, !notice.isEmpty else { return }
                Task { @MainActor in
                    LibraryModel.shared.restartNotice = nil
                    LibraryModel.shared.error = nil
                    self?.onEvent(.needsRestart(notice))
                }
            }
            .store(in: &watchers)
        library.$menu
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] open in
                Task { @MainActor in
                    guard let self, self.running || !open else { return }
                    self.onEvent(.menu(open))
                }
            }
            .store(in: &watchers)
        library.$startingJIT
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                guard id != nil else { return }
                Task { @MainActor in self?.onEvent(.stage("Turning on JIT…")) }
            }
            .store(in: &watchers)
    }

    var isRunning: Bool { LibraryModel.shared.current != nil }

    /// Starts a library entry by its Windows path (C:\NexPlay\<id>\game.exe), as BCD's Home Screen links do.
    func play(windowsPath: String) {
        LibraryModel.shared.error = nil
        AppLog.log("windows: starting \(windowsPath)")
        ShortcutRouter.shared.handle(URL(string: ShortcutRouter.link(for: windowsPath)) ?? URL(fileURLWithPath: "/"))
    }

    /// Quits the running game (BCD's in-game menu's Quit game).
    func quit() {
        // 12.4.0: a second Quit ends a game that doesn't answer the first (BCD offered that only after 45 s, in its own menu).
        if LibraryModel.shared.endUnansweredQuit() { return }
        LibraryModel.shared.requestQuit()
    }

    /// 8.3.1: opens and closes BCD's in-game menu (NexPlay draws it: `.menu` events).
    func openMenu() {
        LibraryModel.shared.showMenu()
    }

    func closeMenu() {
        LibraryModel.shared.menu = false
    }

    func stopWatching() {
        watchers.removeAll()
    }

    private func sessionChanged(_ now: Bool) {
        if now && !running {
            running = true
            WindowsEngine.ranThisLaunch = true
            onEvent(.started)
        } else if !now && running {
            running = false
            onEvent(.ended)
        }
    }

    private func report(_ error: String) {
        guard !running else { return }
        LibraryModel.shared.error = nil
        onEvent(error == LibraryModel.restartMessage ? .needsRestart(error) : .failed(error))
    }
}
