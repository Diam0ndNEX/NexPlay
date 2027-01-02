import CoreSpotlight
import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The orientations the app currently allows. The player changes this per game.
    static var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        #if NEXPLAY_WINDOWS
        // 8.0.0: a Windows game's orientation lock (BCD's session, BCDOrientation.swift) wins while it is on.
        if let mask = NexWindowsHost.orientationOverride { return mask }
        #endif
        return AppDelegate.orientationMask
    }
}

enum OrientationManager {
    @MainActor
    static func lock(_ mode: OrientationMode) {
        AppDelegate.orientationMask = mode.mask

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }

        // 8.19.0: every visible window's controllers (the key window can be a hidden game window after a native game).
        for window in scene.windows where !window.isHidden {
            var top = window.rootViewController
            while let current = top {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                top = current.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mode.mask)) { _ in }
    }

    /// The orientation outside games: free with Auto-rotate Outside Games, else portrait.
    /// 9.0.0: always free on iPad (keyboard cases hold it in landscape; Split View and Stage Manager windows have no
    /// fixed orientation anyway).
    static var outsideMode: OrientationMode {
        if UIDevice.current.userInterfaceIdiom == .pad { return .auto }
        return UserDefaults.standard.bool(forKey: SettingsKey.autoRotateOutside) ? .auto : .portrait
    }

    @MainActor
    static func unlock() { lock(outsideMode) }
}

