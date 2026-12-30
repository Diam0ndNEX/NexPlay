import SwiftUI
import UIKit

// 7.0.0: Windows games in NexPlay's library. A game's files stay in NexPlay's Games/<id> folder; a link to that folder
// sits on the Windows drive as C:\NexPlay\<id>. 8.0.0: BCD's engine is compiled into NexPlay (WindowsEngine.swift):
// the game becomes an entry of the engine's library (NexWindowsHost.addGame) and starts in-process with NexPlay's JIT,
// NexPlay's loading screen and BCD's session code (Wine, FEX, DXMT).
// BCD: https://github.com/thebcd69/bcd-games. Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games).

enum WindowsGameFiles {
    /// Program names that are never the game: installers, redistributables, crash reporters, helpers.
    private static let skipped = ["unins", "uninstall", "setup", "install", "vcredist", "vc_redist", "dxsetup", "dxwebsetup",
                                  "directx", "dotnet", "netfx", "ndp4", "oalinst", "physx", "crashhandler", "crashreport",
                                  "crashpad", "unitycrashhandler", "ue4prereq", "ueprereq", "prereq", "notification_helper",
                                  "cefsharp", "cefprocess", "subprocess", "steamerrorreporter", "easyanticheat", "be_service",
                                  "dowser", "zsync", "7z", "winrar", "update", "patch"]

    /// Never a game: uninstallers and runtime installers.
    private static let redistributables = ["unins", "uninstall", "vcredist", "vc_redist", "dxsetup", "dxwebsetup", "directx",
                                           "dotnet", "netfx", "ndp4", "oalinst", "physx", "ue4prereq", "ueprereq", "prereq"]

