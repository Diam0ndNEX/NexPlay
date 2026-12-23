# NexPlay's own Windows engine (started 2026-12-23)

**Why.** BCD's GitHub account (thebcd69: bcd-games, bcd-wine, bcd-fex, bcd-dxmt, bcd-dock) can't be reached any more; the reason isn't known. NexPlay's Windows games come from it. LocalDevVPN, which JIT needs, left the App Store around 2026-12-10.

**What "own" means.** Wine (Windows itself), FEX (x86 to ARM) and DXMT (Direct3D to Metal) stay the base: open source, decades of work, not something to write again. Own = NexPlay keeps the complete source, builds it, fixes it and decides what goes in, with nobody else's repository in between. Licences and credits stay (GPL-3.0, LGPL, BCD's Credits line).

## Source (saved 2026-12-23)
| Branch | What |
|---|---|
| `engine-source/v0.1.721` | Exactly what today's engine was built from: BCD 8c784fe0, Wine c6059890, FEX c2c6997d, DXMT 55cecd98 (from public forks, commit ids checked). madeira-dock (Steam, unused) is Madeira's 67780ba9 instead of BCD's |
| `engine-source/madeira-2026-11-12` | Madeira fbad4304 with its Wine ddf92bab, FEX 1dc6ed49, DXMT 3d62913b |

Each branch is one commit of tar parts (`tools/windows/pack_source.sh`, `restore_source.sh`), never merged into main. Clone NexPlay with `--single-branch`, otherwise 430 MB come along. NexPlay/Windows/BCD (the app side) is already NexPlay source.

## Steps
1. **Build it ourselves.** build-windows-runtime.yml uses `engine-source/<version>`. First run: `force` on, `publish` off (does it build?), then publish and try it on the device against windows-engine-v0.1.721-8, which stays as the fallback.
2. **JIT without LocalDevVPN.** Own packet tunnel extension (the owner's profile grants packet-tunnel-provider, docs/OWNER-ANSWERS-7.0.md), GPL/MIT code to look at: jkcoxson/LocalDevVPN (check its licence first). Until then accept other loopback VPNs too: `LoopbackProbe` only tries 10.7.0.1.
3. **Name and trim.** "NexPlay Engine" in the app, the release and the scripts; the Steam/GOG/Epic/Dock parts out of the build; BCD's Credits line stays.
4. **Newer parts.** Compare with Madeira (it keeps moving: 32-bit, Direct3D 12, FFmpeg 7.1.5) and take its fixes one part at a time, one engine release per step.
5. **Games.** Fixes from the owner's Device Test ZIPs: general ones, not per game.
