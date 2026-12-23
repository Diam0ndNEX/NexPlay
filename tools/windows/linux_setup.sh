#!/bin/bash
# NexPlay 12.0.0: makes a Linux machine build the engine's Windows parts (Wine's Windows side, the DirectX compiler, ICU).
# They are compiled with llvm-mingw, which gives the same Windows files on Linux and on a Mac, and Linux runners are free at
# once while Macs are scarce. BCD's scripts expect the Mac names, so the Linux compiler goes into the folder they look in.
# Usage: linux_setup.sh <engine source folder>      (then run_bcd_ci.py --part ..., which leaves out the Mac-only steps)
set -euo pipefail
ROOT="$(cd "$1" && pwd)"
V=20260421
DIR="$ROOT/toolchains/llvm-mingw-$V-ucrt-macos-universal"
sudo apt-get install -y -q flex bison gettext ninja-build ruby >/dev/null || { sudo apt-get update -q >/dev/null; sudo apt-get install -y -q flex bison gettext ninja-build ruby >/dev/null; }
if [ ! -x "$DIR/bin/arm64ec-w64-mingw32-clang" ]; then
  mkdir -p "$ROOT/toolchains"
  curl -fsSL --retry 3 -o /tmp/llvm-mingw.tar.xz "https://github.com/mstorsjo/llvm-mingw/releases/download/$V/llvm-mingw-$V-ucrt-ubuntu-22.04-x86_64.tar.xz"
  tar -xJf /tmp/llvm-mingw.tar.xz -C "$ROOT/toolchains"
  mv "$ROOT/toolchains/llvm-mingw-$V-ucrt-ubuntu-22.04-x86_64" "$DIR"
fi
"$DIR/bin/arm64ec-w64-mingw32-clang" --version | head -1
# The scripts ask macOS how many cores there are.
mkdir -p "$ROOT/.nexplay-linux-bin"
printf '#!/bin/sh\ncase "$*" in *hw.ncpu*|*hw.logicalcpu*|*hw.physicalcpu*) nproc;; *) exit 1;; esac\n' > "$ROOT/.nexplay-linux-bin/sysctl"
chmod +x "$ROOT/.nexplay-linux-bin/sysctl"
# Only Wine's tools and Windows files are built here: its configure must not ask for the Linux desktop's libraries.
printf 'with_x=no\nwith_freetype=no\n' > "$ROOT/.nexplay-linux-bin/config.site"
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$ROOT/.nexplay-linux-bin" >> "$GITHUB_PATH"
  { echo "MINGW_OK=1"; echo "JOBS=$(nproc)"; echo "CONFIG_SITE=$ROOT/.nexplay-linux-bin/config.site"; } >> "$GITHUB_ENV"
fi