    /// The game's main program, relative to its folder: the shallowest .exe that isn't a helper, the biggest at that
    /// depth. Nil when the folder has no Windows program or holds a Java game.
    static func mainExecutable(in root: URL) -> String? {
        let fm = FileManager.default
        var level = [root]
        var best: [(size: Int, url: URL)] = []
        // 8.18.1: programs with helper-like names (setup, update, patch...) are the last choice, not refused: a
        // game whose only .exe is called e.g. "Game_update.exe" was rejected as "only Windows program files".
        var fallback: [(size: Int, url: URL)] = []
        var hasJava = false
        for _ in 0...4 {
            var next: [URL] = []
            for dir in level {
                let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                        options: [.skipsHiddenFiles])) ?? []
                for kid in kids {
                    let values = try? kid.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    if values?.isDirectory == true {
                        next.append(kid)
                        continue
                    }
                    let ext = kid.pathExtension.lowercased()
                    if ext == "jar" { hasJava = true }
                    guard ext == "exe" else { continue }
                    let name = kid.deletingPathExtension().lastPathComponent.lowercased()
                    if skipped.contains(where: { name.hasPrefix($0) || name.contains("crash") }) {
                        if !redistributables.contains(where: { name.hasPrefix($0) }) { fallback.append((values?.fileSize ?? 0, kid)) }
                        continue
                    }
                    best.append((values?.fileSize ?? 0, kid))
                }
            }
            if !best.isEmpty { break }
            level = next
        }
        if hasJava { return nil }
        guard let pick = best.max(by: { $0.size < $1.size }) ?? fallback.max(by: { $0.size < $1.size }) else { return nil }
        return GameScanner.relativePath(of: pick.url, in: root)
    }

    /// Every .exe in the game's folder (four levels deep), relative to it, sorted.
    static func allExecutables(in root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var found: [String] = []
        for case let url as URL in walker {
            if walker.level > 5 { walker.skipDescendants(); continue }
            if url.pathExtension.lowercased() == "exe" { found.append(GameScanner.relativePath(of: url, in: root)) }
            if found.count >= 200 { break }
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func detect(in root: URL) -> DetectedGame? {
        mainExecutable(in: root).map { DetectedGame(engine: .windows, entry: $0) }
    }

    /// The title from the program's name ("Hollow_Knight.exe" -> "Hollow Knight").
    static func title(for entry: String) -> String {
        let name = ((entry as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.replacingOccurrences(of: "_", with: " ")
    }

    /// 12.1.0: the program's own name for itself; else its file name, or the folder's when the file name says nothing
    /// ("nx.exe", "game.exe").
    static func title(for entry: String, in root: URL) -> String {
        let exe = root.appendingPathComponent(entry)
        if let name = WindowsPE.productName(exe) { return name }
        let plain = title(for: entry)
        guard plain.count <= 3 || ["game", "play", "start", "main", "app", "run"].contains(plain.lowercased()) else { return plain }
        let folder = exe.deletingLastPathComponent()
        guard folder.standardizedFileURL.path != root.standardizedFileURL.path else { return plain }
        let name = folder.lastPathComponent.replacingOccurrences(of: "_", with: " ")
        return ["bin", "win", "win32", "win64", "x64", "x86", "windows", "release", "build"].contains(name.lowercased()) ? plain : name
    }

    /// The program a game starts: its chosen .exe, else its entry when that is an .exe, else a fresh look.
    static func program(for game: Game) -> String? {
        if let exe = game.exePath, !exe.isEmpty { return exe }
        if game.entry.lowercased().hasSuffix(".exe") { return game.entry }
        // 8.19.0: the folder walk is remembered per game folder (routing asks while the library redraws);
        // `forget` clears it when a game is installed, updated or deleted.
        let folder = Paths.folder(for: game).path
        cacheLock.lock()
        if let known = programCache[folder] {
            cacheLock.unlock()
            return known.isEmpty ? nil : known
        }
        cacheLock.unlock()
        let found = mainExecutable(in: Paths.folder(for: game))
        cacheLock.lock()
        programCache[folder] = found ?? ""
        cacheLock.unlock()
        return found
    }

    private static var programCache: [String: String] = [:]
    private static let cacheLock = NSLock()

    static func forget(_ game: Game) {
        cacheLock.lock()
        programCache[Paths.folder(for: game).path] = nil
        cacheLock.unlock()
    }
}

/// 8.4.0: installers and redistributables that come with a PC game (setup.exe, vcredist, DirectX, PhysX...). Wine runs once
/// per app launch, so installing and playing are two launches: Run Installer starts one in place of the game's program,
/// and the game page then says "Restart and Play".
/// 8.7.0: the Windows game "Close NexPlay" was pressed for (the error card, Restart and Play). When NexPlay is opened again
/// within 30 minutes, the library opens that game's page, so the owner presses Play once more.
enum WindowsPendingPlay {
    private static let key = "windowsPendingPlay"

    static func note(_ id: UUID) {
        UserDefaults.standard.set("\(id.uuidString)|\(Date().timeIntervalSince1970)", forKey: key)
    }

    /// The game to show, once; nil when there is none or the note is older than 30 minutes.
    static func take() -> UUID? {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        let parts = raw.split(separator: "|")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let time = Double(parts[1]),
              Date().timeIntervalSince1970 - time < 1800 else { return nil }
        return id
    }
}

enum WindowsInstallers {
    private static let prefixes = ["setup", "install", "vcredist", "vc_redist", "dxsetup", "dxwebsetup", "directx", "dotnet",
                                   "netfx", "ndp4", "oalinst", "physx", "ue4prereq", "ueprereq", "prereq", "redist"]

    /// The game's installers, relative to its folder (never an uninstaller).
    static func list(in root: URL) -> [String] {
        WindowsGameFiles.allExecutables(in: root).filter { path in
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
            if name.hasPrefix("unins") || name.hasPrefix("uninstall") { return false }
            let folder = (path as NSString).deletingLastPathComponent.lowercased()
            return prefixes.contains(where: { name.hasPrefix($0) }) || folder.contains("redist") || folder.contains("_commonredist")
        }
    }

    /// The installer the next start of a game runs in place of its program (one start only, kept in memory).
    @MainActor private static var pending: [UUID: String] = [:]
    /// The game whose installer ran this launch.
    @MainActor static var ranFor: UUID?

    @MainActor static func runNext(_ installer: String, for gameID: UUID) {
        pending[gameID] = installer
        ranFor = gameID
    }

    /// The installer to start instead of the game's program, once.
    @MainActor static func take(for gameID: UUID) -> String? {
        pending.removeValue(forKey: gameID)
    }
}

/// The link from BCD's Windows drive to a NexPlay game folder.
enum WindowsLibraryLink {
    /// BCD's C: drive (Documents/wine/drive_c, as BCD's LibraryModel.drive).
    static var drive: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("wine/drive_c", isDirectory: true)
    }

    /// True once BCD has set up its Windows drive (its first start in Windows Games).
    static var driveReady: Bool {
        FileManager.default.fileExists(atPath: drive.appendingPathComponent("windows", isDirectory: true).path)
    }

    static func linkURL(for game: Game) -> URL {
        drive.appendingPathComponent("NexPlay", isDirectory: true).appendingPathComponent(game.id.uuidString)
    }

    /// The program's path on BCD's drive ("NexPlay/<id>/Game/game.exe") and its Windows path.
    static func paths(for game: Game, program: String) -> (relative: String, windows: String) {
        let relative = "NexPlay/\(game.id.uuidString)/\(program)"
        return (relative, "C:\\" + relative.replacingOccurrences(of: "/", with: "\\"))
    }

    /// Makes (or repairs) C:\NexPlay\<id> pointing at the game's folder.
    static func make(for game: Game) throws {
        let fm = FileManager.default
        let link = linkURL(for: game)
        let target = Paths.folder(for: game)
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let current = try? fm.destinationOfSymbolicLink(atPath: link.path), current == target.path { return }
        try? fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
    }

    static func remove(for game: Game) {
        let link = linkURL(for: game)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil {
            try? FileManager.default.removeItem(at: link)
        }
    }
}

/// The screen of a Windows game: NexPlay's loading screen over BCD's session screen (a child view controller). The
/// loading screen stays until the session runs, shows errors, and the controller returns to the library when the
/// session ends.
@MainActor
final class WindowsLaunchController: UIViewController {
    private let game: Game
    private let store: LibraryStore
    private let onExit: () -> Void
    private var loading: LoadingScreenView!
    private var started = false
    private var finished = false
    private var playStart: Date?
    private let hud = PerformanceHUDView()
    private var hudTimer: Timer?
    private var panelButton: UIButton?
    /// 8.2.0: the NexPlay Pad over the game when its Controls Style is NexPlay Pad (BCD's touch controls are hidden then).
    private let pad = GamepadOverlayView()
    private var padReady = false
    /// 12.1.0: the player asked to quit, so an end within seconds is no crash.
    private var quitAsked = false
    private var padDone: UIButton?
    /// 8.3.1: the Windows panel while it is on screen.
    private var panelHost: UIViewController?
    #if NEXPLAY_WINDOWS
    private var session: NexWindowsSession?
    /// 8.3.1: BCD's in-game menu while the panel shows it.
    private var menuBridge: NexBCDMenuBridge?
    /// 12.2.0: full screen by itself and the button for it.
    private var fullScreen: NexWindowsFullScreen?
    #endif

    init(game: Game, store: LibraryStore, onExit: @escaping () -> Void) {
        self.game = game
        self.store = store
        self.onExit = onExit
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { nil }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }

    // 9.0.3: during a session this screen is first responder, so hardware keyboard presses come here (and not to
    // NexPlay's buttons through the focus system: Space used to press the ⋯ button) and reach the game when
    // GCKeyboard stays silent (NexWindowsKeyFallback).
    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if NEXPLAY_WINDOWS
        if started && !finished {
            let rest = NexWindowsKeyFallback.shared.began(presses)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
            return
        }
        #endif
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if NEXPLAY_WINDOWS
        let rest = NexWindowsKeyFallback.shared.ended(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        return
        #else
        super.pressesEnded(presses, with: event)
        #endif
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        #if NEXPLAY_WINDOWS
        let rest = NexWindowsKeyFallback.shared.ended(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        return
        #else
        super.pressesCancelled(presses, with: event)
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        #if NEXPLAY_WINDOWS
        NexWindowsKeyFallback.shared.releaseAll()
        #endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // 7.10.0: the shared loading screen; 8.0.0: it covers BCD's session screen until the game runs.
        loading = LoadingScreenView(gameName: game.name, art: CoverCache.cached(for: game))
        loading.frame = view.bounds
        loading.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        loading.onCancel = { [weak self] in self?.leave() }
        loading.setStage("Starting Windows…")
        view.addSubview(loading)
        hud.isHidden = true
        view.addSubview(hud)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        hud.place(in: view.bounds, insets: view.safeAreaInsets)
    }

    // 8.14.0: BCD's controls window (above the app) takes touches while this is true. When the player was closed
    // another way than `finish()`, it stayed true and the game page's Back and Play stopped reacting after a
    // Windows game. Whenever this screen is off the screen, the flag is off.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        #if NEXPLAY_WINDOWS
        NexWindowsHost.sessionOnScreen = false
        #endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if NEXPLAY_WINDOWS
        if started && !finished { NexWindowsHost.sessionOnScreen = true }
        #endif
        guard !started else { return }
        started = true
        #if NEXPLAY_WINDOWS
        NexWindowsHost.sessionOnScreen = true
        #endif
        OrientationManager.lock(.auto)
        TestLinkGame.quit = { [weak self] in self?.quitGame() }
        #if NEXPLAY_WINDOWS
        TestLinkGame.tap = { point in MetalBackedView.tap(at: point) }
        if GameScriptLink.page(of: game) != nil {
            let asked = game
            TestLinkGame.script = { code in await GameScriptLink.askWindows(asked, code) }
        }
        #endif
        // 11.1.2: asked for JIT first and then showed two restart questions on top of each other.
        if WindowsEngine.ranThisLaunch {
            failNeedsRestart("NexPlay can start one Windows game each time it opens.")
            return
        }
        // 7.12.0: the JIT sheet first when JIT is off (Settings > JIT & Performance > JIT for Games). Without it the
        // engine asks NexPlay's JIT itself when the game starts.
        let wantsJIT = UserDefaults.standard.object(forKey: SettingsKey.jitAutoForGames) as? Bool ?? true
        if WindowsEngine.unavailableReason == nil && wantsJIT && !JITManager.shared.isActive
            && JITHelperHost.unavailableReason == nil {
            loading.setStage("Waiting for JIT…")
            let sheet = JITSheetView(gameName: game.name) { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.start()
                } else {
                    self.leave()
                }
            }
            let host = UIHostingController(rootView: sheet)
            host.modalPresentationStyle = .formSheet
            present(host, animated: true)
        } else {
            start()
        }
    }

    // MARK: - Start and end

    private func start() {
        AppLog.noteGame(game.name)
        if let reason = WindowsEngine.unavailableReason {
            fail(reason, retry: false)
            return
        }
        // 8.4.0: Run Installer on the game page starts an installer once instead of the game's program.
        let installer = WindowsInstallers.take(for: game.id)
        if let installer { AppLog.log("windows: \(game.name): running installer \(installer)") }
        guard let program = installer ?? WindowsGameFiles.program(for: game) else {
            fail("No Windows program (.exe) was found in this game's folder.", retry: false)
            return
        }
        #if NEXPLAY_WINDOWS
        do {
            try WindowsLibraryLink.make(for: game)
        } catch {
            fail("NexPlay couldn't link the game onto the Windows drive: \(error.localizedDescription)", retry: true)
            return
        }
        let paths = WindowsLibraryLink.paths(for: game, program: program)
        // First the player's own lines: a line just removed there must not count as set below.
        WindowsRunEnvironment.apply(game: game, windowsPath: paths.windows)
        var arguments = game.runOptions.map { $0.argumentList.joined(separator: " ") }
        if installer == nil {
            DotNetOnWindows.prepare(game: game, program: program, windowsPath: paths.windows)
            NWJSOnWindows.prepare(game: game, program: program, windowsPath: paths.windows)
            WgpuOnWindows.prepare(game: game, program: program, windowsPath: paths.windows)
            if game.isGodotDesktop {
                arguments = GodotOnWindows.prepare(game: game, windowsPath: paths.windows, arguments: arguments)
            } else {
                WindowsOpenGL.prepare(game: game, program: program, windowsPath: paths.windows)
            }
        }
        guard NexWindowsHost.addGame(relativePath: paths.relative, title: game.name, arguments: arguments) else {
            fail("The Windows engine couldn't add this game to its library.", retry: true)
            return
        }
        if installer == nil, game.windowsInfo == nil || game.windowsInfo?.api == "GDI",
           let info = WindowsPE.inspect(program: program, in: Paths.folder(for: game)) {
            store.mutate(game.id) { $0.windowsInfo = info }
        }
        engineWindows.remember()
        let current = session ?? makeSession()
        loading.setStage("Loading game…")
        let keeper = NexWindowsFullScreen(game: currentGame)
        keeper.isCovered = { [weak self] in self?.panelHost != nil }
        keeper.prepare()
        fullScreen = keeper
        current.play(windowsPath: paths.windows)
        #else
        fail(WindowsEngine.unavailableReason ?? "This build has no Windows engine.", retry: false)
        #endif
    }

    #if NEXPLAY_WINDOWS
    private let engineWindows = WindowsEngineWindows()

    private func makeSession() -> NexWindowsSession {
        let made = NexWindowsSession { [weak self] event in
            self?.handle(event)
        }
        session = made
        let child = made.controller
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(child.view, at: 0)
        child.didMove(toParent: self)
        return made
    }

    private func handle(_ event: NexWindowsSession.Event) {
        switch event {
        case .stage(let text):
            loading.setStage(text)
        case .started:
            playStart = Date()
            AppLog.log("windows: \(game.name): session running")
            fullScreen?.start(choice: currentGame.windowsFullScreen)
            UIView.animate(withDuration: 0.35, animations: { self.loading.alpha = 0 }, completion: { _ in
                self.loading.isHidden = true
            })
            applyControlsStyle()
            addPanelButton()
            // 9.0.1: the hardware keyboard's key handler back to the engine (a web game may have taken it).
            HardwareInput.shared.reattachKeyboard()
            becomeFirstResponder()
            // 8.3.2: Show Stats on = BCD's HUD in NexPlay's layout.
            if currentGame.statsOverlay == true { NexBCDHUD.show(true) }
            view.bringSubviewToFront(hud)
        case .ended:
            AppLog.log("windows: \(game.name): session ended")
            #if NEXPLAY_WINDOWS
            let code = wine_process_exit_code()
            let seconds = playStart.map { Date().timeIntervalSince($0) } ?? 0
            AppLog.log("windows: exit code \(code) after \(Int(seconds)) s")
            NexWindowsHost.dumpEngineLog("session ended")
            WindowsOpenGL.sessionEnded(game)
            engineWindows.hideNew()
            fullScreen?.stop()
            // 12.1.0: a game that stops right after its start used to vanish without a word (Celeste 64 before 12.1.0).
            if code != 0, seconds < 20, !quitAsked {
                failClosedByItself(code: Int(code), seconds: Int(seconds))
                return
            }
            #endif
            finish()
        case .failed(let message):
            fail(NexBCDWords.nexplay(message), retry: true)
        case .needsRestart(let message):
            failNeedsRestart(message)
        case .menu(let open):
            if open { presentPanel() } else { dismissPanel() }
        }
    }

    // MARK: Controls Style (8.2.0)

    private var currentGame: Game { store.game(id: game.id) ?? game }

    /// NexPlay Pad: NexPlay's overlay sends keys and mouse buttons into Wine; PC Controls: BCD's own touch controls.
    private func applyControlsStyle() {
        let style = ControlsStyle.resolved(for: currentGame)
        NexWindowsPadInput.applyStyle(style)
        AppLog.log("windows: \(game.name): controls style \(style.title)")
        if style == .nexPad {
            if !padReady { configurePad() }
            pad.isHidden = !currentGame.gamepad
        } else {
            if pad.isEditing { pad.endEditing(save: false) }
            pad.releaseAll()
            NexWindowsPadInput.releaseAll()
            pad.isHidden = true
        }
        if let panelButton { view.bringSubviewToFront(panelButton) }
        extras.applyEffects()
    }

    /// 11.1.0: macros and screen effects (EngineExtras.swift). Macros hear the NexPlay Pad; PC Controls and
    /// controllers go straight into the Windows engine.
    private lazy var extras = EngineExtras(game: game, name: "windows", surface: { [weak self] in self?.view },
                                           below: { [weak self] in
                                               guard let self else { return nil }
                                               return self.pad.superview == nil ? self.panelButton : self.pad
                                           },
                                           press: { key, down in NexWindowsPadInput.key(key, down) })

    private func configurePad() {
        padReady = true
        let prefs = ControlPrefs.current()
        let gameID = game.id
        let current = game
        pad.frame = view.bounds
        pad.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pad.setProfile(prefs.display(LayoutStore.load(for: game)))
        pad.onKey = { [weak self] key, down in
            self?.extras.heard(key, down)
            NexWindowsPadInput.key(key, down)
        }
        pad.onAction = { [weak self] action, down in self?.padAction(action, down) }
        pad.onSave = { profile in LayoutStore.save(prefs.stored(profile), for: gameID) }
        pad.onReset = {
            LayoutStore.reset(gameID)
            return prefs.display(LayoutStore.load(for: current))
        }
        pad.onPreset = { preset in prefs.display(preset.profile) }
        pad.onEditItem = { [weak self] item, done in
            let editor = ControlEditorView(item: item) { result in done(result) }
            let host = UIHostingController(rootView: editor)
            host.modalPresentationStyle = .formSheet
            self?.present(host, animated: true)
        }
        pad.onConfirmReset = { [weak self] reset in
            let alert = UIAlertController(title: "Reset Controls?", message: "This game's buttons go back to the default layout.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { _ in reset() })
            self?.present(alert, animated: true)
        }
        pad.onEditingChanged = { [weak self] editing in
            guard let self else { return }
            self.panelButton?.isHidden = editing
            self.showPadDone(editing)
            if !editing { self.pad.isHidden = !self.currentGame.gamepad }
        }
        view.addSubview(pad)
    }

    /// App actions from the NexPlay Pad over a Windows game.
    private func padAction(_ action: ControlAction, _ down: Bool) {
        switch action {
        case .mouseLeft, .mouseRight:
            NexWindowsPadInput.mouse(right: action == .mouseRight, down: down)
        case .showKeyboard:
            if down { NexWindowsPadInput.toggleKeyboard() }
        case .gamePanel:
            if down { openPanel() }
        default:
            break
        }
    }

    /// Done over the pad's edit mode (the web player uses its control bar's pencil for this).
    private func showPadDone(_ on: Bool) {
        if !on {
            padDone?.removeFromSuperview()
            padDone = nil
            return
        }
        guard padDone == nil else { return }
        var config = UIButton.Configuration.filled()
        config.title = "Done"
        config.image = UIImage(systemName: "checkmark")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor(NexColor.accent)
        config.baseForegroundColor = UIColor(NexColor.onAccent)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            NexHaptics.success()
            self?.pad.endEditing(save: true)
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
        ])
        padDone = button
    }

    private func setControlsStyle(_ style: ControlsStyle?) {
        store.mutate(game.id) { $0.controlsStyle = style }
        applyControlsStyle()
    }

    /// 8.2.1: a layout preset for the game's style: the NexPlay Pad's layout, or BCD's touch layout.
    private func applyPreset(_ preset: LayoutPreset) {
        if ControlsStyle.resolved(for: currentGame) == .nexPad {
            if !padReady { configurePad() }
            if pad.isEditing { pad.endEditing(save: false) }
            pad.applyPreset(preset)
            if !currentGame.gamepad { store.mutate(game.id) { $0.gamepad = true } }
            pad.isHidden = false
        } else {
            PCControls.applyPreset(preset.profile)
        }
        AppLog.log("windows: \(game.name): preset \(preset.title)")
    }

    private func editControls() {
        if ControlsStyle.resolved(for: currentGame) == .nexPad {
            if !padReady { configurePad() }
            pad.isHidden = false
            pad.beginEditing()
        } else {
            NexWindowsPadInput.editPCControls()
        }
    }
    #endif

    /// The ⋯ button over the game: NexPlay's Windows panel (HUD, log, quit). BCD's own in-game menu stays as it is.
    private func addPanelButton() {
        guard panelButton == nil else { return }
        var more = UIButton.Configuration.filled()
        more.image = UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        more.baseBackgroundColor = UIColor.black.withAlphaComponent(0.45)
        more.baseForegroundColor = .white
        more.cornerStyle = .capsule
        let button = UIButton(configuration: more, primaryAction: UIAction { [weak self] _ in self?.openPanel() })
        button.accessibilityLabel = "Windows panel"
        button.alpha = 0.6
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30),
        ])
        panelButton = button
    }

    /// 8.3.1: while a game runs, the panel is BCD's in-game menu (opened through BCD, so its controller and pause
    /// handling stay BCD's); NexPlay draws it (`.menu` events). Before that, NexPlay's panel alone.
    private func openPanel() {
        #if NEXPLAY_WINDOWS
        if let session, session.isRunning {
            session.openMenu()
            return
        }
        #endif
        presentPanel()
    }

    private func presentPanel() {
        guard panelHost == nil else { return }
        var panel = WindowsPanelView(
            gameName: game.name,
            hudOn: hudShown,
            onToggleHUD: { [weak self] in self?.toggleHUD() },
            onRestart: nil,
            onExit: { [weak self] in
                self?.closePanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.quitGame() }
            }
        )
        panel.onClose = { [weak self] in self?.closePanel() }
        #if NEXPLAY_WINDOWS
        panel.controls = WindowsPanelView.Controls(
            game: currentGame,
            onStyle: { [weak self] style in self?.setControlsStyle(style) },
            onEdit: { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.editControls() }
            },
            onPreset: { [weak self] preset in self?.applyPreset(preset) }
        )
        panel.extras = extras
        if let session, session.isRunning {
            let bridge = NexBCDMenuBridge()
            menuBridge = bridge
            panel.bcd = bridge.part
            panel.isFullScreen = fullScreen?.isWindowed == false
            panel.onFullScreen = { [weak self] in
                self?.closePanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.toggleFullScreen() }
            }
        }
        #endif
        #if NEXPLAY_WINDOWS
        NexWindowsHost.panelOpen = true
        #endif
        let host = NexMenuHostingController(rootView: panel)
        panelHost = host
        var top: UIViewController = self
        while let next = top.presentedViewController { top = next }
        top.present(host, animated: true)
    }

    #if NEXPLAY_WINDOWS
    /// 12.2.0: switches the game and remembers what it switched to for the next start.
    private func toggleFullScreen() {
        fullScreen?.toggle { [weak self] full in
            guard let self else { return }
            self.store.mutate(self.game.id) { $0.windowsFullScreen = full }
            AppLog.log("windows: \(self.game.name): starts \(full ? "in full screen" : "in a window") from now on")
        }
    }
    #endif

    /// X, the dim or Resume: closes BCD's menu too.
    private func closePanel() {
        #if NEXPLAY_WINDOWS
        if menuBridge != nil { session?.closeMenu() }
        #endif
        dismissPanel()
    }

    private func dismissPanel() {
        #if NEXPLAY_WINDOWS
        NexWindowsHost.panelOpen = false
        menuBridge?.dispose()
        menuBridge = nil
        #endif
        guard let host = panelHost else { return }
        panelHost = nil
        host.presentingViewController?.dismiss(animated: true) { [weak self] in
            // 9.0.3: the keyboard back to the game after the panel.
            self?.becomeFirstResponder()
        }
    }

    /// 8.3.2: while a game runs with the engine, the HUD is BCD's own (real frame times) in NexPlay's layout.
    private var hudShown: Bool {
        #if NEXPLAY_WINDOWS
        if let session, session.isRunning { return NexBCDHUD.isShown }
        #endif
        return !hud.isHidden
    }

    private func toggleHUD() {
        let on = !hudShown
        store.mutate(game.id) { $0.statsOverlay = on }
        #if NEXPLAY_WINDOWS
        if let session, session.isRunning {
            showNexHUD(false)
            NexBCDHUD.show(on)
            return
        }
        #endif
        showNexHUD(on)
    }

    /// NexPlay's own plate (no frame rate: NexPlay can't see Wine's frames), before the session runs.
    private func showNexHUD(_ on: Bool) {
        hud.isHidden = !on
        hudTimer?.invalidate()
        hudTimer = nil
        guard on else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        hud.context = "PC"
        hud.update(fps: nil)
        hud.place(in: view.bounds, insets: view.safeAreaInsets)
        view.bringSubviewToFront(hud)
        hudTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hud.update(fps: nil)
                self.hud.place(in: self.view.bounds, insets: self.view.safeAreaInsets)
            }
        }
    }

    /// Quit Game in the Windows panel: the engine ends the session, then `.ended` returns to the library.
    private func quitGame() {
        quitAsked = true
        #if NEXPLAY_WINDOWS
        if let session, session.isRunning {
            session.quit()
            return
        }
        #endif
        leave()
    }

    /// Back to the library before a session runs (Cancel, an error card, the JIT sheet's Not Now).
    private func leave() {
        quitAsked = true
        #if NEXPLAY_WINDOWS
        if let session, session.isRunning {
            session.quit()
            return
        }
        #endif
        finish()
    }

    /// The session ended (or never started): count the time and go back to the library.
    private func finish() {
        guard !finished else { return }
        finished = true
        #if NEXPLAY_WINDOWS
        NexWindowsHost.sessionOnScreen = false
        #endif
        dismissPanel()
        hudTimer?.invalidate()
        hudTimer = nil
        #if NEXPLAY_WINDOWS
        session?.stopWatching()
        fullScreen?.stop()
        fullScreen = nil
        #endif
        if let start = playStart {
            let seconds = Date().timeIntervalSince(start)
            playStart = nil
            store.mutate(game.id) {
                $0.playSeconds += seconds
                $0.lastPlayed = Date()
                $0.playCount += 1
                if seconds >= 120 { $0.lastGoodRuntime = .windows }
            }
        }
        #if NEXPLAY_WINDOWS
        extras.shutdown()
        pad.releaseAll()
        NexWindowsPadInput.releaseAll()
        #endif
        AppLog.noteGame(nil)
        OrientationManager.unlock()
        onExit()
    }

    /// 8.3.1: a second Windows game this launch. Wine runs once per launch, so only closing NexPlay helps.
    private func failNeedsRestart(_ message: String) {
        AppLog.log("windows: \(game.name): needs a restart (a Windows game already ran this launch)")
        loading.isHidden = false
        loading.alpha = 1
        view.bringSubviewToFront(loading)
        let actions = [
            LoadingAction("Close NexPlay", symbol: "power", primary: true) {
                AppLog.log("windows: closing NexPlay for the next Windows game")
                WindowsPendingPlay.note(self.game.id)
                _ = AppLog.shared.text
                exit(0)
            },
            LoadingAction("Back to Library", symbol: "chevron.backward") { [weak self] in
                self?.leave()
            },
        ]
        loading.showError(what: "Restart NexPlay to play", why: message + " After closing, open NexPlay again and press Play.",
                          actions: actions)
    }

    /// 12.1.0: the game ended by itself, with an error, within seconds. The engine tries another setting at the next start
    /// (AutoTune), which needs a new launch of NexPlay.
    private func failClosedByItself(code: Int, seconds: Int) {
        dismissPanel()
        pad.releaseAll()
        pad.isHidden = true
        panelButton?.isHidden = true
        loading.isHidden = false
        loading.alpha = 1
        view.bringSubviewToFront(loading)
        let lines = AppLog.shared.text.split(separator: "\n").filter { $0.contains("windows:") || $0.contains("err:") || $0.contains("[autotune]") }.suffix(60)
        loading.setLog(lines.map { String($0.prefix(300)) })
        let actions = [
            LoadingAction("Close NexPlay", symbol: "power", primary: true) {
                AppLog.log("windows: closing NexPlay to try the game again")
                WindowsPendingPlay.note(self.game.id)
                _ = AppLog.shared.text
                exit(0)
            },
            LoadingAction("Copy Log for Claude", symbol: "doc.on.doc") {
                UIPasteboard.general.string = DeviceInfo.report() + "\n\n" + lines.joined(separator: "\n")
            },
            LoadingAction("Back to Library", symbol: "chevron.backward") { [weak self] in self?.leave() },
        ]
        loading.showError(what: "\(game.name) closed by itself",
                          why: "It stopped after \(max(seconds, 1)) seconds with error \(String(UInt32(truncatingIfNeeded: code), radix: 16)). NexPlay may try another setting at the next start: close NexPlay, open it again and press Play.",
                          actions: actions)
    }

    private func fail(_ message: String, retry: Bool) {
        AppLog.log("windows: \(game.name): \(message)")
        loading.isHidden = false
        loading.alpha = 1
        view.bringSubviewToFront(loading)
        let lines = AppLog.shared.text.split(separator: "\n").filter { $0.contains("windows") || $0.contains("jit:") }.suffix(40)
        loading.setLog(lines.map(String.init))
        var actions: [LoadingAction] = []
        if retry {
            actions.append(LoadingAction("Try Again", symbol: "arrow.clockwise", primary: true) { [weak self] in
                guard let self else { return }
                self.loading.resetToLoading("Starting Windows…")
                self.start()
            })
        }
        actions.append(LoadingAction("Copy Log for Claude", symbol: "doc.on.doc") {
            UIPasteboard.general.string = DeviceInfo.report() + "\n\n" + lines.joined(separator: "\n")
        })
        actions.append(LoadingAction("Back to Library", symbol: "chevron.backward", primary: !retry) { [weak self] in
            self?.leave()
        })
        loading.showError(what: message, why: nil, actions: actions)
    }
}

