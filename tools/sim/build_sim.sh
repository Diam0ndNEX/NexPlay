#!/usr/bin/env bash
# NexPlay 9.7.0: builds NexPlay for the iOS Simulator, for MobAI's simulator sessions
# (.github/workflows/ios-share.yml, `builder ios share`). The .app path goes to stdout, everything else to stderr,
# so the MobAI app can run this same script again to rebuild newer code on the live simulator.
#
# In the Simulator build: the app, every web engine (MV/MZ, HTML5, Godot, Ren'Py, Flash, Construct, Twine, Tyrano)
# and the XP/VX/Ace core (Empo's mkxp release has Simulator libraries).
# Left out: the Windows engine (its engine, JIT and Metal shader converter exist only for iPhones), the JIT helper
# (StikJIT ships only for iPhones) and EasyRPG (libretro has no Simulator core).
#
# Env: MOBAI_SIM_UDID (build for that simulator), NEXPLAY_MKXP=0 (skip the XP/VX/Ace core).
set -euo pipefail
exec 3>&1 1>&2

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
DD="$ROOT/DerivedData"

echo "==> NexPlay Simulator build"

# App icon (same as build.yml).
ICON=NexPlay/Assets.xcassets/AppIcon.appiconset/icon-1024.png
if [ ! -f "$ICON" ]; then
  python3 tools/make_icon.py "$ICON" || echo "::warning::The app icon could not be drawn"
fi

# XP/VX/Ace core for the Simulator. A failure only drops XP/VX/Ace from this build.
MKXP="${NEXPLAY_MKXP:-1}"
MKXP_FW="vendor/empo/ios/Dependencies/build-iphonesimulator-arm64/MkxpCore.framework"
if [ "$MKXP" = "1" ] && [ ! -f "$MKXP_FW/MkxpCore" ]; then
  if ! MKXP_SDK=iphonesimulator bash tools/fetch_mkxp_core.sh; then
    echo "::warning::The XP/VX/Ace core could not be built for the Simulator; this build has no XP/VX/Ace support"
    MKXP=0
  fi
fi

# project.yml without the JIT helper and StikJIT (iPhone-only), written as NexPlaySim.yml (not committed).
python3 - <<'PY'
import re
s = open("project.yml").read()
def cut(old):
    global s
    assert old in s, "project.yml changed, update tools/sim/build_sim.sh: " + old.splitlines()[0]
    s = s.replace(old, "", 1)
cut("      - target: NexPlayJITHelper\n")
cut("      - framework: vendor/StikJIT/StikJIT.xcframework\n        embed: true\n        link: false\n")
start = s.index("\n  NexPlayJITHelper:\n")
end = s.index("\n  NexPlayMemoryHost:\n")
# Keep the comment lines that belong to the next target.
end = s.rindex("\n\n", start, end) if "\n\n" in s[start:end] else end
s = s[:start] + s[end:]
assert "StikJIT.xcframework" not in s and "NexPlayJITHelper:" not in s
# 9.8.0: the UI tour test (tools/sim/UITour), Simulator builds only. targets: is project.yml's last key.
assert s.rstrip().splitlines()[-1].startswith("        ") and "\nschemes:" not in s
s = s.rstrip() + """

  NexPlayUITests:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "18.0"
    sources:
      - path: tools/sim/UITour
    dependencies:
      - target: NexPlay
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: com.nexplay.uitour
        TEST_TARGET_NAME: NexPlay
        SWIFT_VERSION: "5.0"

schemes:
  NexPlay:
    build:
      targets:
        NexPlay: all
    run:
      config: Debug
    test:
      config: Debug
      targets:
        - NexPlayUITests
"""
open("NexPlaySim.yml", "w").write(s)
PY

command -v xcodegen >/dev/null 2>&1 || HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
xcodegen generate --spec NexPlaySim.yml

if [ -n "${MOBAI_SIM_UDID:-}" ]; then
  DEST="id=$MOBAI_SIM_UDID"
else
  DEST="generic/platform=iOS Simulator"
fi
EXTRA=()
if [ "$MKXP" = "1" ]; then
  EXTRA+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG NEXPLAY_MKXP" "GCC_PREPROCESSOR_DEFINITIONS=DEBUG=1 NEXPLAY_MKXP=1")
fi

xcodebuild -project NexPlay.xcodeproj -scheme NexPlay \
  -configuration Debug \
  -destination "$DEST" \
  -derivedDataPath "$DD" \
  -quiet \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  COMPILER_INDEX_STORE_ENABLE=NO \
  "${EXTRA[@]}" \
  build

APP="$DD/Build/Products/Debug-iphonesimulator/NexPlay.app"
test -d "$APP" || { echo "::error::The build produced no NexPlay.app"; exit 1; }

