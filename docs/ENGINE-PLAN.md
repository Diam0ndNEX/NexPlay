# NexPlay's own Windows engine (started 2026-12-23)

**Why.** BCD's GitHub account (thebcd69: bcd-games, bcd-wine, bcd-fex, bcd-dxmt, bcd-dock) can't be reached any more; the reason isn't known. NexPlay's Windows games come from it. LocalDevVPN, which JIT needs, left the App Store around 2026-12-10.

**What "own" means.** Wine (Windows itself), FEX (x86 to ARM) and DXMT (Direct3D to Metal) stay the base: open source, decades of work, not something to write again. Own = NexPlay keeps the complete source, builds it, fixes it and decides what goes in, with nobody else's repository in between. Licences and credits stay (GPL-3.0, LGPL, BCD's Credits line).

## Source (saved 2026-12-23)
| Branch | What |
|---|---|
| `engine-source/v0.1.721` | Exactly what today's engine was built from: BCD 8c784fe0, Wine c6059890, FEX c2c6997d, DXMT 55cecd98 (from public forks, commit ids checked). madeira-dock (Steam, unused) is Madeira's 67780ba9 instead of BCD's |
| `engine-source/v0.1.1023` | The newest BCD found (2026-12-19): BCD d1415bbc, Wine 41b95aa2 (Wine 12), FEX 96ce68ff, DXMT 55cecd98 |
| `engine-source/madeira-2026-11-12` | Madeira fbad4304 with its Wine ddf92bab, FEX 1dc6ed49, DXMT 3d62913b |

Each branch is one commit of tar parts (`tools/windows/pack_source.sh`, `restore_source.sh`), never merged into main. Clone NexPlay with `--single-branch`, otherwise 680 MB come along. NexPlay/Windows/BCD (the app side) is already NexPlay source.

## State (2026-12-23, 06:45)
- Branch `engine-1023` = NexPlay 12.0.0: app side merged from 0.1.721 to 0.1.1023 (112 files replaced, 5 merged, 26 new sources), uploads off, scroll wheel in PC Controls, `runtime.version` = v0.1.1023. All of it compiles (run 51257072640); linking only lacked four `madeira_wg_loopback_*` functions, which come from the new engine's `libmadeira_rppairing.a`.
- Engine 0.1.1023 building: run 51256879854 (publishes `windows-engine-v0.1.1023-*`). When it is there: test build of `engine-1023` (`gh workflow run build.yml --ref engine-1023 -f release=false`), fix what is left, What's New for 12.0.0, merge into main = release.
- Tell the owner before 12.0.0: Wine 12 upgrades the Windows drive in place (registry copy in `.bcd-wine11-backup`), so make a Full Backup first; 11.1.0 stays available as the way back.

## Own fixes (since 2026-12-23)
`tools/windows/source-patches/<wine|FEX|...>/NNNN-what.patch`, made with `git diff` in the saved source. `source-patches/main` = the outer repository (build/ntdll-unix, app side of the engine). restore_source.sh commits them on top with a fixed name and date, so the build sees a new commit and makes only that part again. After adding one: Run workflow with `force` on; `then_build` = main starts a test build of NexPlay with the new engine.

## Build time
Measured on the 0.1.721 build of 2026-11-26: 52 of 57 minutes on one Mac doing one thing after another (DirectX compiler 14, Wine DLLs 14, ICU 3.5, DXMT 3), after 20 minutes for LLVM when nothing is cached. Since 2026-12-23: the slow parts run side by side; dxc, icu and wine-pe make Windows files and run on Linux (`linux_setup.sh`: no waiting for a Mac), only llvm, opengl, base and the last job need Macs, parts of another version are taken over when BCD's own keys still match, the engine is published before the caches are saved, and `then_build` starts a NexPlay test build right after.

Measured 2026-12-23 for 0.1.1023, parts built from nothing: on Linux (starts at once) DirectX compiler 17 min, ICU under 5, Wine DLLs 27; on a Mac base under 10, opengl 7. All at the same time, so the slowest part counts. A saved part is not built again. `only_part` builds one part next to a running build; `mac` picks the Mac type (start both, keep the first that gets one). Linux needs three settings to build the same Wine files as a Mac (tools/windows/linux_setup.sh): no X11/FreeType, HOST_ARCH aarch64 for the Windows side, winscard on.


## Steps
1. **Build it ourselves.** build-windows-runtime.yml uses `engine-source/<version>`. First run: `force` on, `publish` off (does it build?), then publish and try it on the device against windows-engine-v0.1.721-8, which stays as the fallback.
2. **JIT without LocalDevVPN.** BCD 0.1.1023 already has a WireGuard answerer (`WireGuardLoopback` in JITNetwork.swift, build/rppairing-ios/src/loopback.rs): the App Store WireGuard app with a loopback profile instead of LocalDevVPN; NexPlay's JITManager and helper have to use it. After that the fully own way: packet tunnel extension (the owner's profile grants packet-tunnel-provider, docs/OWNER-ANSWERS-7.0.md), GPL/MIT code to look at: jkcoxson/LocalDevVPN (check its licence first). Until then accept other loopback VPNs too: `LoopbackProbe` only tries 10.7.0.1.
3. **Name and trim.** "NexPlay Engine" in the app, the release and the scripts; the Steam/GOG/Epic/Dock parts out of the build; BCD's Credits line stays.
4. **Newer parts.** Move from 0.1.721 to the saved 0.1.1023 (app side: three-way merge as in 8.20.0). Madeira's last commit (2026-11-12) is older than 0.1.721, so it only matters again when it moves on. Forks with their own fixes to look at: Strike-Kaboom/bcd-games (M5 iPad), AvagHovhannisyann (4 KB pages on 16 KB memory).
5. **Games.** Fixes from the owner's Device Test ZIPs: general ones, not per game.