#if NEXPLAY_WINDOWS
/// 12.1.0: what games on .NET (5 and later) need to run in one process with Wine and the translator. Seen with Celeste 64
/// on the owner's iPad: it closed after 1 second, then hung, then ran at 60 frames per second. .NET Framework and Mono
/// games ignore these. Lines the owner set win.
enum DotNetOnWindows {
    private static let lines: [(name: String, value: String)] = [
        // The memory cleaner reserves 256 GB of addresses; an iOS app has no gap that big ("GC heap initialization failed
        // with error 0x8007000E"). 16 GB, in hexadecimal.
        ("DOTNET_GCRegionRange", "400000000"),
        // Code pages mapped twice (one to write, one to run).
        ("DOTNET_EnableWriteXorExecute", "0"),
        // Three things that stop the game's threads from outside; one of them can be stopped while it holds the
        // translator's lock, and everything waits for ever: compiling again in the background, cleaning memory in the
        // background, and forcing a thread to a safe place (without it .NET waits until the thread gets there).
        ("DOTNET_TieredCompilation", "0"),
        ("DOTNET_gcConcurrent", "0"),
        ("DOTNET_ThreadSuspendInjection", "0"),
    ]
    /// .NET 6 and older also rewrite the code of a function's stub once the function is compiled. The translator has to hear
    /// of it, or it runs the old stub for ever (OpenRA, Stardew Valley). .NET 7 stopped doing that, and .NET 8 doesn't run
    /// with these (Celeste 64).
    private static let rewriting: [(name: String, value: String)] = [
        ("MADEIRA_ANON_CAS_FLUSH", "1"),
        ("MADEIRA_ALIAS_HONOR_PROT", "1"),
    ]

