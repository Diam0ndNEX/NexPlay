#!/bin/bash
# NexPlay 10.3.0: everything build.yml does between "caches restored" and "IPA ready", in one script, so the build can
# be tuned without pasting a new workflow file. Writes NexPlay-unsigned.ipa (or NexPlay-mkxp-unsigned.ipa) and
# IPA_NAME to $GITHUB_ENV.
#
# Faster than before:
#  - XcodeGen and ldid come from tools-bin (cached) instead of Homebrew (about 20 s less),
#  - every source file gets a date made from its content (tools/ci/stable_mtimes.py), and build.yml restores last
#    run's Xcode build folder, so only changed files are compiled again (5+ min -> about 1 min for a small change),
#  - the setup downloads run side by side, as before.
# Env: NEXPLAY_MKXP (1/0), GH_TOKEN, NEXPLAY_CLEAN=1 to ignore the restored build folder.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
T0=$(date +%s)
step() { echo "::endgroup::"; echo "::group::$1 (+$(( $(date +%s) - T0 )) s)"; }
echo "::group::start"

# --- Tools: XcodeGen and ldid without Homebrew -----------------------------------------------------------------
step "XcodeGen and ldid"
BIN="$ROOT/build/tools-bin"
mkdir -p "$BIN"
if [ ! -x "$BIN/xcodegen/bin/xcodegen" ]; then
  if curl -fsSL -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip; then
    (cd "$BIN" && unzip -qo /tmp/xcodegen.zip) || true
  fi
fi
if [ ! -x "$BIN/ldid" ]; then
  curl -fsSL -o "$BIN/ldid" https://github.com/ProcursusTeam/ldid/releases/latest/download/ldid_macosx_arm64 && chmod +x "$BIN/ldid" || rm -f "$BIN/ldid"
