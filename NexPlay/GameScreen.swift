import SwiftUI
import UIKit

/// The full-screen player for any game. `GameRuntimes` (Runtimes.swift) picks how it runs: the web player for
/// MV/MZ/HTML5 and the web runtimes, the Ruby core for XP/VX/Ace, Windows when chosen for the game.
struct GameScreen: UIViewControllerRepresentable {
    let game: Game
    let store: LibraryStore
    let onExit: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        // 7.10.0: crash-safe launch. Cleared after 20 seconds or when the game closes.
        LaunchGuard.begin(game, runtime: GameRuntimes.kind(for: game))
        NexPlaySession.begin(game)
        // 11.0.0: break reminder, daily goal, and play time for the Ruby core (its player never counted any).
        // Nothing behind the game moves while it runs.
        DispatchQueue.main.async { BackgroundMotion.shared.covered = true }
        // 11.1.0: after the loading screen has its picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if BackgroundMotion.shared.covered { CoverCache.letGo() } }
        SessionCare.shared.begin(game, store: store, countsTime: GameRuntimes.kind(for: game) == .ruby)
        // 10.2.0: games that read their files from disk get their mods copied in (and taken out again when they are
        // turned off).
        // 10.2.1: web games get the files the game doesn't have too (their own mod loaders list folders).
        BrokenWriteRepair.runOnce(game: game)
        BrokenWriteRepair.resetFastCutInsOnce(game: game)
        let reportGame = game
        DispatchQueue.global(qos: .utility).async { BrokenWriteRepair.logFolders(game: reportGame) }
        let onDisk = GameRuntimes.kind(for: game) != .web
        ModInstaller.sync(game: game, install: true, addsOnly: !onDisk, onWindows: GameRuntimes.kind(for: game) == .windows)
        let id = game.id
        let exit = onExit
        let leave: () -> Void = {
            LaunchGuard.end(id)
            SessionCare.shared.end()
            exit()
        }
        // 11.2.0: Test Link's Quit. The Ruby core only ends with NexPlay; Windows games set their own (WindowsLaunchController).
        TestLinkGame.clear()
        if GameRuntimes.kind(for: game) != .ruby { TestLinkGame.quit = leave }
        return GameRuntimes.runtime(for: game).makeViewController(game: game, store: store, onExit: leave)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: ()) {
        SessionCare.shared.end()
        TestLinkGame.clear()
        DispatchQueue.main.async { BackgroundMotion.shared.covered = false }
        if let player = uiViewController as? PlayerViewController {
            player.shutdown()
        }
        if let easyrpg = uiViewController as? EasyRPGViewController {
            easyrpg.shutdown()
        }
        if let ruby = uiViewController as? RubyPlayerControlling {
            ruby.shutdownRuby()
        }
    }
}

/// What the app needs from a Ruby (RPG Maker XP/VX/Ace) core. Builds without the core use `RubyCoreStub`.
@MainActor
protocol RubyGameRunner {
    /// True when a Ruby game can start now (core in the build and none ran this launch).
    var isAvailable: Bool { get }
    /// 8.19.0: true when this build contains a working core, even if a game already ran this launch. Routing and the
    /// library's "needs setup" marks use this: after one Ace game every XP/VX/Ace game was sent to the Windows runtime
    /// (Game.exe) or marked as missing its runtime.
    var isInBuild: Bool { get }
    /// A short reason shown when the core is missing or can't start another game.
    var unavailableReason: String { get }
    func makeViewController(game: Game, onExit: @escaping () -> Void) -> UIViewController
}

/// A view controller that runs a Ruby game and must be told when the player closes.
@MainActor
protocol RubyPlayerControlling: AnyObject {
    func shutdownRuby()
}

enum RubyCore {
    /// The runner of this build. Builds with `NEXPLAY_MKXP` replace the stub (see NexPlay/MKXP/).
    @MainActor static var runner: RubyGameRunner = {
        #if NEXPLAY_MKXP
        return MkxpRunner()
        #else
        return RubyCoreStub()
        #endif
    }()
}

/// Used when the app is built without the mkxp core.
struct RubyCoreStub: RubyGameRunner {
    var isAvailable: Bool { false }
    var isInBuild: Bool { false }

    var unavailableReason: String {
        "This build has no mkxp core, so RPG Maker XP, VX and VX Ace games can't start yet. They stay in your library and will run once a build with the core is installed."
    }

    func makeViewController(game: Game, onExit: @escaping () -> Void) -> UIViewController {
        RuntimeUnavailableController.make(title: game.name, reason: unavailableReason, onExit: onExit)
    }
}