    static func prepare(game: Game, program: String, windowsPath: String) {
        guard WindowsPE.isDotNet(program: program, in: Paths.folder(for: game)) else { return }
        let profile = GameProfile(windowsPath: windowsPath)
        var added: [String] = []
        let version = WindowsPE.dotNetVersion(program: program, in: Paths.folder(for: game))
        for line in lines + ((version ?? 8) < 7 ? rewriting : []) where profile.get("env." + line.name) == nil {
            profile.set("env." + line.name, line.value)
            added.append(line.name)
        }
        if !added.isEmpty { AppLog.log("windows: \(game.name): .NET \(version.map(String.init) ?? "game"), set \(added.joined(separator: ", "))") }
    }
}

/// 12.1.0: games in NW.js (RPG Maker MV/MZ and other HTML5 games with their Windows program): a whole Chromium. Seen with
/// Karryn's Prison on the owner's iPad: closed after 24 seconds, runs at 60 frames per second with these. Lines the owner
/// set win.
enum NWJSOnWindows {
    private static let lines: [(name: String, value: String)] = [
        // One process instead of five or more: each had its own copy of the Windows libraries in the memory for translated
        // code, which ran out ("[jit-pool] EXHAUSTED"). Both switches are NW.js's own way to a single process.
        ("NW_PRE_ARGS", "--single-process --disable-crash-handler=true --disable-accelerated-video-decode"),
        // nw.dll alone has 200 MB: it runs from its file instead of a copy.
        ("MADEIRA_X64_IMAGE_NOCOPY", "1"),
        // V8 asks for 8 GB of addresses to find an aligned 4 GB inside, and keeps those ("Failed to reserve memory for new
        // V8 Isolate").
        ("MADEIRA_JUMBO_HALF", "1"),
        // Every web worker takes 4 GB of addresses, and about five fit. PIXI 7 and mods start as many as there are cores
        // (Karryn's Prison: 9 when a save is loaded, and the game closed).
        ("MADEIRA_CPU_COUNT", "2"),
        // Memory for JavaScript's compiled code is cleared when it is given back. The next worker got the last one's
        // ("STALE ON COMMIT") and the game crashed.
        ("MADEIRA_ALIAS_RELEASE", "1"),
    ]

