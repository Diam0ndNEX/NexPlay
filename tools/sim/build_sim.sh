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

# XcodeGen from the cached tools folder (Homebrew took 10-37 s).
BIN="$ROOT/build/tools-bin"
if ! command -v xcodegen >/dev/null 2>&1; then
  if [ ! -x "$BIN/xcodegen/bin/xcodegen" ]; then
    mkdir -p "$BIN"
    curl -fsSL -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip && (cd "$BIN" && unzip -qo /tmp/xcodegen.zip) || true
  fi
  [ -x "$BIN/xcodegen/bin/xcodegen" ] && export PATH="$BIN/xcodegen/bin:$PATH"
fi
command -v xcodegen >/dev/null 2>&1 || HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
xcodegen generate --spec NexPlaySim.yml
# 11.2.0: dates made from the content, as in the app build: with a restored DerivedData only changed files compile.
python3 tools/ci/stable_mtimes.py "$ROOT" vendor NexPlay.xcodeproj || true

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

# 11.2.0: tests are not part of the build any more: tools/sim/parts.sh runs the ones asked for (quick-test.yml).
# For a MobAI session the test games are still put into the simulator, so there is something to play.
if [ -n "${MOBAI_SIM_UDID:-}" ] && [ "${NEXPLAY_SIM_TESTGAMES:-1}" = "1" ]; then
  bash tools/sim/parts.sh prepare || echo "::warning::The test games could not be put into the simulator"
fi

echo "$APP" >&3
