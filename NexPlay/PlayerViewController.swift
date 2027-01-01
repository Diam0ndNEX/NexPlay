import UIKit
import SwiftUI
import WebKit
import GameController
import AVFoundation
import UniformTypeIdentifiers

struct PlayerScreen: UIViewControllerRepresentable {
    let game: Game
    let store: LibraryStore
    let onExit: () -> Void

    func makeUIViewController(context: Context) -> PlayerViewController {
        PlayerViewController(game: game, store: store, onExit: onExit)
    }

    func updateUIViewController(_ uiViewController: PlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: PlayerViewController, coordinator: ()) {
        uiViewController.shutdown()
    }
}

final class PlayerViewController: GCEventViewController, WKNavigationDelegate, WKUIDelegate, UIDocumentPickerDelegate,
    UIGestureRecognizerDelegate, WKDownloadDelegate {
    private enum PickPurpose {
        case jsonRestore
        case saveImport
    }

    private var game: Game
    private let store: LibraryStore
    private let onExit: () -> Void

    private var webView: WKWebView!
    private var webTop: NSLayoutConstraint?
    private var webBottom: NSLayoutConstraint?
    private var webLeading: NSLayoutConstraint?
    private var webTrailing: NSLayoutConstraint?
    /// 8.11.0: the game's Picture options (Game Panel > Display), read once and when they change.
    private var picture = AssistOptions()
    private let statsReceiver = StatsReceiver()
    private let logReceiver = LogReceiver()
    private let exitReceiver = MessageReceiver()
    private let sizeReceiver = MessageReceiver()
    private var pictureRefreshItems: [DispatchWorkItem] = []
    private let gameLog = GameLog()
    private let gamepad = GamepadOverlayView()
    private let controlBar = ControlBarView()
    private let keySender = KeySenderField(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    /// 7.3.0: PC keys (input view of keySender) and the PC Keys / ABC bar above the keyboard.
    private let softKeyboard = SoftKeyboardView()
    private let keyboardBar = KeyboardSwitchBar()
    /// 7.3.0: covers the game in Trackpad mouse mode.
    private var trackpad: TrackpadView?
    /// 7.10.0: the shared loading screen / error card.
    private var loading: LoadingScreenView?
    private let banner = UILabel()
    private let statsLabel = UILabel()
    /// 7.11.0: replaces statsLabel.
    private let hud = PerformanceHUDView()
    private let prefs = ControlPrefs.current()

    private var speed = 1
    private var currentFPS = 0
    /// 8.3.2: the longest frame of the last second (ms), for the HUD's Report layout.
    private var worstFrameMs: Double?
    /// 10.3.0: the page's last report (frame times, scene, memory), while Show Stats is on.
    private var pageStats: HUDPageStats?
    private var pageStatsLogged = Date.distantPast
    private var statsTimer: Timer?
    private var bannerTimer: Timer?
    private var sessionStart: Date?
    private var loadStart: Date?
    private var didCountPlay = false
    private var isShutDown = false
    private var isEditingControls = false
    /// 8.2.0: BCD's touch controls when the game's Controls Style is PC Controls (engine builds only).
    private var pcControls: PCControlsLayer?
    /// 8.2.1: the game's extras (Extras.swift, ExtrasLayer.swift).
    private var extrasController: ExtrasController?
    /// 8.2.1: where the mouse is in Direct Touch mode once gyro aim or the aim zone moved it.
    private var virtualCursor: CGPoint?
    private var controllerConnected = false
    /// 9.0.0: a hardware keyboard is connected (HardwareKeyboardFeature); the pad hides unless the gamepad button
    /// asked for it this session.
    private var keyboardConnected = false
    private var padDespiteKeyboard = false
    private var keyboardHidesPad: Bool {
        keyboardConnected && !padDespiteKeyboard
            && (UserDefaults.standard.object(forKey: SettingsKey.hidePadWithKeyboard) as? Bool ?? true)
    }
    private var loadTask: Task<Void, Never>?
    private var pickPurpose: PickPurpose = .jsonRestore
    private var didWarnAboutMemory = false
    private var graphicsRetries = 0
    private var graphicsRetryPending = false
    /// 10.5.15: the game page finished loading at least once since the last load NexPlay started.
    private var pageHasLoaded = false
    private var memoryKills: [Date] = []
    private var migrationRunning = false
    private let keyRouter = KeyRouter()
    private var controllers: PhysicalControllerManager?
    private var context: PlayerContext!
    private var features: [PlayerFeature] = []
    private var featureHandlerNames: [String] = []
    private var fastForwardOn = false
    /// Loopback HTTP server for games that need a secure, cross-origin-isolated page (Godot).
    private var localServer: LocalGameServer?
    private var serverPort: UInt16?
    private var scrollTimer: Timer?
    /// Page the local server starts with instead of the entry (the Godot launcher for desktop games).
    private var launchPath: String?
    /// "Preparing…" text shown while a bundled runtime gets ready (Ren'Py builds its package on the first start).
    private let statusOverlay = UILabel()
    /// The runtime this session runs on (Godot, Ren'Py), for the Runtime menu and the retry offer.
    private var activeRuntime: String?
    private var offeredRuntimeSwitch = false
    /// 9.3.0: runtimes that already failed to start this game in this session, and the runtime the owner had chosen
    /// before NexPlay started trying others (nil = Automatic).
    private var failedRuntimes: Set<String> = []
    private var runtimeBeforeFallback: String??
    /// Files games save through download links (Twine and Ren'Py save exports), waiting for the share sheet.
    private var downloadTargets: [ObjectIdentifier: URL] = [:]

    init(game: Game, store: LibraryStore, onExit: @escaping () -> Void) {
        self.game = game
        self.store = store
        self.onExit = onExit
        super.init(nibName: nil, bundle: nil)
        // The game gets controller input through the Gamepad API instead of iOS menu navigation.
        controllerUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Auto-rotate in games (Settings) wins over the game's own orientation lock.
    private var playOrientation: OrientationMode {
        UserDefaults.standard.bool(forKey: SettingsKey.autoRotateInGames) ? .auto : game.orientation
    }

    // MARK: - View lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureAudio()

        let config = WKWebViewConfiguration()
        let handler = NexSchemeHandler(rootDirectory: Paths.folder(for: game),
                                       protectedDirectories: [Paths.entryDirectory(for: game)])
        handler.fileOverride = PlayerFeatures.fileOverride(for: game, note: { [weak self] text in
            Task { @MainActor in self?.gameLog.add(text) }
        })
        schemeHandler = handler
        handler.log = { [weak self] line in Task { @MainActor in self?.gameLog.add(line) } }
        applyMods(log: true)
        config.setURLSchemeHandler(handler, forURLScheme: NexSchemeHandler.scheme)
        config.websiteDataStore = DataStores.store(for: game)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true

        let defaults = UserDefaults.standard
        let content = config.userContentController
        content.addUserScript(WKUserScript(source: PageScripts.diagnostics, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: PageScripts.identity(version: PlayerViewController.appVersion),
                                           injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: PageScripts.keyBridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: MouseScripts.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if let locale = game.runOptions?.locale, !locale.isEmpty {
            content.addUserScript(WKUserScript(source: RunOptions.localeScript(locale), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        if game.engine == .renpy {
            content.addUserScript(WKUserScript(source: PageScripts.noServiceWorker, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if game.usesNWMode {
            let folder = (game.entry as NSString).deletingLastPathComponent
            let appFolder = NWJSApp.appFolder(entryFolder: folder, root: Paths.folder(for: game),
                                              pageName: (game.entry as NSString).lastPathComponent)
            if appFolder != folder { gameLog.add("NW.js app folder: \(appFolder.isEmpty ? "game folder" : appFolder)") }
            content.addUserScript(WKUserScript(source: PageScripts.nwShim(entryFolder: folder, appFolder: appFolder,
                                                                          pageName: (game.entry as NSString).lastPathComponent),
                                               injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if game.engine.isRPGMaker || game.engine.isWebGame {
            // 8.18.0: 1 CSS pixel = 1 point, no page zoom (see PageScripts.viewport).
            content.addUserScript(WKUserScript(source: PageScripts.viewport(force: game.engine.isRPGMaker),
                                               injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if game.engine.isRPGMaker {
            let scaling = ScreenScaling.effective(for: game, picture: AssistOptions.load(for: game.id))
            let runtime = PageScripts.rpgRuntime(pixelated: defaults.bool(forKey: SettingsKey.pixelatedScaling),
                                                 scaling: scaling)
            content.addUserScript(WKUserScript(source: runtime, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            content.addUserScript(WKUserScript(source: PageScripts.rpgSpeedups, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            content.addUserScript(WKUserScript(source: GameFixScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        content.addUserScript(WKUserScript(source: PageScripts.noSelect, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if game.engine == .twine {
            content.addUserScript(WKUserScript(source: PageScripts.tapFallback, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        for script in ModStore.webScripts(for: game) {
            content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        content.addUserScript(WKUserScript(source: PageScripts.stats, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: PageScripts.pixiKeep, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        content.add(statsReceiver, name: "nexStats")
        content.add(logReceiver, name: "nexLog")
        content.add(exitReceiver, name: "nexExit")
        content.add(sizeReceiver, name: "nexSize")

        context = PlayerContext(gameLog: gameLog)
        context.keyRouter = keyRouter
        context.game = { [weak self] in self?.game ?? Game(name: "", engine: .web, entry: "") }
        context.present = { [weak self] controller in self?.presentOnTop(controller) }
        context.reload = { [weak self] in self?.prepareAndLoad() }
        context.update = { [weak self] change in self?.update(change) }
        context.mouseMode = { [weak self] in self.map { MouseMode.resolved(for: $0.game) } ?? .direct }
        context.setMouseMode = { [weak self] mode in self?.setMouseMode(mode) }
        context.applyPreset = { [weak self] preset in self?.applyPreset(preset) }
        context.showPCKeyboard = { [weak self] in self?.showKeyboard(pcKeys: true) }
        context.exitGame = { [weak self] in self?.confirmExit() }
        context.controlsStyle = { [weak self] in self?.game.controlsStyle }
        context.setControlsStyle = { [weak self] style in self?.setControlsStyle(style) }
        context.editControls = { [weak self] in self?.editControls() }
        context.openExtras = { [weak self] in self?.openExtras() }
        context.statsShown = { [weak self] in self?.game.statsOverlay ?? false }
        context.toggleStats = { [weak self] in self?.toggleStats() }
        context.applyPicture = { [weak self] in self?.applyPicture() }
        context.previewPicture = { [weak self] options in self?.previewPicture(options) }
        context.screenshot = { [weak self] in self?.takeScreenshot() }
        context.setOrientation = { [weak self] mode in self?.setOrientation(mode) }
        context.restartGame = { [weak self] in self?.prepareAndLoad() }
        context.showGameLog = { [weak self] in self?.showLog() }
        context.sendHardwareKey = { [weak self] key, down in
            let name = PageScripts.jsString(key.key)
            let code = PageScripts.jsString(key.code)
            self?.webView?.evaluateJavaScript(
                "(window.__nexHWKey || window.__nexKey) && (window.__nexHWKey || window.__nexKey)(\(key.keyCode),\(name),\(code),\(down))")
        }
        context.runAction = { [weak self] action in self?.handleAction(action, true) }
        context.inputBusy = { [weak self] in
            guard let self else { return true }
            return self.presentedViewController != nil || self.keySender.isFirstResponder || self.isEditingControls
        }
        context.keyboardChanged = { [weak self] connected in
            guard let self, self.keyboardConnected != connected else { return }
            self.keyboardConnected = connected
            if !connected { self.padDespiteKeyboard = false }
            self.updateOverlays()
        }
        features = PlayerFeatures.make(context: context)
        for feature in features {
            for script in feature.userScripts(for: game) { content.addUserScript(script) }
            for name in feature.messageNames {
                let receiver = MessageReceiver()
                receiver.onMessage = { [weak feature] body in feature?.receive(name: name, body: body) }
                content.add(receiver, name: name)
                featureHandlerNames.append(name)
            }
        }
        statsReceiver.onFPS = { [weak self] fps in self?.currentFPS = fps }
        statsReceiver.onWorstFrame = { [weak self] ms in self?.worstFrameMs = ms }
        statsReceiver.onStats = { [weak self] stats in self?.pageStats = stats }
        logReceiver.onLine = { [weak self] line in self?.noteLine(line) }
        sizeReceiver.onMessage = { [weak self] body in
            // 8.18.0: the game changed its resolution; the picture is measured again.
            guard let self else { return }
            if let size = body as? [String: Any], let w = size["width"] as? NSNumber, let h = size["height"] as? NSNumber {
                self.gameLog.add("game resolution \(w.intValue)x\(h.intValue)")
            }
            self.schedulePictureRefresh()
        }
        exitReceiver.onMessage = { [weak self] _ in
            self?.gameLog.add("the game asked to quit")
            self?.exitGame()
        }

        webView = WKWebView(frame: .zero, configuration: config)
        context.webView = webView
        keyRouter.webView = webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if game.engine.isRPGMaker && defaults.bool(forKey: SettingsKey.desktopMode) {
            webView.customUserAgent = PageScripts.desktopUserAgent
        }
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        // 9.12.2: Twine stories and plain HTML games are pages: their main screen scrolls the page itself (a long
        // passage), while their menus scroll inside a box. With page scrolling off, swiping did nothing on the main
        // screen but worked in menus. Canvas engines (RPG Maker, Godot, Construct...) keep it off.
        let pageScrolls = game.engine == .twine || game.engine == .web
        webView.scrollView.isScrollEnabled = pageScrolls
        webView.scrollView.bounces = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        let guide = view.safeAreaLayoutGuide
        let top = webView.topAnchor.constraint(equalTo: guide.topAnchor)
        let bottom = webView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        webTop = top
        webBottom = bottom
        let leading = webView.leadingAnchor.constraint(equalTo: guide.leadingAnchor)
        let trailing = webView.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        webLeading = leading
        webTrailing = trailing
        NSLayoutConstraint.activate([top, bottom, leading, trailing])
        picture = AssistOptions.load(for: game.id)

        applyMouseMode()
        configureGamepad()
        configureControllers()
        configureControlBar()
        configureLabels()
        configureKeySender()
        applyControlsStyle()
        installExtras()

        let wake = UITapGestureRecognizer(target: self, action: #selector(screenTapped))
        wake.cancelsTouchesInView = false
        wake.delaysTouchesBegan = false
        wake.delaysTouchesEnded = false
        wake.delegate = self
        view.addGestureRecognizer(wake)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillResign), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(controllersChanged), name: .GCControllerDidConnect, object: nil)
        center.addObserver(self, selector: #selector(controllersChanged), name: .GCControllerDidDisconnect, object: nil)

        gameLog.add(game.usesNWMode ? "NW.js mode: saves are files in save/" : "browser mode: saves are in web storage")
        prepareAndLoad()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        OrientationManager.lock(playOrientation)
        UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: SettingsKey.keepScreenAwake)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        configureAudio()
        if !didCountPlay {
            didCountPlay = true
            update { $0.playCount += 1; $0.lastPlayed = Date() }
            AppLog.noteGame(game.name)
        }
        if sessionStart == nil { sessionStart = Date() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.safeAreaInsets
        statsLabel.frame = CGRect(x: insets.left + 10, y: insets.top + 8, width: 210, height: 22)
        hud.place(in: view.bounds, insets: insets)
        layoutBanner()
        layoutStatus()

        // Portrait game position: move the game up so the touch controls cover less of it.
        let portrait = view.bounds.height > view.bounds.width
        let shift = portrait ? -CGFloat(prefs.portraitOffset) * view.bounds.height : 0
        // 8.11.0: "Use the whole screen" lets the game run under the notch and the home bar.
        let full = picture.pictureFull
        let topValue = shift - (full ? insets.top : 0)
        let bottomValue = shift + (full ? insets.bottom : 0)
        let leadingValue = full ? -insets.left : 0
        let trailingValue = full ? insets.right : 0
        if let webTop, webTop.constant != topValue { webTop.constant = topValue }
        if let webBottom, webBottom.constant != bottomValue { webBottom.constant = bottomValue }
        if let webLeading, webLeading.constant != leadingValue { webLeading.constant = leadingValue }
        if let webTrailing, webTrailing.constant != trailingValue { webTrailing.constant = trailingValue }
        if pictureCanvasSize != view.bounds.size {
            pictureCanvasSize = view.bounds.size
            applyPictureTransform()
            // The page lays itself out again after the web view got its new size: measure once more then.
            schedulePictureRefresh()
        }
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { playOrientation.mask }

    // MARK: - Setup helpers

    private func configureAudio() {
        NexAudioSession.configure(reason: "web game")
    }

    private func configureGamepad() {
        let prefs = self.prefs
        gamepad.frame = view.bounds
        gamepad.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        gamepad.isHidden = !game.gamepad
        gamepad.setProfile(prefs.display(LayoutStore.load(for: game)))
        gamepad.onKey = { [weak self] key, down in self?.keyRouter.press(key, down) }
        gamepad.onAction = { [weak self] action, down in self?.handleAction(action, down) }
        let gameID = game.id
        let current = game
        gamepad.onSave = { profile in LayoutStore.save(prefs.stored(profile), for: gameID) }
        gamepad.onReset = {
            LayoutStore.reset(gameID)
            return prefs.display(LayoutStore.load(for: current))
        }
        gamepad.onEditingChanged = { [weak self] editing in
            guard let self else { return }
            self.extrasController?.setCovered(editing)
            self.isEditingControls = editing
            self.controlBar.isHidden = false
            self.controlBar.setEditing(editing)
            if !editing { self.updateOverlays() }
        }
        gamepad.onEditItem = { [weak self] item, done in
            guard let self else { return }
            let editor = ControlEditorView(item: item) { result in done(result) }
            let host = UIHostingController(rootView: editor)
            host.modalPresentationStyle = .formSheet
            self.presentOnTop(host)
        }
        gamepad.onPreset = { preset in prefs.display(preset.profile) }
        gamepad.onExtras = { [weak self] in self?.openExtras() }
        gamepad.onConfirmReset = { [weak self] reset in
            let alert = UIAlertController(title: "Reset Controls?", message: "This game's buttons go back to the default layout.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Reset", style: .destructive) { _ in reset() })
            self?.presentOnTop(alert)
        }
        view.addSubview(gamepad)
    }

    // MARK: - Controls Style (8.2.0)

    private var usesPCControls: Bool { pcControls != nil }

    /// Puts BCD's touch controls over the game for PC Controls, or takes them away for the NexPlay Pad.
    private func applyControlsStyle() {
        let style = ControlsStyle.resolved(for: game)
        if style == .pc, pcControls == nil, let layer = PCControls.makeLayer(input: self) {
            if gamepad.isEditing { gamepad.endEditing(save: false) }
            gamepad.releaseAll()
            layer.view.frame = view.bounds
            layer.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            layer.onEditingChanged = { [weak self] editing in
                guard let self else { return }
                self.extrasController?.setCovered(editing)
                self.isEditingControls = editing
                self.controlBar.isHidden = editing
                if !editing { self.updateOverlays() }
            }
            view.insertSubview(layer.view, aboveSubview: gamepad)
            pcControls = layer
        } else if style == .nexPad, let layer = pcControls {
            if layer.isEditing { layer.setEditing(false) }
            layer.releaseAll()
            keyRouter.releaseAll()
            layer.view.removeFromSuperview()
            pcControls = nil
        }
        gameLog.add("controls style: \(ControlsStyle.resolved(for: game).title)")
        updateOverlays()
    }

    // MARK: - Extras (8.2.1)

    private func installExtras() {
        let extras = ExtrasStore.load(game.id)
        keyRouter.turboKeys = Set(extras.turboKeys)
        keyRouter.turboRate = extras.turboRate
        let controller = ExtrasController(host: self, extras: extras)
        controller.install(in: view, game: webView, below: (trackpad as UIView?) ?? webView, above: gamepad)
        extrasController = controller
        if extras.anyOn { gameLog.add("extras on") }
        bringBarsToFront()
    }

    private func openExtras() {
        let gameID = game.id
        let sheet = ExtrasView(gameName: game.name, extras: extrasController?.extras ?? ExtrasStore.load(gameID)) { [weak self] extras in
            ExtrasStore.save(extras, for: gameID)
            guard let self else { return }
            self.keyRouter.turboKeys = Set(extras.turboKeys)
            self.keyRouter.turboRate = extras.turboRate
            self.extrasController?.update(extras, below: (self.trackpad as UIView?) ?? self.webView, above: self.gamepad)
            self.bringBarsToFront()
        }
        let host = NexCard.controller(sheet)
        presentOnTop(host)
    }

    /// The control bar stays above anything the extras add.
    private func bringBarsToFront() {
        view.bringSubviewToFront(controlBar)
    }

    private func setControlsStyle(_ style: ControlsStyle?) {
        update { $0.controlsStyle = style }
        applyControlsStyle()
        context.toast("Controls: \(ControlsStyle.resolved(for: game).title)")
    }

    private func configureControllers() {
        let mode = UserDefaults.standard.string(forKey: SettingsKey.controllerMode)
        if prefs.physicalControllers && mode != "gamepadAPI" {
            let manager = PhysicalControllerManager(gameID: game.id)
            manager.onKey = { [weak self] key, down in self?.keyRouter.press(key, down) }
            manager.onAction = { [weak self] action, down in self?.handleAction(action, down) }
            manager.start()
            controllers = manager
        }
        controllerConnected = prefs.physicalControllers && !GCController.controllers().isEmpty
    }

    private func configureControlBar() {
        controlBar.frame = view.bounds
        controlBar.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // The bubble shows NexPlay's own icon in every game (the grid symbol if it can't be found).
        controlBar.configure(prefs: prefs, showFastForward: game.engine.isRPGMaker && prefs.showFastForward,
                             showCheats: (game.engine.isRPGMaker || game.engine == .renpy || WebCheats.supports(game)) && prefs.showCheats, icon: AppIconImage.image)
        controlBar.menuProvider = { [weak self] in self?.buildMenuItems() ?? [] }
        controlBar.onItem = { [weak self] item in self?.barItem(item) }
        view.addSubview(controlBar)
        updateOverlays()
    }

    private func configureLabels() {
        statsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        statsLabel.textColor = .white
        statsLabel.backgroundColor = UIColor(white: 0, alpha: 0.55)
        statsLabel.layer.cornerRadius = 6
        statsLabel.clipsToBounds = true
        statsLabel.textAlignment = .center
        statsLabel.isHidden = true
        view.addSubview(statsLabel)
        hud.isHidden = true
        view.addSubview(hud)

        banner.font = .systemFont(ofSize: 12, weight: .medium)
        banner.textColor = .white
        banner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.88)
        banner.numberOfLines = 5
        banner.textAlignment = .center
        banner.layer.cornerRadius = 10
        banner.clipsToBounds = true
        banner.isHidden = true
        banner.isUserInteractionEnabled = true
        banner.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(bannerTapped)))
        view.addSubview(banner)

        statusOverlay.font = NexFont.ui(15, weight: .medium)
        statusOverlay.textColor = UIColor(red: 0.85, green: 0.82, blue: 1, alpha: 1)
        statusOverlay.backgroundColor = UIColor(white: 0.08, alpha: 0.92)
        statusOverlay.numberOfLines = 0
        statusOverlay.textAlignment = .center
        statusOverlay.layer.cornerRadius = 16
        statusOverlay.clipsToBounds = true
        statusOverlay.isHidden = true
        statusOverlay.isUserInteractionEnabled = false
        view.addSubview(statusOverlay)
    }

    /// Shows or hides the centered status card ("Preparing…").
    /// 7.10.0: stage text on the shared loading screen; nil hides it (unless it shows an error).
    private func showStatus(_ text: String?) {
        guard let text else {
            hideLoading()
            return
        }
        showLoading(text)
    }

    private func showLoading(_ stage: String) {
        if loading == nil {
            let screen = LoadingScreenView(gameName: game.name, art: CoverCache.cached(for: game))
            screen.frame = view.bounds
            screen.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            screen.onCancel = { [weak self] in self?.exitGame() }
            screen.setLog(gameLog.lines)
            view.addSubview(screen)
            loading = screen
        }
        if let loading {
            view.bringSubviewToFront(loading)
            loading.setStage(stage)
        }
    }

    private func hideLoading() {
        guard let screen = loading, !screen.isShowingError else { return }
        loading = nil
        UIView.animate(withDuration: 0.3, animations: { screen.alpha = 0 }, completion: { _ in screen.removeFromSuperview() })
    }

    /// The game couldn't start: an error card with what to try.
    private func showFailure(_ line: String) {
        showLoading("")
        guard let loading else { return }
        var actions: [LoadingAction] = []
        if game.engine.hasRuntimeChoice {
            let engine = game.engine == .renpy ? "Ren'Py" : "Godot"
            for version in runtimeChoices().filter({ $0 != activeRuntime }).prefix(2) {
                actions.append(LoadingAction("Use \(engine) \(version)", symbol: "arrow.triangle.2.circlepath", primary: actions.isEmpty) { [weak self] in
                    self?.loading?.resetToLoading("Restarting with \(engine) \(version)…")
                    self?.switchRuntime(to: version)
                })
            }
        }
        if GameRuntimes.canRunOnWindows(game) && game.runtime != .windows {
            actions.append(LoadingAction("Try Windows", symbol: "pc", primary: actions.isEmpty) { [weak self] in
                guard let self else { return }
                self.update { $0.runtime = .windows }
                self.gameLog.add("runtime set to Windows after a failed start")
                self.exitGame()
            })
        }
        actions.append(LoadingAction("Restart Game", symbol: "arrow.clockwise") { [weak self] in
            self?.loading?.resetToLoading("Restarting…")
            self?.prepareAndLoad()
        })
        actions.append(LoadingAction("View Log", symbol: "list.bullet.rectangle") { [weak self] in self?.showLog() })
        actions.append(LoadingAction("Copy Log for Claude", symbol: "doc.on.doc") { [weak self] in
            guard let self else { return }
            UIPasteboard.general.string = "NexPlay \(PlayerViewController.appVersion) · \(self.game.name) (\(self.game.engine.badge))\n" + self.gameLog.text
            self.context.toast("Game log copied")
        })
        offeredRuntimeSwitch = true
        loading.showError(what: "\(game.name) couldn't start.", why: line, actions: actions)
    }

    private func layoutStatus() {
        guard !statusOverlay.isHidden, view.bounds.width > 100 else { return }
        let width = min(view.bounds.width - 48, 420)
        let fit = statusOverlay.sizeThatFits(CGSize(width: width - 32, height: 400))
        let height = fit.height + 32
        statusOverlay.frame = CGRect(x: (view.bounds.width - width) / 2, y: (view.bounds.height - height) / 2,
                                     width: width, height: height)
    }

    private func configureKeySender() {
        keySender.onKey = { [weak self] key in self?.typeKey(key) }
        softKeyboard.onKey = { [weak self] key, down in self?.keyRouter.press(key, down) }
        keyboardBar.onSwitch = { [weak self] pcKeys in self?.showKeyboard(pcKeys: pcKeys) }
        keyboardBar.onDone = { [weak self] in self?.hideKeyboard() }
        keySender.inputAccessoryView = keyboardBar
        view.addSubview(keySender)
    }

    private var gameURL: URL? {
        let path = game.entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? game.entry
        if game.engine.usesLocalServer {
            guard let port = serverPort else { return nil }
            if let launchPath { return URL(string: "http://127.0.0.1:\(port)/\(launchPath)") }
            return URL(string: "http://127.0.0.1:\(port)/\(path)")
        }
        return URL(string: "\(NexSchemeHandler.scheme)://\(game.host)/\(path)")
    }

    /// Desktop Godot game: repairs a pack cut out of an .exe, finds the pack's engine version, unpacks the matching
    /// bundled web runtime and serves it under __godot/, with a launcher page that loads the game's .pck.
    /// Returns false (with a banner) on failure.
    private func prepareGodotRuntime(on server: LocalGameServer) async -> Bool {
        var pack = Paths.folder(for: game).appendingPathComponent(game.entry)
        let chosen = game.runtimeVersion
        let root = Paths.folder(for: game)
        // 8.9.0: a game imported with the wrong main pack (the biggest one) gets the one named like its .exe.
        var entry = game.entry
        if let better = GodotRuntime.betterMainPack(than: pack, root: root) {
            let rel = GodotRuntime.relativePath(of: better, in: root)
            if !rel.isEmpty {
                gameLog.add("godot: main pack is \(rel) (not \(game.entry))")
                pack = better
                entry = rel
                update { $0.entry = rel }
            }
        }
        let launchPack = pack
        let result = await Task.detached(priority: .userInitiated) { () -> Result<GodotLaunch, Error> in
            do {
                return .success(try GodotRuntime.launch(pack: launchPack, override: chosen, root: root))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let launch):
            for note in launch.notes { gameLog.add("godot: \(note)") }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: launch.folder.path)) ?? []
            for name in names {
                let file = launch.folder.appendingPathComponent(name)
                // 8.7.16: the C# runtime's assemblies/ folder stays out (its files went into the pack).
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                server.virtualFiles["__godot/" + name] = file.path
            }
            let encoded = entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry
            let threads = launch.runtime.major == 4 && launch.runtime.minor < 3
            let companions: [(url: String, name: String)] = launch.companions.map { file in
                let rel = GodotRuntime.relativePath(of: file, in: root)
                return (url: rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rel,
                        name: file.lastPathComponent)
            }
            server.virtualPages["__nexplay/godot.html"] = GodotRuntime.launcherPage(packPath: encoded, title: game.name,
                                                                                    threads: threads, args: launch.args + (game.runOptions?.argumentList ?? []),
                                                                                    companions: companions)
            launchPath = "__nexplay/godot.html"
            activeRuntime = launch.runtime.description
            gameLog.add("Godot \(launch.version) game on the Godot \(launch.runtime)\(launch.csharp ? " C#" : "") web runtime")
            return true
        case .failure(let error):
            gameLog.add("Godot runtime: \(error.localizedDescription)")
            showBanner(error.localizedDescription)
            return false
        }
    }

    /// Ren'Py: picks the runtime, builds or reuses the game's game.zip, and serves RenPyWeb under __renpy/.
    private func prepareRenPy(on server: LocalGameServer) async -> Bool {
        let target = game
        let label = "Preparing \(game.name)…"
        showStatus(label)
        let result = await Task.detached(priority: .userInitiated) { () -> Result<RenPyLaunch, Error> in
            do {
                let launch = try RenPyRuntime.launch(game: target) { line in
                    DispatchQueue.main.async { [weak self] in self?.showStatus(label + "\n" + line) }
                }
                return .success(launch)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let launch):
            for note in launch.notes { gameLog.add("ren'py: \(note)") }
            server.virtualDirectories["__renpy/"] = launch.webFolder.path
            server.virtualDirectories["__renpy/game/"] = launch.gameDir.path
            server.virtualFiles["__renpy/game.zip"] = launch.gameZip.path
            launchPath = "__renpy/index.html"
            activeRuntime = launch.runtime.description
            showStatus("Starting Ren'Py \(launch.runtime)…\nThe first screen can take a moment.")
            return true
        case .failure(let error):
            showStatus(nil)
            gameLog.add("Ren'Py runtime: \(error.localizedDescription)")
            showBanner(error.localizedDescription)
            return false
        }
    }

    /// Flash: serves Ruffle under __ruffle/ and a launcher page for the game's .swf.
    private func prepareFlash(on server: LocalGameServer) -> Bool {
        guard let folder = FlashRuntime.folder else {
            let text = FlashRuntime.FlashError.missing.errorDescription ?? "Flash is missing."
            gameLog.add(text)
            showBanner(text)
            return false
        }
        server.virtualDirectories["__ruffle/"] = folder.path
        let encoded = game.entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? game.entry
        server.virtualPages["__nexplay/flash.html"] = FlashRuntime.launcherPage(moviePath: encoded, title: game.name)
        launchPath = "__nexplay/flash.html"
        gameLog.add("Flash game on Ruffle \(FlashRuntime.version ?? "")")
        return true
    }

    /// Starts the loopback server once for games that use it.
    private func startLocalServerIfNeeded() async {
        guard game.engine.usesLocalServer, localServer == nil else { return }
        let server = LocalGameServer(root: Paths.folder(for: game))
        server.overlay = ModStore.overlay(for: game)
        if game.isGodotDesktop {
            guard await prepareGodotRuntime(on: server) else { return }
        }
        if game.engine == .renpy {
            guard await prepareRenPy(on: server) else { return }
        }
        if game.engine == .flash {
            guard prepareFlash(on: server) else { return }
        }
        let log = gameLog
        server.log = { line in DispatchQueue.main.async { log.add(line) } }
        if let port = await server.start(preferred: LocalGameServer.port(for: game)) {
            // Kept only once it runs, so Restart tries again after a failure.
            localServer = server
            serverPort = port
            gameLog.add("local server on 127.0.0.1:\(port)")
        } else {
            server.stop()
            showStatus(nil)
            gameLog.add("local server could not start")
            showBanner("NexPlay couldn't start the local game server. Close other games and try again.")
        }
    }

    /// Stops the local server so the next load sets it up again (another runtime, a rebuilt package).
    private func resetLocalServer() {
        localServer?.stop()
        localServer = nil
        serverPort = nil
        launchPath = nil
        activeRuntime = nil
    }

    /// Runs the game on another bundled runtime (nil: automatic) and restarts it.
    private func switchRuntime(to version: String?) {
        update { $0.runtimeVersion = version }
        gameLog.add("runtime set to \(version ?? "automatic"); restarting")
        offeredRuntimeSwitch = false
        resetLocalServer()
        prepareAndLoad()
    }

    /// 9.3.0: after a failed start, restarts the game on the next bundled runtime it hasn't tried yet. Returns false
    /// when there is none left (the original choice is put back and the error card is shown).
    private func tryNextRuntime(after line: String) -> Bool {
        guard game.engine.hasRuntimeChoice else { return false }
        // One failed start often prints several error lines: only the first one moves on to the next runtime.
        if let active = activeRuntime {
            if failedRuntimes.contains(active) { return true }
            failedRuntimes.insert(active)
        } else if !failedRuntimes.isEmpty {
            return true // a restart on the next runtime is already under way
        }
        let left = runtimeChoices().filter { !failedRuntimes.contains($0) }
        guard let next = left.first else {
            if let original = runtimeBeforeFallback {
                update { $0.runtimeVersion = original }
                runtimeBeforeFallback = nil
            }
            gameLog.add("runtime fallback: no bundled runtime could start this game (tried \(failedRuntimes.sorted().joined(separator: ", ")))")
            return false
        }
        if runtimeBeforeFallback == nil { runtimeBeforeFallback = .some(game.runtimeVersion) }
        let engine = game.engine == .renpy ? "Ren'Py" : "Godot"
        gameLog.add("runtime fallback: \(activeRuntime ?? "runtime") failed (\(String(line.prefix(120)))); trying \(engine) \(next)")
        showLoading("Trying \(engine) \(next)…")
        loading?.resetToLoading("Trying \(engine) \(next)…")
        switchRuntime(to: next)
        return true
    }

    /// Runtimes this game can use, newest first (Godot: same major and a newer minor; Ren'Py: every bundled one).
    private func runtimeChoices() -> [String] {
        EngineRuntimes.choices(for: game)
    }

    /// After a runtime failed to start the game, offers the other bundled runtimes once per session.
    private func offerOtherRuntime(_ reason: String) {
        guard !offeredRuntimeSwitch, presentedViewController == nil else { return }
        let choices = runtimeChoices().filter { $0 != activeRuntime }
        guard !choices.isEmpty else { return }
        offeredRuntimeSwitch = true
        let engine = game.engine == .renpy ? "Ren'Py" : "Godot"
        let alert = UIAlertController(title: "\(engine) couldn't start this game",
                                      message: "\(String(reason.prefix(160)))\n\nTry another bundled \(engine) runtime? The choice is kept for this game (Game Settings > Engine).",
                                      preferredStyle: .alert)
        for version in choices.prefix(4) {
            alert.addAction(UIAlertAction(title: "Use \(engine) \(version)", style: .default) { [weak self] _ in
                self?.switchRuntime(to: version)
            })
        }
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        presentOnTop(alert)
    }

    /// Applies the network block rule, then loads the game.
    /// 10.2.0: the mods' plan for the scheme handler and the local server. Run again on Restart, so mods turned on,
    /// off or reordered in the in-game Mods page apply without leaving the game.
    private var schemeHandler: NexSchemeHandler?
    private var modsApplied = false

    private func applyMods(log: Bool) {
        if modsApplied {
            // A restart after mods were changed in game: files only added by mods go into the folder first.
            ModInstaller.sync(game: game, install: true, addsOnly: true)
        }
        let plan = ModPlan.make(for: game)
        schemeHandler?.overlay = plan?.overlay
        schemeHandler?.onWrite = plan.map { p in { key in p.noteWritten(key) } }
        localServer?.overlay = plan?.overlay
        if log, let plan { for line in plan.summary() { gameLog.add(line) } }
    }

    private func prepareAndLoad() {
        if modsApplied { applyMods(log: true) }
        modsApplied = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            let content = webView.configuration.userContentController
            content.removeAllContentRuleLists()
            await startLocalServerIfNeeded()
            if game.blockNetwork {
                // The loopback game server stays reachable; everything else on the network is blocked.
                let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},{"trigger":{"url-filter":"^http://127\\.0\\.0\\.1[:/]"},"action":{"type":"ignore-previous-rules"}}]"#
                if let list = try? await WKContentRuleListStore.default()
                    .compileContentRuleList(forIdentifier: "nexplay-block", encodedContentRuleList: rules) {
                    content.add(list)
                }
            }
            if let url = gameURL {
                if loading == nil { showLoading("Loading \(game.engine.title)…") }
                gameLog.add("--- loading \(url.absoluteString)")
                pageHasLoaded = false
                loadStart = Date()
                banner.isHidden = true
                webView.load(URLRequest(url: url))
            }
        }
    }

    private func update(_ change: @escaping (inout Game) -> Void) {
        change(&game)
        store.mutate(game.id, change)
    }

    // MARK: - Overlays

    /// On-screen controls and the control bar follow the game setting and connected controllers.
    private func updateOverlays() {
        guard !isEditingControls else { return }
        let hidePad = (controllerConnected && prefs.hidePadWithController) || keyboardHidesPad
        gamepad.isHidden = !game.gamepad || hidePad || usesPCControls
        if gamepad.isHidden {
            gamepad.releaseAll()
        }
        if let pcControls {
            pcControls.view.isHidden = !game.gamepad || hidePad
            if pcControls.view.isHidden { pcControls.releaseAll() }
        }
        controlBar.update(controllerConnected: controllerConnected)
        controlBar.setState(gamepadOn: game.gamepad && !keyboardHidesPad, fastForwardOn: fastForwardOn)
    }

    @objc private func controllersChanged() {
        controllerConnected = prefs.physicalControllers && !GCController.controllers().isEmpty
        updateOverlays()
    }

    @objc private func screenTapped() {
        controlBar.wake()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        if touched.isDescendant(of: controlBar) || touched.isDescendant(of: banner) { return false }
        // Pressing an on-screen control is playing, not asking for the bar.
        if touched !== gamepad && touched.isDescendant(of: gamepad) { return false }
        if let pcView = pcControls?.view, touched.isDescendant(of: pcView) { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - Problems on screen

    /// Every page message goes to the game log; script errors in the first 30 seconds also show a banner, so a black
    /// screen says why.
    private func noteLine(_ line: String) {
        gameLog.add(line)
        let failure = line.contains("Godot could not start") || line.contains("The game aborted unexpectedly")
            || line.contains("The game exited unexpectedly") || line.contains("Could not load game.zip")
            || line.contains("Flash could not start")
        loading?.appendLog(line)
        // 12.5.5: right after iOS closed the game (or took the graphics), MV/MZ can find no WebGL yet and stop on
        // their error screen. A moment later it is back, so the game is started again.
        if line.contains("Failed to initialize graphics"), !graphicsRetryPending, graphicsRetries < 3 {
            graphicsRetries += 1
            graphicsRetryPending = true
            gameLog.add("no graphics yet; starting the game again in 3 s (try \(graphicsRetries))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.graphicsRetryPending = false
                self.prepareAndLoad()
            }
        }
        if failure {
            // 9.3.0: like a PC that just has the right engine, NexPlay first tries the other bundled runtimes on its
            // own, keeps the one that works for this game, and only shows the error card when none can start it.
            if !tryNextRuntime(after: line) { showFailure(line) }
        }
        guard let start = loadStart, Date().timeIntervalSince(start) < 30 else { return }
        let lower = line.lowercased()
        if lower.hasPrefix("failed to load") {
            if !isOptionalMiss(lower) { showBanner("Game error: " + line) }
            return
        }
        if lower.hasPrefix("error:") || lower.hasPrefix("unhandled rejection") {
            showBanner("Game error: " + line)
        }
    }

    /// Files many web games look for and carry on without: Twine/SugarCube games (Degrees of Lewdity) probe an
    /// optional style.css and usettings.js; favicons and source maps. Their absence stays in the log only.
    private func isOptionalMiss(_ lower: String) -> Bool {
        if game.engine == .twine { return true }
        var path = lower
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        let optional = ["usettings.js", "style.css", "favicon.ico", ".map"]
        return optional.contains { path.hasSuffix($0) }
    }

    private func showBanner(_ text: String) {
        guard banner.isHidden else { return }
        banner.text = String(text.prefix(220)) + "\nTap to open the game log."
        banner.isHidden = false
        view.setNeedsLayout()
        bannerTimer?.invalidate()
        bannerTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.banner.isHidden = true }
        }
    }

    private func layoutBanner() {
        guard !banner.isHidden else { return }
        let insets = view.safeAreaInsets
        let width = min(view.bounds.width - insets.left - insets.right - 24, 560)
        let fit = banner.sizeThatFits(CGSize(width: width - 16, height: 200))
        banner.frame = CGRect(x: (view.bounds.width - width) / 2, y: insets.top + 8,
                              width: width, height: min(fit.height + 16, 140))
    }

    @objc private func bannerTapped() {
        banner.isHidden = true
        showLog()
    }

    // MARK: - Input

    /// App actions from on-screen controls and controller buttons.
    private func handleAction(_ action: ControlAction, _ down: Bool) {
        switch action {
        case .scrollUp, .scrollDown:
            scrollTimer?.invalidate()
            scrollTimer = nil
            guard down else { return }
            let delta = action == .scrollUp ? -120 : 120
            webView.evaluateJavaScript("window.__nexWheel && window.__nexWheel(\(delta))", completionHandler: nil)
            // Holding the button keeps scrolling.
            scrollTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.webView.evaluateJavaScript("window.__nexWheel && window.__nexWheel(\(delta))", completionHandler: nil)
                }
            }
        case .fastForward:
            guard down, game.engine.isRPGMaker else { return }
            setSpeed(fastForwardOn ? 1 : max(2, game.fastForwardSpeed ?? 2))
        case .mouseLeft, .mouseRight:
            let point = mousePoint
            if down { sendMouse("move", at: point, 0) }
            sendMouse(down ? "down" : "up", at: point, action == .mouseLeft ? 0 : 2)
        case .quickSave, .quickLoad:
            guard down, let panel = gamePanel else { return }
            let handled = action == .quickSave ? panel.quickSave() : panel.quickLoad()
            if !handled { context.toast("This game has no quick save") }
        case .gamePanel:
            guard down else { return }
            gamePanel?.openPanel()
        case .showKeyboard:
            guard down else { return }
            toggleKeyboard()
        default:
            break
        }
    }

    private var gamePanel: GamePanelFeature? {
        features.compactMap { $0 as? GamePanelFeature }.first
    }

    // MARK: - Picture (8.11.0)

    /// Size of the view the picture was last laid out for (re-measures after a rotation).
    private var pictureCanvasSize = CGSize.zero

    /// Re-reads the game's options and applies them.
    private func applyPicture() {
        picture = AssistOptions.load(for: game.id)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        applyPictureFilter()
        applyPageScaling()
        applyPictureTransform()
        schedulePictureRefresh()
    }

    /// A slider being dragged: apply without saving.
    private func previewPicture(_ options: AssistOptions) {
        picture = options
        applyPictureTransform()
    }

    /// Sharp pixels: the game's own canvas scaling stops smoothing.
    private func applyPictureFilter() {
        let css = picture.pictureSharp ? "canvas{image-rendering:pixelated !important;}" : ""
        let script = "(function(){var s=document.getElementById('__nexSharp');if(!s){s=document.createElement('style');s.id='__nexSharp';(document.head||document.documentElement).appendChild(s);}s.textContent='\(css)';})();"
        webView?.evaluateJavaScript(script)
    }

    /// 8.18.0: RPG Maker sizes its picture in the page (PageScripts.rpgRuntime, window.__nexScale), live.
    private func applyPageScaling() {
        guard game.engine.isRPGMaker, let webView else { return }
        let mode = ScreenScaling.effective(for: game, picture: picture)
        webView.evaluateJavaScript("window.__nexScale && window.__nexScale('\(mode.rawValue)')", completionHandler: nil)
    }

    /// The page and the picture are measured again a moment after a size change (rotation, Whole Screen, a new
    /// game resolution), when the game has laid itself out for the new size.
    private func schedulePictureRefresh() {
        pictureRefreshItems.forEach { $0.cancel() }
        pictureRefreshItems = [0.12, 0.45, 1.2].map { delay in
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.isShutDown, let webView = self.webView else { return }
                if self.game.engine.isRPGMaker {
                    webView.evaluateJavaScript("window.__nexRelayout && window.__nexRelayout()") { [weak self] _, _ in
                        self?.applyPictureTransform()
                    }
                } else {
                    self.applyPictureTransform()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
    }

    /// Fit, Fill, Stretch and zoom: the web view is scaled so the game's main canvas covers the screen the chosen way.
    /// UIKit maps touches through the transform, so the game still gets the touch where it was drawn.
    /// 8.18.0: RPG Maker games size themselves in the page (nothing outside the web view is cut off), so for them
    /// only the magnifier and its offset use the transform. The canvas is measured in CSS pixels and converted to
    /// points (they differed when a page was laid out wider than the screen). The target is the web view's own
    /// area (the safe area, or the whole screen with Use the Whole Screen), not always the whole screen.
    private func applyPictureTransform() {
        guard let webView else { return }
        let options = picture
        let zoom = max(1, options.pictureZoom)
        let fit = game.engine.isRPGMaker ? "" : options.pictureFit
        if fit.isEmpty && zoom == 1 && options.pictureX == 0 && options.pictureY == 0 {
            if webView.transform != .identity { UIView.animate(withDuration: 0.2) { webView.transform = .identity } }
            return
        }
        let script = "(function(){var best=null,area=0,list=document.querySelectorAll('canvas,video,iframe');for(var i=0;i<list.length;i++){var r=list[i].getBoundingClientRect();var a=r.width*r.height;if(a>area){area=a;best=r;}}var vw=window.innerWidth||document.documentElement.clientWidth||0;return best?[best.left,best.top,best.width,best.height,vw]:[0,0,0,0,vw];})()"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, let webView = self.webView else { return }
            let bounds = webView.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }
            var rect = CGRect(origin: .zero, size: bounds.size)
            if let list = result as? [Any] {
                let numbers = list.compactMap { ($0 as? NSNumber)?.doubleValue }
                if numbers.count == 5 {
                    // CSS pixels to points.
                    let k = numbers[4] > 1 ? bounds.width / CGFloat(numbers[4]) : 1
                    if numbers[2] > 1, numbers[3] > 1 {
                        rect = CGRect(x: numbers[0] * k, y: numbers[1] * k, width: numbers[2] * k, height: numbers[3] * k)
                    }
                }
            }
            guard rect.width > 0, rect.height > 0 else { return }
            // Where the web view sits without its transform.
            let center = webView.center
            let target = CGRect(x: center.x - bounds.width / 2, y: center.y - bounds.height / 2,
                                width: bounds.width, height: bounds.height)
            var sx: CGFloat = 1
            var sy: CGFloat = 1
            switch fit {
            case "fit", "pixel":
                sx = min(target.width / rect.width, target.height / rect.height); sy = sx
            case "fill":
                sx = max(target.width / rect.width, target.height / rect.height); sy = sx
            case "stretch":
                sx = target.width / rect.width; sy = target.height / rect.height
            default:
                break
            }
            sx *= CGFloat(zoom)
            sy *= CGFloat(zoom)
            // The canvas's centre, relative to the web view's centre, and where it should end up.
            let cx = rect.midX - bounds.midX
            let cy = rect.midY - bounds.midY
            let fitted = !fit.isEmpty
            let goalX = fitted ? target.midX : center.x + cx
            let goalY = fitted ? target.midY : center.y + cy
            let tx = (goalX - center.x) - sx * cx + CGFloat(options.pictureX) * target.width * 0.35
            let ty = (goalY - center.y) - sy * cy + CGFloat(options.pictureY) * target.height * 0.35
            let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
            if !transform.a.isFinite || !transform.d.isFinite || !transform.tx.isFinite || !transform.ty.isFinite { return }
            if webView.transform != transform { webView.transform = transform }
        }
    }

    // MARK: - Mouse (7.3.0)

    /// Where mouse buttons click: the trackpad cursor, else the middle of the game.
    private var mousePoint: CGPoint {
        if let trackpad { return view.convert(trackpad.cursor, from: trackpad) }
        if let virtualCursor { return virtualCursor }
        let frame = webView.frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Sends a mouse event at a point in the player's view (CSS pixels for the page).
    private func sendMouse(_ type: String, at point: CGPoint, _ arg: Int) {
        guard let webView = self.webView else { return }
        let local = view.convert(point, to: webView)
        let zoom = max(webView.scrollView.zoomScale, 0.01)
        let x = Double(local.x / zoom)
        let y = Double(local.y / zoom)
        webView.evaluateJavaScript("window.__nexMouse && window.__nexMouse('\(type)',\(x),\(y),\(arg))", completionHandler: nil)
    }

    /// Adds or removes the trackpad layer for the game's mouse mode.
    private func applyMouseMode() {
        let mode = MouseMode.resolved(for: game)
        if mode == .trackpad {
            guard trackpad == nil else { return }
            let pad = TrackpadView(frame: view.bounds)
            pad.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            pad.limits = { [weak self, weak pad] in
                guard let self, let pad, let webView = self.webView else { return .zero }
                return pad.convert(webView.bounds, from: webView)
            }
            pad.onMouse = { [weak self, weak pad] type, point, arg in
                guard let self, let pad else { return }
                self.controlBar.wake()
                self.sendMouse(type, at: self.view.convert(point, from: pad), arg)
            }
            view.insertSubview(pad, aboveSubview: webView)
            trackpad = pad
        } else {
            trackpad?.removeFromSuperview()
            trackpad = nil
        }
    }

    private func setMouseMode(_ mode: MouseMode) {
        update { $0.mouseMode = mode == .direct ? nil : mode }
        applyMouseMode()
        gameLog.add("mouse mode: \(mode.title)")
    }

    private func applyPreset(_ preset: LayoutPreset) {
        // 8.2.1: with PC Controls the preset becomes BCD's touch layout (PCControls.applyPreset).
        if usesPCControls {
            if pcControls?.isEditing == true { pcControls?.setEditing(false) }
            PCControls.applyPreset(preset.profile)
            if !game.gamepad { update { $0.gamepad = true } }
            updateOverlays()
            if preset.suggestsTrackpad && MouseMode.resolved(for: game) == .direct {
                setMouseMode(.trackpad)
                context.toast("\(preset.title): Trackpad mouse on")
            } else {
                context.toast(preset.title)
            }
            return
        }
        if gamepad.isEditing { gamepad.endEditing(save: false) }
        if !game.gamepad { update { $0.gamepad = true } }
        gamepad.applyPreset(preset)
        updateOverlays()
        if preset.suggestsTrackpad && MouseMode.resolved(for: game) == .direct {
            setMouseMode(.trackpad)
            context.toast("\(preset.title): Trackpad mouse on")
        } else {
            context.toast(preset.title)
        }
    }

    private func barItem(_ item: ControlBarView.Item) {
        switch item {
        case .close:
            confirmExit()
        case .keyboard:
            toggleKeyboard()
        case .gamepad:
            toggleGamepad()
        case .settings:
            gamePanel?.openPanel()
        case .screenshot:
            takeScreenshot()
        case .edit:
            if let pcControls {
                pcControls.setEditing(!pcControls.isEditing)
            } else if gamepad.isEditing {
                gamepad.endEditing(save: true)
            } else {
                editControls()
            }
        case .fastForward:
            handleAction(.fastForward, true)
        case .cheats:
            for feature in features {
                if let cheats = feature as? CheatsFeature { cheats.openEngine() }
                if let renpyCheats = feature as? RenPyCheatsFeature { renpyCheats.openEngine() }
                if let webCheats = feature as? WebCheatsFeature { webCheats.openEngine() }
            }
        }
    }

    /// The control bar's keyboard button and the Show Keyboard action: PC keys first, ABC from the bar above them.
    private func toggleKeyboard() {
        if keySender.isFirstResponder {
            hideKeyboard()
        } else {
            showKeyboard(pcKeys: true)
        }
    }

    private func showKeyboard(pcKeys: Bool) {
        if !pcKeys { softKeyboard.releaseModifiers() }
        keySender.inputView = pcKeys ? softKeyboard : nil
        keyboardBar.show(pcKeys: pcKeys)
        if keySender.isFirstResponder {
            keySender.reloadInputViews()
        } else {
            keySender.becomeFirstResponder()
        }
    }

    private func hideKeyboard() {
        softKeyboard.releaseModifiers()
        keySender.resignFirstResponder()
    }

    /// A typed key goes down, then up a moment later, so the game sees it in at least one frame.
    private func typeKey(_ key: PadKey) {
        keyRouter.press(key, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.keyRouter.press(key, false)
        }
    }

    private func editControls() {
        keySender.resignFirstResponder()
        if let pcControls {
            pcControls.view.isHidden = false
            pcControls.setEditing(true)
            return
        }
        gamepad.isHidden = false
        gamepad.beginEditing()
    }

    private func showControllerMap() {
        let view = ControllerMapView(gameID: game.id, gameName: game.name)
        let host = UIHostingController(rootView: view)
        presentOnTop(host)
    }

    private func takeScreenshot() {
        let config = WKSnapshotConfiguration()
        webView.takeSnapshot(with: config) { [weak self] image, error in
            guard let self else { return }
            guard let image else {
                self.showAlert("Screenshot failed", error?.localizedDescription ?? "No image.")
                return
            }
            if PhotoSaver.screenshotsWanted { PhotoSaver.save(image) }
            let target = self.game
            Task.detached(priority: .utility) { Gallery.add(image, for: target) }
            self.gameLog.add("screenshot saved to the game's gallery")
            self.flashScreen()
        }
    }

    /// A short white flash, like the system screenshot.
    private func flashScreen() {
        let flash = UIView(frame: view.bounds)
        flash.backgroundColor = .white
        flash.alpha = 0.7
        flash.isUserInteractionEnabled = false
        view.addSubview(flash)
        UIView.animate(withDuration: 0.35, animations: { flash.alpha = 0 }, completion: { _ in flash.removeFromSuperview() })
    }

    // MARK: - Menu

    private func buildMenuItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = []

        items.append(UIAction(title: "Restart Game", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.prepareAndLoad()
        })

        if game.engine.isRPGMaker {
            let speeds = [1, 2, 3, 4, 6, 9].map { n in
                UIAction(title: n == 1 ? "Normal Speed" : "\(n)× Speed", state: speed == n ? .on : .off) { [weak self] _ in
                    self?.setSpeed(n)
                }
            }
            items.append(UIMenu(title: "Fast Forward", image: UIImage(systemName: "forward.fill"), children: speeds))
        }

        let profilePrefs = prefs
        items.append(UIMenu(title: "Controls", image: UIImage(systemName: "gamecontroller"), children: [
            UIAction(title: "Show On-Screen Controls", state: game.gamepad ? .on : .off) { [weak self] _ in
                self?.toggleGamepad()
            },
            UIAction(title: "Edit Controls", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.editControls()
            },
            UIAction(title: "Type with Keyboard", image: UIImage(systemName: "keyboard")) { [weak self] _ in
                self?.toggleKeyboard()
            },
            UIAction(title: "Use as Default Layout", image: UIImage(systemName: "square.on.square")) { [weak self] _ in
                guard let self else { return }
                LayoutStore.save(profilePrefs.stored(self.gamepad.profile), for: nil)
            },
            UIAction(title: "Use Default Layout", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                guard let self else { return }
                LayoutStore.reset(self.game.id)
                self.gamepad.setProfile(profilePrefs.display(LayoutStore.load(for: self.game)))
            },
            UIAction(title: "Controller Buttons…", image: UIImage(systemName: "gamecontroller.fill")) { [weak self] _ in
                self?.showControllerMap()
            },
        ]))

        let orientations = OrientationMode.allCases.map { mode in
            UIAction(title: mode.title, state: game.orientation == mode ? .on : .off) { [weak self] _ in
                self?.setOrientation(mode)
            }
        }
        items.append(UIMenu(title: "Orientation", image: UIImage(systemName: "rotate.right"), children: orientations))

        if game.usesNWMode {
            items.append(UIMenu(title: "Saves", image: UIImage(systemName: "externaldrive"), children: [
                UIAction(title: "Export Saves (ZIP)…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    self?.exportSaveZip()
                },
                UIAction(title: "Import Saves (ZIP or Save Files)…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                    self?.pick(.saveImport)
                },
            ]))
        } else {
            items.append(UIMenu(title: "Saves", image: UIImage(systemName: "externaldrive"), children: [
                UIAction(title: "Back Up Saves…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    self?.backUp()
                },
                UIAction(title: "Restore Saves…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                    self?.pick(.jsonRestore)
                },
            ]))
        }

        for feature in features {
            items.append(contentsOf: feature.menuItems(for: game))
        }

        let choices = runtimeChoices()
        if !choices.isEmpty {
            var options: [UIMenuElement] = [
                UIAction(title: "Automatic", state: game.runtimeVersion == nil ? .on : .off) { [weak self] _ in
                    self?.switchRuntime(to: nil)
                },
            ]
            for version in choices {
                let active = version == activeRuntime
                options.append(UIAction(title: version + (active ? " (running)" : ""),
                                        state: game.runtimeVersion == version ? .on : .off) { [weak self] _ in
                    self?.switchRuntime(to: version)
                })
            }
            let engine = game.engine == .renpy ? "Ren'Py" : "Godot"
            items.append(UIMenu(title: "\(engine) Runtime", image: UIImage(systemName: "cpu"), children: options))
        }

        items.append(UIAction(title: "Screenshot", image: UIImage(systemName: "camera")) { [weak self] _ in
            self?.takeScreenshot()
        })

        items.append(UIAction(title: "Stats Overlay", image: UIImage(systemName: "speedometer"),
                              state: (game.statsOverlay ?? false) ? .on : .off) { [weak self] _ in
            self?.toggleStats()
        })

        items.append(UIAction(title: "Block Internet", image: UIImage(systemName: "wifi.slash"),
                              state: game.blockNetwork ? .on : .off) { [weak self] _ in
            self?.toggleBlockNetwork()
        })

        items.append(UIAction(title: "Game Log", image: UIImage(systemName: "doc.text.magnifyingglass")) { [weak self] _ in
            self?.showLog()
        })

        items.append(UIAction(title: "Exit Game", image: UIImage(systemName: "xmark.circle"),
                              attributes: .destructive) { [weak self] _ in
            self?.exitGame()
        })
        return items
    }

    private func setSpeed(_ value: Int) {
        speed = value
        fastForwardOn = value > 1
        applySpeed()
        controlBar.setState(gamepadOn: game.gamepad, fastForwardOn: fastForwardOn)
    }

    private func applySpeed() {
        guard game.engine.isRPGMaker else { return }
        webView.evaluateJavaScript("window.__nex && window.__nex.setSpeed(\(speed))")
    }

    private func showLog() {
        let nav = UINavigationController(rootViewController: LogViewController(log: gameLog, gameName: game.name))
        presentOnTop(nav)
    }

    private func toggleGamepad() {
        // 9.0.0: the keyboard hid the pad; the button shows it again for this session.
        if game.gamepad && keyboardHidesPad {
            padDespiteKeyboard = true
            updateOverlays()
            return
        }
        update { $0.gamepad.toggle() }
        if !game.gamepad {
            gamepad.releaseAll()
            pcControls?.releaseAll()
            keyRouter.releaseAll()
        }
        updateOverlays()
    }

    private func setOrientation(_ mode: OrientationMode) {
        update { $0.orientation = mode }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        OrientationManager.lock(mode)
    }

    private func toggleStats() {
        update { $0.statsOverlay = !($0.statsOverlay ?? false) }
        applyStats()
    }

    private func applyStats() {
        let on = game.statsOverlay ?? false
        statsLabel.isHidden = true
        hud.isHidden = !on
        hud.place(in: view.bounds, insets: view.safeAreaInsets)
        webView.evaluateJavaScript("window.__nexStats && window.__nexStats(\(on))")
        statsTimer?.invalidate()
        statsTimer = nil
        if !on { pageStats = nil }
        if on {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshStats()
            statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshStats() }
            }
        }
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func refreshStats() {
        if let webView {
            let size = webView.bounds.size
            hud.context = "\(game.engine.badge) · \(Int(size.width))×\(Int(size.height)) pt"
        }
        if let pageStats {
            hud.update(page: pageStats)
            // One line a minute in the game log, so a report has the numbers from before a slowdown or a crash.
            if Date().timeIntervalSince(pageStatsLogged) >= 60 {
                pageStatsLogged = Date()
                gameLog.add("performance: " + pageStats.logLine)
            }
        } else {
            hud.update(fps: currentFPS, worstMs: worstFrameMs)
        }
        hud.place(in: view.bounds, insets: view.safeAreaInsets)
        view.bringSubviewToFront(hud)
    }

    private func toggleBlockNetwork() {
        update { $0.blockNetwork.toggle() }
        prepareAndLoad()
    }

    private func confirmExit() {
        let alert = UIAlertController(title: "Exit \(game.name)?", message: "Progress since your last save is lost.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.controlBar.wake() })
        alert.addAction(UIAlertAction(title: "Exit", style: .destructive) { [weak self] _ in self?.exitGame() })
        presentOnTop(alert)
    }

    private var exiting = false

    private func exitGame() {
        guard !exiting else { return }
        if let panel = gamePanel, PlayAssist.supports(game), !isShutDown {
            // 8.15.0: an auto state first (up to 3 s), so the game can be continued where it was left.
            exiting = true
            Task { @MainActor [weak self] in
                await panel.assist.saveOnExit()
                self?.shutdown()
                self?.onExit()
            }
            return
        }
        shutdown()
        onExit()
    }

    // MARK: - Saves

    private func share(_ file: URL, onDone: (() -> Void)? = nil) {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = controlBar.anchor
        sheet.popoverPresentationController?.sourceRect = controlBar.anchor.bounds
        sheet.completionWithItemsHandler = { _, _, _, _ in onDone?() }
        presentOnTop(sheet)
    }

    private func backUp() {
        Task { @MainActor in
            do {
                let result = try await SaveTools.exportBackup(from: webView)
                let file = try SaveTools.writeBackupFile(result.data, gameName: game.name)
                let binary = result.binaryRecords
                share(file) { [weak self] in
                    if binary > 0 {
                        self?.showAlert("Partial backup",
                                        "\(binary) saved record(s) contain binary data that a backup file can't hold. They stay in the app.")
                    }
                }
            } catch {
                showAlert("Back up failed", error.localizedDescription)
            }
        }
    }

    private func exportSaveZip() {
        let target = game
        Task { @MainActor in
            do {
                let file = try await Task.detached(priority: .userInitiated) { try SaveArchive.exportZip(for: target) }.value
                share(file)
            } catch {
                showAlert("Export failed", error.localizedDescription)
            }
        }
    }

    private func pick(_ purpose: PickPurpose) {
        pickPurpose = purpose
        let types: [UTType] = purpose == .saveImport ? [.zip, .item] : [.json, .plainText]
        NexPickerFix.installIfNeeded()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = purpose == .saveImport
        picker.delegate = self
        presentOnTop(picker)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        switch pickPurpose {
        case .saveImport:
            confirmSaveImport(urls)
        case .jsonRestore:
            restoreJSON(url)
        }
    }

    private func confirmSaveImport(_ urls: [URL]) {
        let alert = UIAlertController(title: "Import saves into \(game.name)?",
                                      message: "Current saves are backed up first, and every replaced file is kept as a .nex-displaced.bak copy.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            for url in urls { try? FileManager.default.removeItem(at: url) }
        })
        alert.addAction(UIAlertAction(title: "Import", style: .default) { [weak self] _ in
            self?.importSaves(urls)
        })
        // The picker is still closing; present once it is gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.presentOnTop(alert)
        }
    }

    private func importSaves(_ urls: [URL]) {
        let target = game
        Task { @MainActor in
            do {
                let count = try await Task.detached(priority: .userInitiated) {
                    try SaveArchive.importSaves(from: urls, into: target)
                }.value
                for url in urls { try? FileManager.default.removeItem(at: url) }
                showAlert("Saves imported", "Imported \(count) file(s). The game will restart.") { [weak self] in
                    self?.prepareAndLoad()
                }
            } catch {
                for url in urls { try? FileManager.default.removeItem(at: url) }
                showAlert("Import failed", error.localizedDescription)
            }
        }
    }

    private func restoreJSON(_ url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            showAlert("Restore failed", "The file could not be read.")
            return
        }
        Task { @MainActor in
            do {
                let result = try await SaveTools.restore(text, into: webView)
                var message = "Restored \(result.restoredKeys) key(s) and \(result.restoredRecords) record(s)."
                if !result.skipped.isEmpty {
                    message += " Skipped: \(result.skipped.joined(separator: ", "))."
                }
                showAlert("Saves restored", message + " The game will restart.") { [weak self] in
                    self?.prepareAndLoad()
                }
            } catch {
                showAlert("Restore failed", error.localizedDescription)
            }
        }
    }

    /// Copies browser-mode saves into save/ files once per game, the first time it runs in NW.js mode.
    private func migrateSavesIfNeeded() {
        guard game.usesNWMode, game.savesMigrated != true, !migrationRunning else { return }
        migrationRunning = true
        let isMZ = game.engine == .rpgMZ
        let name = game.name
        Task { @MainActor in
            defer { migrationRunning = false }
            do {
                let result = try await SaveTools.migrateBrowserSaves(isMZ: isMZ, in: webView)
                for line in result.log {
                    gameLog.add("save migration: \(line)")
                    AppLog.log("save migration (\(name)): \(line)")
                }
                guard result.ok else { return }
                update { $0.savesMigrated = true }
                if !result.written.isEmpty {
                    gameLog.add("save migration copied \(result.written.count) save(s); restarting so the game sees them")
                    prepareAndLoad()
                }
            } catch {
                gameLog.add("save migration failed: \(error.localizedDescription)")
                AppLog.log("save migration (\(name)) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Alerts

    /// 8.20.2: skips a screen that is closing (the Game Panel or the game menu that was just used) and waits for it,
    /// never presents the same controller twice, and gives share sheets their anchor.
    private func presentOnTop(_ controller: UIViewController, attempt: Int = 0) {
        if controller.presentingViewController != nil || controller.isBeingPresented { return }
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let busy = top.isBeingPresented || top.transitionCoordinator != nil || top.presentedViewController?.isBeingDismissed == true
        if busy && attempt < 12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.presentOnTop(controller, attempt: attempt + 1)
            }
            return
        }
        TopController.prepareForPhone(controller, on: top)
        top.present(controller, animated: true)
    }

    private func showAlert(_ title: String, _ message: String, onDone: (() -> Void)? = nil) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in onDone?() })
        presentOnTop(alert)
    }

    // MARK: - Playtime and cleanup

    /// Pauses the game loop and its audio, then counts playtime.
    @objc private func appWillResign() {
        accumulate()
        keyRouter.releaseAll()
        webView?.evaluateJavaScript("window.__nex && window.__nex.pause()")
    }

    @objc private func appDidBecomeActive() {
        guard !isShutDown else { return }
        sessionStart = Date()
        webView?.evaluateJavaScript("window.__nex && window.__nex.resume()")
    }

    private func accumulate() {
        guard let start = sessionStart else { return }
        sessionStart = nil
        let seconds = Date().timeIntervalSince(start)
        update {
            $0.playSeconds += seconds
            $0.lastPlayed = Date()
            // 7.1.0: a session of two minutes or more counts as "ran well" for Automatic routing.
            if seconds >= 120 { $0.lastGoodRuntime = .web }
        }
    }

    /// Safe to call more than once.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        accumulate()
        AppLog.noteGame(nil)
        statsTimer?.invalidate()
        statsTimer = nil
        scrollTimer?.invalidate()
        scrollTimer = nil
        bannerTimer?.invalidate()
        bannerTimer = nil
        controlBar.stop()
        softKeyboard.releaseModifiers()
        keySender.resignFirstResponder()
        loadTask?.cancel()
        gamepad.releaseAll()
        pcControls?.releaseAll()
        extrasController?.stop()
        extrasController = nil
        controllers?.stop()
        controllers = nil
        keyRouter.releaseAll()
        features.forEach { $0.shutdown() }
        NotificationCenter.default.removeObserver(self)
        UIApplication.shared.isIdleTimerDisabled = false
        OrientationManager.unlock()
        let content = webView?.configuration.userContentController
        content?.removeScriptMessageHandler(forName: "nexStats")
        content?.removeScriptMessageHandler(forName: "nexLog")
        content?.removeScriptMessageHandler(forName: "nexExit")
        content?.removeScriptMessageHandler(forName: "nexSize")
        pictureRefreshItems.forEach { $0.cancel() }
        pictureRefreshItems = []
        for name in featureHandlerNames { content?.removeScriptMessageHandler(forName: name) }
        featureHandlerNames = []
        webView?.stopLoading()
        localServer?.stop()
        localServer = nil
    }

    // MARK: - WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageHasLoaded = true
        if game.engine == .renpy {
            // RenPyWeb shows its own progress; the card goes once the page runs.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showStatus(nil) }
        } else {
            showStatus(nil)
        }
        applySpeed()
        applyStats()
        migrateSavesIfNeeded()
        features.forEach { $0.didFinishLoad() }
        applyPictureFilter()
        applyPageScaling()
        // The game's canvas appears a moment after the page loads: measure it again a few times.
        for delay in [0.5, 2.0, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.applyPictureTransform() }
        }
        checkStartPage()
        if game.engine == .godot {
            let probe = "'secure=' + window.isSecureContext + ' isolated=' + window.crossOriginIsolated + ' sab=' + (typeof SharedArrayBuffer !== 'undefined')"
            webView.evaluateJavaScript(probe) { [weak self] result, _ in
                if let text = result as? String { self?.gameLog.add("godot page: \(text)") }
            }
        }
    }

    /// A start page served as plain text means the file server answered with an error (missing file, no access):
    /// the page would be black text on black.
    private func checkStartPage() {
        let script = "document.contentType + '|' + (document.body ? document.body.innerText.slice(0, 120) : '')"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, let text = result as? String, text.hasPrefix("text/plain") else { return }
            let body = text.split(separator: "|", maxSplits: 1).last.map(String.init) ?? ""
            let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
            self.gameLog.add("the start page could not be served: \(detail)")
            self.showBanner("The game's start page could not be opened (\(detail)). Delete the game and import it again.")
        }
        guard game.engine.isRPGMaker else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.isShutDown else { return }
            let probe = "(typeof SceneManager !== 'undefined' && SceneManager._scene) ? SceneManager._scene.constructor.name : 'no scene yet'"
            self.webView.evaluateJavaScript(probe) { [weak self] result, _ in
                if let name = result as? String { self?.gameLog.add("15 s after loading the game is at: \(name)") }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // 10.5.15: a load the page itself stopped or turned into a download (Twine/SugarCube restart and save
        // export, link taps) ends here as "Frame load interrupted" (WebKit 102) or "cancelled" (-999). The game
        // keeps running behind it, so it must not be covered with the failure screen.
        let interrupted = (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
            || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
        if pageHasLoaded {
            gameLog.add("a page load stopped (\(error.localizedDescription)); the game keeps running")
            return
        }
        gameLog.add("load failed: \(error.localizedDescription)")
        if interrupted {
            // Another load may already be on its way; only fail if nothing loads.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.isShutDown, !self.pageHasLoaded, !self.webView.isLoading else { return }
                self.showFailure("The start page didn't load: \(error.localizedDescription)")
            }
            return
        }
        showFailure("The start page didn't load: \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        gameLog.add("the web content process stopped (probably out of memory); reloading")
        AppLog.log("\(game.name): web content process stopped (probably out of memory); reloaded")
        let now = Date()
        memoryKills = memoryKills.filter { now.timeIntervalSince($0) < 90 } + [now]
        if memoryKills.count >= 3 {
            // 8.11.2: three kills in 90 seconds means a reload loop; stop and say so.
            gameLog.add("the game was stopped 3 times in 90 seconds; not reloading again")
            showBanner("iOS keeps stopping this game because it needs too much memory. Close other apps, lower its resolution in Game Settings, or restart it from the game panel.")
            return
        }
        pageHasLoaded = false
        features.forEach { $0.pageProcessDied() }
        // 12.5.5: a short wait, so WebKit's graphics are there again when the game starts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.isShutDown else { return }
            self.webView.reload()
        }
        if !didWarnAboutMemory {
            didWarnAboutMemory = true
            showAlert("The game was reloaded",
                      "iOS stopped the game, probably because it used too much memory. NexPlay puts you back where you were up to half a minute ago if it could keep your place; if not, load your save.")
        }
    }

    // MARK: - Downloads (save exports from Twine, Ren'Py and other web games)

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // 10.5.16: a game page never turns into a data:/blob: page; that is a file the game saves
        // (FileSaver's fallback in iPad web views). Take the file and keep the game.
        let url = navigationAction.request.url
        let scheme = url?.scheme?.lowercased() ?? ""
        if let url, scheme == "data" || scheme == "blob", navigationAction.targetFrame?.isMainFrame ?? true {
            decisionHandler(.cancel)
            saveNavigatedFile(url)
            return
        }
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
    }

    private func saveNavigatedFile(_ url: URL) {
        if url.scheme?.lowercased() == "data" {
            guard let file = GameFileSaver.decodeDataURL(url) else {
                gameLog.add("the game's file couldn't be saved: unreadable data link")
                return
            }
            GameFileSaver.share(file.data, name: "", type: file.type, context: context)
            return
        }
        let script = "const r = await fetch(link); const b = await r.blob(); const t = await new Promise((ok, no) => { const f = new FileReader(); f.onload = () => ok(String(f.result)); f.onerror = () => no(f.error); f.readAsDataURL(b); }); return t;"
        webView.callAsyncJavaScript(script, arguments: ["link": url.absoluteString], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let value):
                if let text = value as? String, let link = URL(string: text), let file = GameFileSaver.decodeDataURL(link) {
                    GameFileSaver.share(file.data, name: "", type: file.type, context: self.context)
                } else {
                    self.gameLog.add("the game's file couldn't be saved: unreadable blob")
                }
            case .failure(let error):
                self.gameLog.add("the game's file couldn't be saved: \(error.localizedDescription)")
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GameDownloads-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Paths.safeName(suggestedFilename.isEmpty ? "\(game.name) file" : suggestedFilename)
        let target = folder.appendingPathComponent(name)
        downloadTargets[ObjectIdentifier(download)] = target
        gameLog.add("the game saves a file: \(name)")
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        share(file)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        gameLog.add("download failed: \(error.localizedDescription)")
        showBanner("The game's file couldn't be saved: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        gameLog.add("alert: \(message)")
        showAlert(game.name, message) { completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: game.name, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        presentOnTop(alert)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: game.name, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        presentOnTop(alert)
    }
}

// MARK: - PC Controls input (8.2.0)

extension PlayerViewController: PCControlsInput {
    func pcKey(_ key: PadKey, _ down: Bool) {
        controlBar.wake()
        keyRouter.press(key, down)
    }

    func pcMouse(right: Bool, down: Bool) {
        handleAction(right ? .mouseRight : .mouseLeft, down)
    }

    func pcToggleKeyboard() {
        toggleKeyboard()
    }

    func pcWheel(_ deltaY: Int) {
        extraWheel(deltaY)
    }
}

// MARK: - Extras host (8.2.1)

extension PlayerViewController: ExtrasHost {
    func extraKey(_ key: PadKey, _ down: Bool) {
        keyRouter.press(key, down)
    }

    func extraMouse(right: Bool, down: Bool) {
        handleAction(right ? .mouseRight : .mouseLeft, down)
    }

    func extraMoveMouse(by delta: CGPoint) {
        if let trackpad {
            trackpad.nudge(by: delta)
            return
        }
        guard let webView else { return }
        let frame = webView.frame
        let start = virtualCursor ?? CGPoint(x: frame.midX, y: frame.midY)
        let moved = CGPoint(x: min(max(start.x + delta.x, frame.minX), frame.maxX - 1),
                            y: min(max(start.y + delta.y, frame.minY), frame.maxY - 1))
        virtualCursor = moved
        sendMouse("move", at: moved, 0)
    }

    func extraPointer(_ type: String, at point: CGPoint, button: Int) {
        virtualCursor = point
        sendMouse(type, at: point, button)
    }

    func extraWheel(_ deltaY: Int) {
        webView?.evaluateJavaScript("window.__nexWheel && window.__nexWheel(\(deltaY))", completionHandler: nil)
    }

    func extraApp(_ kind: ExtraAction.Kind) {
        switch kind {
        case .gamePanel: handleAction(.gamePanel, true)
        case .keyboard: handleAction(.showKeyboard, true)
        case .quickSave: handleAction(.quickSave, true)
        case .quickLoad: handleAction(.quickLoad, true)
        default: break
        }
    }
}