    static func prepare(game: Game, program: String, windowsPath: String) {
        let folder = Paths.folder(for: game).appendingPathComponent(program).deletingLastPathComponent()
        let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        guard names.contains("nw.dll") else { return }
        let profile = GameProfile(windowsPath: windowsPath)
        var added: [String] = []
        for line in lines where profile.get("env." + line.name) == nil {
            profile.set("env." + line.name, line.value)
            added.append(line.name)
        }
        if !added.isEmpty { AppLog.log("windows: \(game.name): NW.js game, set \(added.joined(separator: ", "))") }
    }
}

/// 12.5.3: Rust games that draw with wgpu, such as those made with Bevy, on the engine's Direct3D 12. Without these lines they
/// stop within two seconds (exit code 101, "RequestDeviceError ... Lost"). Lines the owner set win.
enum WgpuOnWindows {
    static func prepare(game: Game, program: String, windowsPath: String) {
        let root = Paths.folder(for: game)
        guard WindowsPE.usesWgpu(program: program, in: root) else { return }
        var lines: [(key: String, value: String)] = [
            // wgpu asks for a fence that could be shared with other programs. It never shares it, but the engine refuses such
            // a fence unless told otherwise, and wgpu then gives up the graphics device.
            ("d3d12-fence-flags", "1"),
            // Wine's old shader compiler can't compile wgpu's shaders; the engine brings Microsoft's newer one along...
            ("env.MADEIRA_OPTIN_DLLS", "dxcompiler"),
            // ...which Bevy only uses by itself when the file lies in the game's folder.
            ("env.WGPU_DX12_COMPILER", "auto"),
        ]
        if let folder = WindowsPE.cargoAssetFolder(program: program, in: root) {
            lines.append(("env.BEVY_ASSET_ROOT", WindowsLibraryLink.paths(for: game, program: folder).windows))
        }
        let profile = GameProfile(windowsPath: windowsPath)
        var added: [String] = []
        for line in lines where profile.get(line.key) == nil {
            profile.set(line.key, line.value)
            added.append("\(line.key) = \(line.value)")
        }
        AppLog.log("windows: \(game.name): wgpu game (Rust)\(added.isEmpty ? "" : ", set " + added.joined(separator: "; "))")
    }
}

