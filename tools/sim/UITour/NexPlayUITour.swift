// NexPlay 9.8.0: a UI test that walks every main screen of NexPlay in the Simulator and saves a screenshot of each.
// Built only into Simulator builds (tools/sim/build_sim.sh adds the target to NexPlaySim.yml); never part of the app.
// Screenshots go to $NEXPLAY_TOUR_DIR (a folder on the Mac; simulator processes can write there), named
// NN-<screen>.png; tools/sim/autotest.sh prints them into the run log. Every step is optional: a missing button
// is noted in tour.txt and the tour goes on.
import XCTest

final class NexPlayUITour: XCTestCase {
    private var app: XCUIApplication!
    private var outDir: URL!
    private var count = 0
    private var notes: [String] = []

    override func setUp() {
        continueAfterFailure = true
        let dir = ProcessInfo.processInfo.environment["NEXPLAY_TOUR_DIR"] ?? NSTemporaryDirectory() + "nexplay-tour"
        outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        app = XCUIApplication()
        // Bool values as property lists: "NO" arrives as a string, and `as? Bool` reads (AppStorage, ControlPrefs)
        // then fall back to their defaults.
        // No endless background animation: XCUITest waits for an idle app before every query (9.7.8's tour hung).
        if ProcessInfo.processInfo.environment["NEXPLAY_TOUR_LANDSCAPE"] == "1" { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchArguments += ["-onboarding7Seen", "<true/>", "-animatedBackground", "<false/>",
                               // The Simulator reports a gamepad and a hardware keyboard: keep the bar and pad visible.
                               "-barWithController", "<true/>", "-hidePadWithController", "<false/>", "-hidePadWithKeyboard", "<false/>"]
        if let seen = ProcessInfo.processInfo.environment["NEXPLAY_WHATSNEW"] {
            app.launchArguments += ["-whatsNewSeen", seen]
        }
    }

    override func tearDown() {
        let text = notes.joined(separator: "\n") + "\n"
        try? text.write(to: outDir.appendingPathComponent("tour.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: helpers

    private func note(_ text: String) { notes.append(text); print("[tour] " + text) }

    private func shot(_ name: String) {
        count += 1
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let file = outDir.appendingPathComponent(String(format: "%02d-%@.png", count, name))
        try? data.write(to: file)
        note("shot \(file.lastPathComponent)")
    }

    @discardableResult
    private func tap(_ label: String, in query: XCUIElementQuery? = nil, timeout: TimeInterval = 4) -> Bool {
        let q = query ?? app.buttons
        let element = q[label].firstMatch
        if element.waitForExistence(timeout: timeout) {
            // 9.8.1: the first match can be a hidden twin (tab bar labels were "missing" in 9.8.0): take any hittable
            // match, else tap the first one's centre.
            let all = q.matching(NSPredicate(format: "label == %@ OR identifier == %@", label, label)).allElementsBoundByIndex
            if let hit = all.first(where: { $0.isHittable }) { hit.tap(); return true }
            let frame = element.frame
            if frame.width > 0, frame.height > 0, frame.minX.isFinite, frame.minY.isFinite {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return true
            }
        }
        // A label that starts the same way ("Game Panel (hold for the game menu)").
        let partial = q.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        if partial.exists, partial.isHittable {
            partial.tap()
            return true
        }
        note("missing: \(label)")
        return false
    }

    private func wait(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// A control bar button: opens the bar first only when the button isn't showing (the handle toggles it).
    private func barTap(_ label: String) -> Bool {
        let button = app.buttons[label].firstMatch
        if !(button.exists && button.isHittable) {
            // Wake the bar with a tap near the top edge, away from the game's own menus.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
            wait(0.6)
            if !(button.exists && button.isHittable) { _ = tap("Game controls", timeout: 2); wait(0.8) }
        }
        return tap(label, timeout: 2)
    }

    /// 9.8.3: NexPlay closed (crash): note it, start it again and go back to `tab`, so the tour covers the rest.
    private func relaunchIfClosed(then tab: String) {
        guard app.state != .runningForeground else { return }
        note("NexPlay closed (state \(app.state.rawValue)); starting it again")
        app.launch()
        wait(4)
        tap(tab)
        wait(1.5)
    }

    private func back() {
        // Close first: a game page panel has Close and the page behind it has Back.
        for label in ["Close", "Done", "Back to the game", "Back"] {
            // 10.0.2: like tap(), any hittable match (the game page's Back has a hidden twin).
            let all = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
            if let b = all.first(where: { $0.isHittable }) { b.tap(); wait(0.8); return }
        }
        let nav = app.navigationBars.buttons.element(boundBy: 0)
        if nav.exists, nav.isHittable { nav.tap(); wait(0.8); return }
        app.swipeDown()
        wait(0.8)
    }

    /// Closes an open menu without touching what is behind it.
    private func tapOutside() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45)).tap()
    }

    /// 11.0.0: closes whatever covers the tabs, so one wrong tap doesn't cost the rest of the tour.
    private func goHome() {
        for _ in 0..<4 {
            let tab = app.buttons.matching(NSPredicate(format: "label == %@", "Settings")).allElementsBoundByIndex
            if tab.contains(where: { $0.isHittable }) { return }
            back()
        }
    }

    /// The first library game whose title contains `name`.
    private func openGame(_ name: String) -> Bool {
        goHome()
        tap("Library")
        wait(1)
        app.swipeDown()
        wait(0.6)
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch
        guard title.waitForExistence(timeout: 5) else { note("no game \(name)"); return false }
        for _ in 0..<4 where !title.isHittable { app.swipeUp(); wait(0.8) }
        guard title.isHittable else { note("game \(name) not on screen"); return false }
        title.tap()
        wait(2)
        return true
    }

    // MARK: the tour

    /// 11.1.0: the main screens again in light mode (iPhone) or on the side (iPad), and the screens the long tour skips.
    func testLook() {
        app.launchArguments += ["-theme", ProcessInfo.processInfo.environment["NEXPLAY_TOUR_THEME"] ?? "light"]
        app.launch()
        wait(8)
        let ok = app.alerts.buttons["OK"].firstMatch
        if ok.exists { ok.tap(); wait(1) }
        tap("Home"); wait(1.5); shot("look-home")
        tap("Activity"); wait(1.5); shot("look-activity")
        tap("Library"); wait(1.5); shot("look-library")
        tap("Sort and view"); wait(1)
        if tap("Arrange by Hand…") { wait(1.5); shot("look-arrange"); tap("Cancel"); wait(1) } else { tapOutside() }
        tap("Settings"); wait(1.5); shot("look-settings")
        let controls = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Controls")).firstMatch
        if controls.waitForExistence(timeout: 3) { controls.tap(); wait(1.5); shot("look-controls"); back() }
        if openGame("CommunityLighting") { shot("look-game-page"); back() }
        // The cheat engine of web games, in a Twine story.
        if openGame("Bench Twine"), tap("Play") {
            _ = app.buttons["Game controls"].firstMatch.waitForExistence(timeout: 30)
            wait(8); shot("look-twine")
            if barTap("Cheat engine") { wait(2); shot("look-web-cheats"); back() }
        }
    }

    func testTour() {
        app.launch()
        wait(10) // test games are imported at the first launch
        let ok = app.alerts.buttons["OK"].firstMatch
        if ok.exists { shot("import-notes"); ok.tap(); wait(1) }

        // Library
        tap("Home"); wait(1.5); shot("home")
        app.swipeUp(); wait(0.8); shot("home-shelves")
        app.swipeDown(); app.swipeDown(); wait(1.5); shot("home-top-again")
        if tap("Search everything") {
            wait(1); shot("palette")
            if app.keyboards.firstMatch.waitForExistence(timeout: 3) { app.typeText("ben") } else { note("no keyboard in the palette") }; wait(1); shot("palette-typed")
            back()
        }
        if tap("Edit Home") { wait(1); shot("home-editor"); back() }
        tap("Activity"); wait(1.5); shot("activity")
        app.swipeUp(); wait(0.8); shot("activity-more")
        app.swipeUp(); wait(0.8); shot("activity-end")
        tap("Library"); wait(1.5); shot("library")
        tap("Sort and view"); wait(1); shot("library-sort-menu"); tapOutside(); wait(1.5)
        tap("Add games"); wait(1); shot("add-menu"); tapOutside(); wait(1.5); goHome(); tap("Library"); wait(1)

        // Settings home and every page
        goHome()
        tap("Settings"); wait(1.5); shot("settings")
        let pages = ["Setup Center", "Appearance", "Controls", "Gameplay & Performance", "JIT & Performance",
                     "Windows Games", "Translation", "Privacy", "Import & Backup", "Advanced", "Diagnostics"]
        for page in pages {
            relaunchIfClosed(then: "Settings")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", page)).firstMatch
            let cell = row.exists ? row : app.staticTexts[page].firstMatch
            if !cell.waitForExistence(timeout: 3) { app.swipeUp(); wait(0.6) }
            if cell.exists {
                cell.tap(); wait(1.5)
                shot("settings-" + page.lowercased().replacingOccurrences(of: " ", with: "-")
                    .replacingOccurrences(of: "&", with: "and"))
                guard app.state == .runningForeground else { continue }
                app.swipeUp(); wait(0.6)
                shot("settings-" + page.lowercased().replacingOccurrences(of: " ", with: "-")
                    .replacingOccurrences(of: "&", with: "and") + "-more")
                back()
            } else {
                note("missing settings page: \(page)")
            }
        }

        // 12.6.0: the Logs screen (inside Advanced)
        relaunchIfClosed(then: "Settings")
        if tap("Advanced") {
            if !app.buttons["Logs"].firstMatch.waitForExistence(timeout: 3) { app.swipeUp(); wait(0.6) }
            if tap("Logs") { wait(2); shot("settings-logs"); back() }
            back()
        }

        // Game page and its panels (an MV/MZ game has every section)
        let rpg = ProcessInfo.processInfo.environment["NEXPLAY_TOUR_GAME"] ?? "CommunityLighting"
        relaunchIfClosed(then: "Library")
        if openGame(rpg) {
            shot("game-page")
            app.swipeUp(); wait(0.8); shot("game-page-more")
            app.swipeDown(); wait(0.6)
            for panel in ["Options", "Saves", "Media", "Mods"] {
                if tap(panel) { wait(1.5); shot("game-page-" + panel.lowercased()); back() }
            }
            // In game
            if tap("Play") {
                _ = app.buttons["Game controls"].firstMatch.waitForExistence(timeout: 40)
                wait(18)
                shot("in-game")
                // The bar fades after 5 s; a tap on the game wakes it.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                wait(1)
                                if tap("Game controls") {
                    wait(1); shot("control-bar")
                    if tap("Game Panel") {
                        wait(1.5); shot("game-panel-game")
                        for tab in ["Display", "Controls", "Tools"] {
                            if tap(tab) {
                                wait(1); shot("game-panel-" + tab.lowercased())
                                if tab == "Display" { app.swipeUp(); app.swipeUp(); wait(0.8); if tap("Old TV") { wait(0.8) }; shot("game-panel-effects") }
                                if tab == "Controls", tap("Macros") { wait(0.8); shot("game-panel-macros"); tap("Back"); wait(0.6) }
                                if tab == "Tools", tap("Notebook") { wait(1); shot("notebook"); back() }
                            }
                        }
                        tap("Game"); wait(0.5)
                        if tap("Quick Save") { wait(2); shot("game-panel-quick-saved") }
                        back()
                    }
                    if barTap("Show or hide on-screen controls") { wait(1); shot("on-screen-controls") }
                    if barTap("Edit controls") {
                        wait(1.5); shot("edit-controls")
                        // 10.0.1: the same bar button (a check while editing) ends edit mode; back() left it on.
                        _ = barTap("Edit controls"); wait(1)
                    }
                    if barTap("Cheat engine") { wait(1.5); shot("cheat-engine"); back() }
                    if barTap("Keyboard") { wait(1.5); shot("pc-keyboard"); back() }
                    if barTap("Exit game") {
                        wait(1); shot("exit-confirm")
                        let exit = app.buttons.matching(NSPredicate(format: "label == 'Exit'")).allElementsBoundByIndex.last
                        exit?.tap()
                        wait(2)
                    }
                }
                shot("after-exit")
            }
        }

        // Other engines' game pages
        for name in ["Godot", "RenPy", "Twine", "Flash", "2048", "XP"] {
            relaunchIfClosed(then: "Library")
            if openGame(name) { shot("game-page-" + name.lowercased()); back() }
        }
    }
}
