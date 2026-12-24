# BCD's app code in NexPlay: origin and changes

This folder holds the app code of BCD (https://github.com/thebcd69/bcd-games, version **v0.1.1023**, commit
d1415bb (v0.1.653 → v0.1.721 on 2026-11-25, NexPlay 8.20.0; → v0.1.1023 on 2026-12-23, NexPlay 12.0.0)), from `app/Madeira`: every file of its Madeira target's Sources phase
(340 files) and the headers next to them. BCD is a fork of Madeira by Will Faust (https://github.com/willfaust/Madeira).
Every file keeps its own header and licence (GPL-3.0-only with BCD's additional terms, GPL-3.0-or-later from Madeira,
the Madeira Converter Exception). The licence files are in `third_party/bcd/` at the top of the repository.

Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)

This is a modified version of BCD and not the official BCD. NexPlay is a private app that compiles this code
into its own target (only in builds with the Windows engine, see `NexPlayWindows.yml` and `docs/WINDOWS-PORT.md`).

## Changes (GPL-3.0 section 5(a), BCD additional terms 4(c)2)

### 2026-11-13, NexPlay 8.0.0 (core merge)
- Not copied: `MadeiraApp.swift` (BCD's `@main` app; its init and WindowGroup are in `NexPlayBCDHost.swift`),
  `Info.plist`, the entitlements, `Assets.xcassets` (BCD's icon and logo), the Windows DLL folders, the static
  libraries and the other resources (they come from NexPlay's engine build: `tools/windows/package_engine.sh`).
- Added: `NexPlayBCDHost.swift` (NexPlay's code: engine start, library entries for NexPlay's games, the session
  screen NexPlay embeds, NexPlay's JIT), `build-headers/` (copies of BCD's `build/madeira_cfg.h`,
  `build/madeira_redact.h`, `build/bcd_epic_mask.h`), `recommendations.json` (from BCD's `recommended/`).
- `JITAllocator.c`, `WineProcessBridge.m`: the `../../build/*.h` includes point at `build-headers/`.
- Renamed BCD types whose names NexPlay already uses (both live in one Swift module now), in every file that names
  them: `ControlAction` → `BCDControlAction`, `CoverStore` → `BCDCoverStore`, `LibraryController` →
  `BCDLibraryController`, `LocalDevVPN` → `BCDLocalDevVPN`, `LoopbackProbe` → `BCDLoopbackProbe`,
  `OnboardingView` → `BCDOnboardingView`.
- `ContentView.swift`: no BCD front end (`BCDLiveFrontEnd` is replaced by `NexWindowsIdleView`; NexPlay's library
  starts games); Enable JIT uses NexPlay's JIT (`NexWindowsHost.enableJIT`, NexPlay's helper and pairing file) instead
  of BCD's JIT coordinator; BCD's JIT setup sheet is not shown; the restart alert names NexPlay.
- `Library.swift`: the one-game-per-run message names NexPlay.

### 2026-11-13, NexPlay 8.2.0 (Controls Style)
- Added: `NexPlayPCControls.swift` (NexPlay's code, not BCD's): BCD's touch layer and editor over NexPlay's web-view
  games, and NexPlay's pad over Windows games. No BCD file was changed.

### 2026-11-13, NexPlay 8.2.1 (layout presets)
- `NexPlayPCControls.swift` (NexPlay's code) gains `NexPCPresets`: NexPlay's layout presets written as BCD touch
  layouts. No BCD file was changed.

### 2026-11-15, NexPlay 8.3.1 (in-game menu)
- `BCDSession.swift`: the session layer doesn't draw `BCDInGameMenu` while `NexBCDMenu.replacesBCDMenu` is true (always,
  in NexPlay); the menu's model and its live source still open and close as before. NexPlay's Windows panel draws the
  same menu instead: added `NexPlayBCDMenu.swift` (NexPlay's code) shows `BCDLibraryMenuSource`'s tabs, sections, rows,
  pages and questions in NexPlay's in-game menu, with NexPlay's own sections next to them.

## 2026-11-15 (NexPlay 8.6.4)
- `app/MadeiraMemoryHost/MemoryHost.m` copied to `NexPlayMemoryHost/MemoryHost.m` (outside this folder: it is its own app
  extension target, NexPlayMemoryHost). Changed: the `#import` path of MemoryHostProtocol.h (now `../NexPlay/Windows/BCD/`),
  plus the "Modified for NexPlay" line. Its Info.plist (display name "NexPlay Memory") and entitlements (get-task-allow) are
  BCD's too. No file in this folder changed.


## 2026-11-15 (NexPlay 8.7.8)
- `Library.swift`: `LibraryModel.relativeToDrive` also maps a path inside NexPlay's game folder
  (Application Support/NexPlay/Games/<id>/...) to `NexPlay/<id>/...`. C:\NexPlay\<id> is a symbolic link to that folder,
  and BCD resolves links before checking that a program is on drive_c, so every NexPlay Windows game was refused with
  "Pick a program in drive_c".

## 2026-11-15 (NexPlay 8.7.9)
- `ContentView.swift`: `ControlsWindow.hitTest` returns nil while `NexWindowsHost.panelOpen` (NexPlay's Windows panel is
  on screen). The window sits above the app window and took every touch while BCD's menu or starting screen was up, so
  NexPlay's panel showed but none of its buttons worked.

## 2026-11-15 (NexPlay 8.7.10)
- `ContentView.swift`: `ControlsWindow.hitTest` also returns nil unless `NexWindowsHost.sessionOnScreen` (NexPlay's Windows
  game screen is up). The window stays above the app after a session and swallowed the library's Back, Play and menu touches.


## 2026-11-25 (NexPlay 8.20.0): update to BCD v0.1.721
- Every BCD file NexPlay had not changed was replaced by its v0.1.721 version (the type renames of 8.0.0 applied again);
  the five files NexPlay changes (`BCDSession.swift`, `ContentView.swift`, `JITAllocator.c`, `Library.swift`,
  `WineProcessBridge.m`) were merged three-way (BCD v0.1.653 → v0.1.721 on top of NexPlay's changes), which kept every
  NexPlay change listed above. The 46 sources BCD added to its Madeira target were copied (Amazon, GOG Galaxy and Steam for
  Windows store code included: compiled, never shown, as the rule of 2026-11-13 says).
- `BCDJapanese.c`: its `../../build/madeira_cfg.h` include points at `build-headers/` (as JITAllocator.c), plus the
  "Modified for NexPlay" line.
- `recommendations.json` and `build-headers/` refreshed from v0.1.721 (`recommended/`, `build/`).
- NexPlay's code: `NexPlayBCDGamePage.swift` hides BCD's new "gog-galaxy" game page group and adds `NexBCDJapanese`
  (the Japanese locale switch for NexPlay's game page hint); `NexPlayBCDSettings.swift` shows BCD's new CPU limit in the
  background, Ask Before Trying a Fix, Make Big Logs Smaller and the external drive speed test.


## 2026-11-29 (NexPlay 9.0.1): input focus inside NexPlay's presented game screen
- `HardwareInput.swift`: `computeBaseFocus` counts, for the game view's own window, only controllers presented over the
  game screen's top container (`presentationRoot`), not the window root's presentation (NexPlay presents the whole game
  screen full screen, so BCD's check always failed and no keyboard/mouse input reached the program). Added
  `reattachKeyboard()` (called by NexPlay when a session starts). "Modified for NexPlay" header line added.
- NexPlay's code: `NexPlayBCDHost.swift` sets InputSettings' pointer to touch once (`applyTapPointerOnce`).
- (9.0.3) `HardwareInput.swift`: `gcKeyEvents`, `wantsUIKitKeys`, a log of the first three GCKeyboard keys and of the
  keyboard at session start. NexPlay's code: `NexPlayWindowsKeys.swift` (UIKit press fallback while GCKeyboard is silent).


## 2026-12-23 (NexPlay 12.0.0): update to BCD v0.1.1023
- BCD's GitHub account is gone; the source comes from NexPlay's branch `engine-source/v0.1.1023` (docs/ENGINE-PLAN.md).
- 112 files replaced by their v0.1.1023 version (type renames of 8.0.0 applied again). `BCDSession.swift`, `ContentView.swift`,
  `HardwareInput.swift`, `Library.swift` and `WineProcessBridge.m` merged three-way, every NexPlay change kept. The 26 sources
  BCD added to its target were copied with their folders, plus `aspect-ratio-catalog.json`, `compatibility.json(.sig)`,
  `recommendations.json` and `build-headers/`.
- `LogUpload.swift`, `FeedbackUpload.swift`: `send` stops at once while `NexWindowsHost.uploadsOff` (always): no log, screenshot
  or feedback goes to BCD's server. "Modified for NexPlay" line added.
- NexPlay's code: `NexPlayBCDHost.swift` clears BCD's two Wine 12 test flags and adds `BCDSystemColorSchemeWatcher`, as
  BCD's MadeiraApp does now. Not taken over: BCD's TV scene (`BCDTVOutputLive.install`, `BCDTVAccessoryBridge`) and its WireGuard
  loopback start.
- `BCDTVOutput.swift`: the iOS 27 scene accessory is inside `#if BCD_SDK_IOS27_1` (GitHub's Macs have the iOS 26.5 SDK).
  "Modified for NexPlay" line added.

## 2026-12-23 (NexPlay 11.1.1): Direct3D 9 for NexPlay's games
- `BCDGraphicsDefaults.swift`: `folder(of:)` also accepts programs in NexPlay's game folder (C:\NexPlay\<id> is a link to it).
- `BCDGraphicsScan.swift`: the text inside SDL2.dll no longer counts as Direct3D 11/12 or DXGI.

## 2026-12-23 (NexPlay 12.1.0): touch in Windows games
- `ContentView.swift`: `MetalBackedView.tap(at:)`, a click at a place of the picture (Test Link).
- `BCDSessionLive.swift`, `BCDSettingsLive.swift`: choosing the pointer mode notes that the player chose it
  (`NexWindowsHost.pointerChosenKey`), so NexPlay stops setting "tap where you touch" at each start.
- NexPlay's code: `NexPlayBCDHost.swift` (pointer mode at each start, touch controls at the first start),
  `NexPlayPCControls.swift` (default layout), `NexPlayBCDMenu.swift` (values and choices without BCD's name).
- 2026-12-23 (12.1.0): Library.swift, BCDGamePageLive.swift, GameRecommendationsApply.swift: Aspect is the default for Aspect & scaling (the game's own shape), so windowed games aren't stretched to the screen's.
- 2026-12-23 (12.1.3): WineProcessBridge.m: `madeira_publish_host_cores` follows the game's MADEIRA_CPU_COUNT.
- 2026-12-23 (12.2.1): WineProcessBridge.m: `nexplay_seed_font_faces` links iOS's bold and italic faces into C:\windows\Fonts.
- 2026-12-23 (12.2.0): Winios' window census is used by NexPlay's `NexPlayFullScreen.swift` (no change to BCD's files).
- 2026-12-23 (12.3.0): `DockStartScreen.begin` leaves the census on while NexPlay looks at the windows; `WineProcessBridge.m` sets
  `MADEIRA_FONT_KEYS_REPAIR=1` unless the player set it.

### 2026-12-24, NexPlay 12.4.0
- `BCDSessionRecorderLive.swift`: never asks to send a log (`NexWindowsHost.asksForLogs`).
- `Library.swift`: `endUnansweredQuit()` ends the game when Quit is pressed again after 6 s; the words after the first Quit say so.
- `ContentView.swift`: `MetalBackedView.tap(at:)` (Test Link) moves the pointer first and holds the button longer.