/// 12.0.1: the engine's OpenGL driver (gl-backend = zink, Mesa on Metal), turned on by itself for games that need it.
/// It is off until a game asks (BCDOpenGL.swift), and nothing asked except Godot games: Otto Matic stopped with "Couldn't
/// create SDL window" on the owner's iPad and runs at 60 frames per second with it. Lines the owner set win.
enum WindowsOpenGL {
    private static func triedKey(_ game: Game) -> String { "godotGLTried.\(game.id.uuidString)" }

    /// 8.7.15: the session ended (the game quit or exited by itself): NexPlay didn't close, so the crash guard is cleared.
    static func sessionEnded(_ game: Game) {
        UserDefaults.standard.removeObject(forKey: triedKey(game))
    }

    static func prepare(game: Game, program: String, windowsPath: String) {
        guard let reason = WindowsPE.openGLReason(program: program, in: Paths.folder(for: game)) else { return }
        _ = turnOn(game: game, profile: GameProfile(windowsPath: windowsPath), reason: reason)
    }

    /// False when the last start with OpenGL closed NexPlay: this start goes without it.
    static func turnOn(game: Game, profile: GameProfile, reason: String) -> Bool {
        let defaults = UserDefaults.standard
        let tried = triedKey(game)
        let weSet = "godotGLWeSet.\(game.id.uuidString)"
        // 8.7.10: NexPlay closed within seconds of a start with these settings (Project Kat, twice). The flag is set at each
        // start and cleared after 30 s of running or when the session ends; still set at the next start = NexPlay closed.
        if defaults.bool(forKey: tried) {
            if defaults.bool(forKey: weSet), BCDOpenGL.word(profile.get(BCDOpenGL.key)) == BCDOpenGL.desktop {
                profile.set(BCDOpenGL.key, nil)
            }
            defaults.set(false, forKey: weSet)
            AppLog.log("windows: \(game.name): the last start with OpenGL closed NexPlay; starting without the OpenGL settings")
            return false
        }
        defaults.set(true, forKey: tried)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { defaults.removeObject(forKey: tried) }
        if profile.get(BCDOpenGL.key) == nil {
            profile.set(BCDOpenGL.key, BCDOpenGL.desktop)
            defaults.set(true, forKey: weSet)
            AppLog.log("windows: \(game.name): OpenGL on (\(reason); \(BCDOpenGL.key) = \(BCDOpenGL.desktop))")
        }
        return true
    }
}

