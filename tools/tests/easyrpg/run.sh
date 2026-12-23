#!/bin/bash
# 12.1.0: EasyRPG's own test game with the real Linux core through NexPlay's frontend. Needs gcc and the network.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
W="${1:-/tmp/nexplay-easyrpg}"
mkdir -p "$W"
[ -f "$W/core.zip" ] || curl -fsSL -o "$W/core.zip" https://buildbot.libretro.com/nightly/linux/x86_64/latest/easyrpg_libretro.so.zip
[ -f "$W/game.zip" ] || curl -fsSL -o "$W/game.zip" https://codeload.github.com/EasyRPG/TestGame/zip/refs/heads/master
(cd "$W" && unzip -qo core.zip && unzip -qo game.zip)
gcc -Wall -I"$ROOT/NexPlay/EasyRPG" "$ROOT/tools/tests/easyrpg/play.c" "$ROOT/NexPlay/EasyRPG/NexRetro.c" -o "$W/play" -ldl -lpthread
for game in 2000 2003; do
  "$W/play" "$W/easyrpg_libretro.so" "$W/TestGame-master/TestGame-$game/RPG_RT.ldb" 900 "$W/$game.ppm" 2>"$W/$game.log" || { tail -5 "$W/$game.log"; echo "RPG Maker $game: FAILED"; exit 1; }
done
