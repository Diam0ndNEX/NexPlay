#!/usr/bin/env bash
# NexPlay 9.7.1: small test games for the Simulator, made without any engine's editor.
# build_sim.sh copies them into the simulator's Documents/NexPlayTestGames; NexPlay imports them once at launch
# (SimTestGames.swift, Simulator builds only), so every engine can be tried without downloads.
# Usage: make_test_games.sh <out dir>
set -euo pipefail
OUT="$1"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
rm -rf "$OUT"
mkdir -p "$OUT"

# Godot desktop packs (Godot 4 and Godot 3), the same packs the game bench uses.
mkdir -p "$OUT/Bench Godot 4" "$OUT/Bench Godot 3"
python3 "$ROOT/tools/tests/make_test_pck.py" "$OUT/Bench Godot 4/BenchGodot4.pck" 4.3 >&2
python3 "$ROOT/tools/tests/make_test_pck.py" "$OUT/Bench Godot 3/BenchGodot3.pck" 3.5.3 >&2

# Twine archive (story data without a story format): NexPlay plays it inside its bundled SugarCube 2.
mkdir -p "$OUT/Bench Twine"
cat > "$OUT/Bench Twine/Bench Twine.html" <<'HTML'
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Bench Twine</title></head><body>
<tw-storydata name="Bench Twine" startnode="1" creator="Twine" creator-version="2.10.0" ifid="8F2A3C1E-5B7D-4E9A-A1C2-3D4E5F6A7B8C" zoom="1" format="SugarCube" format-version="2.37.3" options="" hidden>
<tw-passagedata pid="1" name="Start" tags="" position="100,100" size="100,100">Bench Twine is running.

[[Go on|Second]]</tw-passagedata>
<tw-passagedata pid="2" name="Second" tags="" position="250,100" size="100,100">Second passage reached.

[[Back to the start|Start]]</tw-passagedata>
</tw-storydata>
</body></html>
HTML

# Ren'Py: a script-only game (Ren'Py compiles it on first start and uses its default screens).
mkdir -p "$OUT/Bench RenPy/game"
cat > "$OUT/Bench RenPy/game/options.rpy" <<'RPY'
define config.name = "Bench RenPy"
define config.version = "1.0"
define config.save_directory = "BenchRenPy-1"
RPY
cat > "$OUT/Bench RenPy/game/script.rpy" <<'RPY'
label start:
    "Bench Ren'Py is running."
    menu:
        "Pick one":
            "First choice taken."
        "Or the other":
            "Second choice taken."
    "The end."
    return
RPY

# Flash: a small Ruffle test movie (tools/sim/assets/README.txt).
mkdir -p "$OUT/Bench Flash"
cp "$ROOT/tools/sim/assets/bench-flash.swf" "$OUT/Bench Flash/Bench Flash.swf"

# Free web games from GitHub (same ones as the game bench); a failed download only skips that game.
fetch_zip() { # name url [folder inside the repository]
  local tmp; tmp="$(mktemp -d)"
  if curl -fsSL --retry 2 --max-time 180 -o "$tmp/g.zip" "$2" && unzip -q "$tmp/g.zip" -d "$tmp/x"; then
    mkdir -p "$OUT/$1" && cp -R "$tmp"/x/*/"${3:-.}"/. "$OUT/$1/" && echo "==> $1 downloaded" >&2
  else
    echo "::warning::$1 could not be downloaded" >&2
  fi
  rm -rf "$tmp"
}
if [ "${NEXPLAY_TESTGAMES_DOWNLOADS:-1}" = "1" ]; then
  fetch_zip "Bench HTML5 2048" https://github.com/gabrielecirulli/2048/archive/HEAD.zip
  fetch_zip "Bench Tyrano" https://github.com/ShikemokuMK/tyranoscript/archive/HEAD.zip
  # 9.7.5: RPG Maker MZ (and its MV twin is in the same repository).
  fetch_zip "Bench MZ" https://github.com/ImaginaryVillain/community_lights/archive/HEAD.zip CommunityLightingMZDemo
fi

echo "==> test games in $OUT:" >&2
ls "$OUT" >&2