/// 8.7.9: a desktop Godot game started with its Windows .exe (the web runtime only shows a frozen scene for some games,
/// e.g. Project Kat). BCD gives a game no OpenGL and no Vulkan by default, so Godot stops with "your video card driver
/// does not support OpenGL 3.3". This turns on BCD's desktop OpenGL (gl-backend = zink, Mesa on Metal) for the game and,
/// for Godot 4, starts it on the OpenGL compatibility renderer (Vulkan first otherwise). Lines the owner set win.
enum GodotOnWindows {
    /// A folder named "Mono" up to three levels down (Godot Mono exports keep data_<name>/Mono).
    private static func hasMonoFolder(_ root: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in walker {
            if walker.level > 3 { walker.skipDescendants(); continue }
            if url.lastPathComponent == "Mono", (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                return true
            }
        }
        return false
    }

    static func prepare(game: Game, windowsPath: String, arguments: String?) -> String? {
        let profile = GameProfile(windowsPath: windowsPath)
        // 8.7.15: Godot Mono (C#) games: Mono aborts while the game loads ("Assertion ... mini-trampolines.c:771, condition
        // mono_thread_is_gc_unsafe_mode", exit code 3; Paper Lily and Project Kat), with JIT and with the interpreter. That
        // check fails when Mono's thread-state bookkeeping (hybrid suspend) sees a thread in its "safe" state calling
        // managed code; preemptive suspend skips that bookkeeping. BCD sets the suspend policy for Wine Mono (coop, in
        // mscoree) but Godot carries its own Mono, which never goes through mscoree. A try, not a known fix. Lines the
        // owner set win; 8.7.12's interpreter line is taken out again.
        if hasMonoFolder(Paths.folder(for: game)) {
            if profile.get("env.MONO_ENV_OPTIONS") == "--interpreter" { profile.set("env.MONO_ENV_OPTIONS", nil) }
            if profile.get("env.MONO_THREADS_SUSPEND") == nil {
                profile.set("env.MONO_THREADS_SUSPEND", "preemptive")
                AppLog.log("windows: \(game.name): Godot Mono game, env.MONO_THREADS_SUSPEND = preemptive")
            }
        }
        guard WindowsOpenGL.turnOn(game: game, profile: profile, reason: "Godot game") else { return arguments }
        let pack = Paths.folder(for: game).appendingPathComponent(game.entry)
        guard let version = GodotRuntime.packVersion(pack), version.major >= 4 else { return arguments }
        let current = arguments ?? ""
        if current.contains("--rendering-driver") || current.contains("--rendering-method") { return arguments }
        let extra = "--rendering-method gl_compatibility --rendering-driver opengl3"
        AppLog.log("windows: \(game.name): Godot \(version) on OpenGL (\(extra))")
        return current.isEmpty ? extra : current + " " + extra
    }
}
#endif