@main
struct NexPlayApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()
    @StateObject private var collections = CollectionStore()
    @StateObject private var privacy = PrivacyLock()
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.theme) private var theme = "dark"

    init() {
        nex_launch_mark("3 app init")
        UserDefaults.standard.register(defaults: NexPlayApp.defaultSettings)
        NexFont.setUp()
        AppDelegate.orientationMask = OrientationManager.outsideMode.mask
        AppLog.installCrashRecorder()
        NexPickerFix.installIfNeeded()
        AppLog.noteLaunch()
        SystemReports.shared.start()
        HangWatch.shared.start()
        // 7.10.0: a game that was still starting when NexPlay last closed is marked "crashed at start".
        LaunchGuard.checkAtLaunch()
        #if NEXPLAY_WINDOWS
        // 8.7.10: after a crash the engine's log still holds what the game did last (before BCD rotates it).
        if AppLog.shared.text.split(separator: "\n").suffix(4).contains(where: { $0.contains("did not end cleanly") }) {
            DispatchQueue.global(qos: .utility).async { NexWindowsHost.dumpEngineLog("previous run") }
        }
        #endif
        nex_launch_mark("4 app init done")
    }

    static let defaultSettings: [String: Any] = [
        SettingsKey.silentModeAudio: true,
        SettingsKey.audioMixWithOthers: true,
        SettingsKey.audioAutoRepair: true,
        SettingsKey.showMenuButton: true,
        SettingsKey.keepScreenAwake: true,
        SettingsKey.desktopMode: true,
        SettingsKey.pixelatedScaling: false,
        SettingsKey.nwMode: true,
        SettingsKey.hapticsEnabled: true,
        SettingsKey.hapticStrength: 1,
        SettingsKey.controllerMode: "keys",
        SettingsKey.libraryLayout: "grid",
        SettingsKey.titleUnderCard: true,
        SettingsKey.showContinueCard: true,
        SettingsKey.theme: "dark",
        SettingsKey.autoBackup: true,
        SettingsKey.syncAuto: true,
        SettingsKey.backupRetention: 10,
        SettingsKey.barOpacity: 0.85,
        SettingsKey.barScale: 1.0,
        SettingsKey.barDrawer: "horizontal",
        SettingsKey.barGlass: true,
        SettingsKey.barAutoHide: true,
        SettingsKey.barShowFastForward: true,
        SettingsKey.barShowScreenshot: true,
        SettingsKey.barShowKeyboard: true,
        SettingsKey.barShowCheats: true,
        SettingsKey.screenScaling: "fit",
        SettingsKey.screenshotsToPhotos: true,
        SettingsKey.pixelFont: true,
        SettingsKey.tapOpensGamePage: true,
        SettingsKey.touchPadScale: 1.0,
        SettingsKey.touchPadOpacity: 1.0,
        SettingsKey.touchDirectionalType: "layout",
        SettingsKey.physicalControllerEnabled: true,
        SettingsKey.hidePadWithController: true,
        SettingsKey.hidePadWithKeyboard: true,
        SettingsKey.keyboardShortcutsInGames: true,
        SettingsKey.barWithController: false,
        SettingsKey.controllerRumble: true,
        SettingsKey.controllerKeysPlayerOne: false,
        SettingsKey.autoRotateInGames: false,
        SettingsKey.newGameOrientation: "landscape",
        SettingsKey.autoRotateOutside: false,
        SettingsKey.portraitGameOffset: 0.0,
        SettingsKey.animatedBackground: true,
        SettingsKey.backgroundTheme: "nebula",
        SettingsKey.colorProfile: "nebula",
        SettingsKey.whatsNewSeen: "",
        SettingsKey.jitAutoForGames: true,
        SettingsKey.jitAtLaunch: false,
        SettingsKey.powerProfile: "balanced",
        SettingsKey.idlePauseMinutes: 10,
        SettingsKey.thermalGuard: true,
        SettingsKey.hudCorner: "topLeft",
        SettingsKey.hudLayout: "tune",
        SettingsKey.dailyGoalMinutes: 0,
        SettingsKey.breakReminderMinutes: 0,
        SettingsKey.journalEnabled: true,
        SettingsKey.homeSections: "",
        SettingsKey.libraryGrouping: "none",
        SettingsKey.libraryCardSize: "medium",
        SettingsKey.spotlightGames: false,
    ]

    private var colorScheme: ColorScheme? {
        switch theme {
        case "light": return .light
        case "system": return nil
        default: return .dark
        }
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                // 8.1.1: SF Rounded for everything people read; the pixel font only in big titles (NexType.display).
                .font(NexType.body)
                .fontDesign(.rounded)
                .environmentObject(store)
                .environmentObject(collections)
                .environmentObject(privacy)
                .environmentObject(appState)
                .preferredColorScheme(colorScheme)
                .onOpenURL { url in open(url) }
                // 11.0.0: a game tapped in iOS search opens its page.
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let id = SpotlightIndex.gameID(activity) { appState.pendingPage = id }
                }
                .task {
                    nex_launch_mark("5 first screen shown")
                    OrientationManager.unlock()
                    // 8.2.2: player order, player lights and rumble for every engine.
                    NexControllerHub.shared.start()
                    TestLink.shared.apply()
                    #if targetEnvironment(simulator)
                    // 9.7.1: Simulator builds import the test games build_sim.sh put in Documents/NexPlayTestGames.
                    await SimTestGames.importPending(into: store)
                    if let address = SimChecks.server {
                        await SimChecks.run(store: store, collections: collections, privacy: privacy, address: address)
                    }
                    if let id = SimTestGames.autoPlayID {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        AppLog.log("simulator: auto-play \(id.uuidString)")
                        appState.pendingPlay = id
                    }
                    #endif
                    // 6.3.0: Settings > JIT & Performance > Enable JIT at App Launch.
                    if UserDefaults.standard.bool(forKey: SettingsKey.jitAtLaunch) {
                        JITManager.shared.enable()
                    }
                    // 9.11.0: saves and states from the other device (Settings > Import & Backup > Sync).
                    SyncFolder.autoSync(store.games)
                    // A backup pass 30 seconds after launch, like Empo.
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    backUpAll()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        AppLog.noteActive()
                    case .background:
                        store.flushSave()
                        AppLog.noteBackground()
                        privacy.lock()
                        backUpAll()
                    default:
                        break
                    }
                }
        }
    }

    private func backUpAll() {
        guard AutoBackup.isEnabled else { return }
        let games = store.games
        Task.detached(priority: .utility) {
            let count = AutoBackup.runAll(games)
            if count > 0 { AppLog.log("automatic backup: \(count) game(s)") }
        }
    }

    /// A ZIP of saves opened from another app goes to the backup picker; anything else is imported as a game.
    private func open(_ url: URL) {
        if url.scheme?.lowercased() == PlayLink.scheme {
            if let id = PlayLink.gameID(in: url) { appState.pendingPlay = id }
            if let link = NexLink(url) { appState.pendingLink = link }
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        if AutoBackup.looksLikeSaveBackup(url) {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: url, to: copy)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
            appState.pendingBackup = copy
            return
        }
        if scoped { url.stopAccessingSecurityScopedResource() }
        // Inbox copies (files opened from other apps) are deleted by the import queue when it is done with them.
        AppLog.log("import: opened from another app: \(url.lastPathComponent)")
        Task { await store.importItems([url]) }
    }
}