if [ "$MKXP" = "1" ]; then
  mkdir -p "$APP/Frameworks"
  rm -rf "$APP/Frameworks/MkxpCore.framework"
  cp -R "$MKXP_FW" "$APP/Frameworks/"
  ANGLE="vendor/empo/ios/Dependencies/ANGLE/iphonesimulator"
  if [ -d "$ANGLE" ]; then
    find "$ANGLE" -maxdepth 2 -name '*.framework' -exec cp -R {} "$APP/Frameworks/" \;
  fi
  echo "==> XP/VX/Ace core added"
fi

echo "==> Built $APP"

# 9.7.1: test games for every engine, put into the app's Documents before MobAI shares the simulator
# (NexPlay imports them once at launch, SimTestGames.swift). Installing here keeps the data when mobai-ci
# installs the same app again. Failures only skip the test games.
put_test_games() {
  bash tools/sim/make_test_games.sh "$ROOT/build/sim-testgames" || return 1
  xcrun simctl bootstatus "$MOBAI_SIM_UDID" -b >/dev/null || return 1
  xcrun simctl install "$MOBAI_SIM_UDID" "$APP" || return 1
  local data
  data="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data)" || return 1
  # A rebuild on a live simulator: the games were imported already.
  if [ -f "$data/Documents/NexPlayTestGames/.imported" ]; then
    echo "==> test games already imported"
    return 0
  fi
  rm -rf "$data/Documents/NexPlayTestGames"
  mkdir -p "$data/Documents"
  cp -R "$ROOT/build/sim-testgames" "$data/Documents/NexPlayTestGames" || return 1
  echo "==> test games copied into the simulator"
  FRESH_TEST_GAMES=1
}
FRESH_TEST_GAMES=0
if [ -n "${MOBAI_SIM_UDID:-}" ] && [ "${NEXPLAY_SIM_TESTGAMES:-1}" = "1" ]; then
  put_test_games || echo "::warning::The test games could not be put into the simulator"
fi
# 9.8.0: the UI tour (tools/sim/UITour): a screenshot of every main screen, printed like the autotest's.
run_tour() {
  local dir="$ROOT/build/tour"
  rm -rf "$dir"; mkdir -p "$dir"
  local seen
  seen="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' NexPlay/WhatsNewView.swift | head -1)"
  TEST_RUNNER_NEXPLAY_TOUR_DIR="$dir" TEST_RUNNER_NEXPLAY_WHATSNEW="$seen" \
  xcodebuild test -project NexPlay.xcodeproj -scheme NexPlay -configuration Debug \
    -destination "id=$MOBAI_SIM_UDID" -derivedDataPath "$DD" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 900 -maximum-test-execution-time-allowance 1200 \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    "${EXTRA[@]}" 2>&1 | grep --line-buffered -E "\[tour\]|error:|failed|passed|Test Case|Assertion|crash|timed out|TEST (SUCCEEDED|FAILED)"
  # 9.8.3: when NexPlay stopped during the tour, its crash report and the end of the app log.
  local report data
  report="$(ls -t "$HOME"/Library/Logs/DiagnosticReports/NexPlay*.ips 2>/dev/null | head -1)"
  if [ -n "$report" ] && [ "$report" -nt "$dir" ]; then
    echo "[tour] crash report $(basename "$report"):"
    python3 tools/sim/crash_summary.py "$report" 2>&1 | sed 's/^/[tour]   /'
  fi
  data="$(xcrun simctl get_app_container "$MOBAI_SIM_UDID" com.nexplay.app data 2>/dev/null)"
  [ -n "$data" ] && tail -n 25 "$data/Library/Caches/NexPlay-app.log" 2>/dev/null | sed 's/^/[tour] app: /'
  for f in "$dir"/*.png; do
    [ -f "$f" ] || continue
    sips -Z 560 -s format jpeg -s formatOptions 50 "$f" --out "$f.jpg" >/dev/null 2>&1 || continue
    echo "NEXSHOT tour-$(basename "$f" .png)"
    base64 -i "$f.jpg" | tr -d '\n' | fold -w 4000
    echo
    echo "NEXSHOT END"
  done
}

# 9.7.3: play every test game once and print the results (first build of a session only, not MobAI rebuilds).
if [ "$FRESH_TEST_GAMES" = "1" ] && [ "${NEXPLAY_SIM_AUTOTEST:-1}" = "1" ]; then
  echo "::group::Autotest (every test game)"
  NEXPLAY_AUTOTEST_MIN_GAMES="$(find "$ROOT/build/sim-testgames" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" \
    bash tools/sim/autotest.sh "$MOBAI_SIM_UDID" "${NEXPLAY_AUTOTEST_SECONDS:-45}" || echo "::warning::The autotest stopped early"
  echo "::endgroup::"
  if [ "${NEXPLAY_SIM_TOUR:-1}" = "1" ]; then
    echo "::group::UI tour"
    run_tour || echo "::warning::The UI tour stopped early"
    echo "::endgroup::"
  fi
fi

echo "$APP" >&3