fi
if [ -x "$BIN/xcodegen/bin/xcodegen" ]; then export PATH="$BIN/xcodegen/bin:$PATH"; fi
if [ -x "$BIN/ldid" ] && "$BIN/ldid" 2>&1 | grep -qi usage; then export PATH="$BIN:$PATH"; fi
NEED=()
command -v xcodegen >/dev/null || NEED+=(xcodegen)
command -v ldid >/dev/null || NEED+=(ldid)
if [ ${#NEED[@]} -gt 0 ]; then
  echo "Homebrew for: ${NEED[*]}"
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install "${NEED[@]}" || { echo "::error::couldn't install ${NEED[*]}"; exit 1; }
fi
xcodegen --version || true

# --- Downloads side by side: Windows engine, mkxp core, StikJIT, app icon ------------------------------------------
step "Setup downloads"
mkdir -p build/setup-logs
bash tools/windows/fetch_engine.sh > build/setup-logs/engine.log 2>&1 &
P_ENGINE=$!
P_MKXP=""
if [ "${NEXPLAY_MKXP:-1}" = "1" ]; then
  bash tools/fetch_mkxp_core.sh > build/setup-logs/mkxp.log 2>&1 &
  P_MKXP=$!
fi
bash tools/fetch_stikjit.sh > build/setup-logs/stikjit.log 2>&1 &
P_JIT=$!
ICON=NexPlay/Assets.xcassets/AppIcon.appiconset/icon-1024.png
STAMP="$(shasum -a 256 tools/make_icon.py | cut -c1-16)"
if [ -f "build/icon-cache/$STAMP.png" ]; then
  cp "build/icon-cache/$STAMP.png" "$ICON"
  echo "icon from the cache"
else
  python3 tools/make_icon.py "$ICON" && mkdir -p build/icon-cache && rm -f build/icon-cache/*.png && cp "$ICON" "build/icon-cache/$STAMP.png"
fi
FAIL=0
wait $P_ENGINE || { echo "::error::Windows engine step failed"; FAIL=1; }
wait $P_JIT || { echo "::error::StikJIT step failed"; FAIL=1; }
if [ -n "$P_MKXP" ] && ! wait $P_MKXP; then
  echo "::warning::The XP/VX/Ace core could not be fetched; this build has no XP/VX/Ace support"
  NEXPLAY_MKXP=0
fi
for f in build/setup-logs/*.log; do echo "--- $f"; cat "$f"; done
[ $FAIL = 0 ] || exit 1
# fetch_engine.sh may have switched the engine on through GITHUB_ENV; read it for this shell too.
if [ -n "${GITHUB_ENV:-}" ] && grep -q '^NEXPLAY_WINDOWS=1' "$GITHUB_ENV" 2>/dev/null; then export NEXPLAY_WINDOWS=1; fi

# --- Project, stable dates -----------------------------------------------------------------------------------------
step "Xcode project"
xcodegen generate --quiet || xcodegen generate || exit 1
python3 tools/ci/stable_mtimes.py "$ROOT" vendor NexPlay.xcodeproj

# --- Build -----------------------------------------------------------------------------------------------------------
step "Build"
if [ "${NEXPLAY_CLEAN:-0}" = "1" ]; then
  echo "clean build asked for: the restored build folder is not used"
  rm -rf build/Build build/ModuleCache.noindex
fi
if [ -d build/Build/Intermediates.noindex ]; then echo "last run's build folder is here: incremental build"; else echo "no build folder from an earlier run: full build"; fi
EXTRA=()
if [ "${NEXPLAY_MKXP:-0}" = "1" ]; then
  EXTRA+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=NEXPLAY_MKXP" "GCC_PREPROCESSOR_DEFINITIONS=NEXPLAY_MKXP=1")
fi
run_build() {
  xcodebuild -project NexPlay.xcodeproj -scheme NexPlay \
    -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath build \
    -skipPackagePluginValidation -skipMacroValidation \
    -quiet -showBuildTimingSummary \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    SWIFT_COMPILATION_MODE=singlefile \
    DEBUG_INFORMATION_FORMAT=dwarf \
    COMPILER_INDEX_STORE_ENABLE=NO \
    ENABLE_PREVIEWS=NO \
    ONLY_ACTIVE_ARCH=YES \
    "${EXTRA[@]}" 2>&1 | tee build/xcodebuild.log
  return ${PIPESTATUS[0]}
}
if ! run_build; then
  # A restored build folder can go stale (new Xcode on the runner, a moved file). Only then build again from
  # scratch; a real compile error ("error:" in a source file) fails at once.
  # 11.0.0: the first errors go on the run's summary page.
  if [ -d build/Build/Intermediates.noindex ] && ! grep -qE '\.(swift|m|mm|c|cpp|h):[0-9]+:[0-9]+: error:' build/xcodebuild.log; then
    echo "::warning::The incremental build failed without a source error; building again from scratch"
    rm -rf build/Build build/ModuleCache.noindex
    run_build || { python3 tools/ci/summary.py build/xcodebuild.log failed $(( $(date +%s) - T0 )); exit 1; }
  else
    python3 tools/ci/summary.py build/xcodebuild.log failed $(( $(date +%s) - T0 ))
    exit 1
  fi
fi

# --- Package -------------------------------------------------------------------------------------------------------
step "Package IPA"
rm -rf Payload
mkdir Payload
cp -R build/Build/Products/Release-iphoneos/NexPlay.app Payload/
NAME=NexPlay-unsigned
if [ "${NEXPLAY_MKXP:-0}" = "1" ]; then
  DEPS=vendor/empo/ios/Dependencies
  mkdir -p Payload/NexPlay.app/Frameworks
  cp -R "$DEPS/build-iphoneos-arm64/MkxpCore.framework" Payload/NexPlay.app/Frameworks/
  if [ -d "$DEPS/ANGLE/iphoneos" ]; then
    find "$DEPS/ANGLE/iphoneos" -maxdepth 2 -name '*.framework' -exec cp -R {} Payload/NexPlay.app/Frameworks/ \;
  fi
  NAME=NexPlay-mkxp-unsigned
fi
HELPER=Payload/NexPlay.app/PlugIns/NexPlayJITHelper.appex
test -f "$HELPER/NexPlayJITHelper" || { echo "::error::The JIT helper is missing from the app"; exit 1; }
test -d Payload/NexPlay.app/Frameworks/StikJIT.framework || { echo "::error::StikJIT.framework is missing from the app"; exit 1; }
bash tools/ci/package_extras.sh Payload/NexPlay.app || exit 1
ldid -SNexPlayJITHelper/NexPlayJITHelper.entitlements "$HELPER/NexPlayJITHelper"
ldid -SNexPlay/NexPlay.entitlements Payload/NexPlay.app/NexPlay
echo "Entitlements in the app binary:"; ldid -e Payload/NexPlay.app/NexPlay
rm -f "$NAME.ipa"
# Files that are packed already (runtimes, pictures, sounds) are stored: faster, and hardly larger.
zip -qry -1 -n .zip:.gz:.xz:.7z:.png:.jpg:.car:.ogg:.m4a:.mp3:.wasm:.br "$NAME.ipa" Payload
ls -la "$NAME.ipa"
[ -n "${GITHUB_ENV:-}" ] && { echo "IPA_NAME=$NAME" >> "$GITHUB_ENV"; echo "NEXPLAY_MKXP=${NEXPLAY_MKXP:-0}" >> "$GITHUB_ENV"; }
echo "::endgroup::"
python3 tools/ci/release_notes.py build/release-notes.md
python3 tools/ci/summary.py build/xcodebuild.log ok $(( $(date +%s) - T0 ))
echo "build_app.sh done in $(( $(date +%s) - T0 )) s"