#if NEXPLAY_WINDOWS
/// 11.1.1: the engine draws the game, its touch controls and its overlays in windows of their own, above NexPlay's. They
/// stayed on top of the library after Quit Game (seen on the iPad). Everything that came after the start is hidden again.
@MainActor
final class WindowsEngineWindows {
    private var before: Set<ObjectIdentifier> = []

    private static var all: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    }

    func remember() {
        before = Set(WindowsEngineWindows.all.map { ObjectIdentifier($0) })
    }

    /// Now and twice more: the program's last threads can still show a window while they end.
    func hideNew() {
        guard !before.isEmpty else { return }
        hide()
        for delay in [1.0, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.hide() }
        }
    }

    private func hide() {
        guard LibraryModel.shared.current == nil else { return }
        for window in WindowsEngineWindows.all where !before.contains(ObjectIdentifier(window)) && !window.isHidden {
            let name = String(describing: type(of: window))
            // iOS's own windows (keyboard, text selection) have private UI... classes; a plain UIWindow is the engine's.
            if name.hasPrefix("UI") && name != "UIWindow" { continue }
            if window.isKeyWindow { WindowsEngineWindows.all.first { before.contains(ObjectIdentifier($0)) }?.makeKey() }
            window.isHidden = true
            AppLog.log("windows: hid the engine's window \(name) after the game")
        }
    }
}

/// 11.1.1: Game Settings > Run Options > Environment for Windows games (it was shown but never reached them). The lines go
/// into the engine's per-game file as env.KEY; the ones NexPlay wrote last time and the player took out are removed.
enum WindowsRunEnvironment {
    static func apply(game: Game, windowsPath: String) {
        let profile = GameProfile(windowsPath: windowsPath)
        let key = "windowsRunEnv.\(game.id.uuidString)"
        let old = UserDefaults.standard.stringArray(forKey: key) ?? []
        let pairs = game.runOptions?.environmentPairs ?? []
        for name in old where !pairs.contains(where: { $0.0 == name }) { profile.set("env.\(name)", nil) }
        for (name, value) in pairs { profile.set("env.\(name)", value) }
        if pairs.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(pairs.map { $0.0 }, forKey: key)
            AppLog.log("windows: \(game.name): \(pairs.count) environment line(s) from Run Options")
        }
    }
}
#endif
