#!/bin/bash
# NexPlay 8.0.0: run by build.yml before "xcodegen generate". Downloads the newest windows-engine-* release (made by the
# "Build Windows runtime" workflow) into vendor/bcd-engine and turns the Windows engine on (NexPlayWindows.yml).
# Without a release the app is built without Windows games, with a warning.
# Usage: fetch_engine.sh   (from the repo root; needs GH_TOKEN and GITHUB_REPOSITORY)
set -euo pipefail
# 8.7.3: tools/windows/ENGINE_OFF present = build without the Windows engine (launch-crash test: 7.13.6 opens, 8.x closes at once).
if [ -f tools/windows/ENGINE_OFF ]; then
  echo "::warning::tools/windows/ENGINE_OFF is present, so this build has no Windows engine (test build)."
  exit 0
fi
REPO="${GITHUB_REPOSITORY:?}"
DEST=vendor/bcd-engine
# 8.20.0: the engine must be built from the BCD version NexPlay's BCD code (NexPlay/Windows/BCD) comes from: newer app code
# calls engine functions an older engine lacks (frame generation, present-fx...) and the link fails. Only a release of
# tools/windows/runtime.version is used; without one the app is built without the engine, with a warning.
WANT=$(tr -d ' \n' < tools/windows/runtime.version)
# 11.0.0: asked for by tag name. The list of the newest 100 releases loses the engine once 100 app builds follow it, and
# the app would then quietly be built without Windows games.
TAG=$(gh api "repos/$REPO/git/matching-refs/tags/windows-engine-$WANT-" --paginate --jq '.[].ref' 2>/dev/null \
  | sed 's|^refs/tags/||' | sort -t- -k4 -V | tail -1 || true)
if [ -n "$TAG" ] && [ "$(gh api "repos/$REPO/releases/tags/$TAG" --jq '.draft' 2>/dev/null || echo true)" != "false" ]; then TAG=""; fi
if [ -z "$TAG" ]; then
  echo "::warning::No windows-engine release for BCD $WANT yet, so this build has no Windows games. Run the \"Build Windows runtime\" workflow, then build again."
  exit 0
fi
if [ -f "$DEST/ENGINE.tag" ] && [ "$(cat "$DEST/ENGINE.tag")" = "$TAG" ] && [ -d "$DEST/lib" ]; then
  echo "Windows engine $TAG already here"
else
  rm -rf "$DEST"
  W=$(mktemp -d)
  gh release download "$TAG" --repo "$REPO" --pattern 'BCDEngine.zip*' --dir "$W"
  shopt -s nullglob
  PARTS=("$W"/BCDEngine.zip.part-*)
  if [ "${#PARTS[@]}" -gt 0 ]; then cat "${PARTS[@]}" > "$W/BCDEngine.zip"; rm -f "${PARTS[@]}"; fi
  unzip -q "$W/BCDEngine.zip" -d "$W/x"
  mkdir -p vendor
  mv "$W/x/BCDEngine" "$DEST"
  rm -rf "$W"
  echo "$TAG" > "$DEST/ENGINE.tag"
fi
[ -f "$DEST/lib/libntdll_unix.a" ] || { echo "::error::$TAG has no libntdll_unix.a"; exit 1; }
cp tools/windows/NexPlayWindows-on.yml NexPlayWindows.yml
echo "NEXPLAY_WINDOWS=1" >> "${GITHUB_ENV:-/dev/null}"
echo "::notice::Windows engine $TAG: BCD's code is compiled into this build ($(du -sh "$DEST" | cut -f1) engine)"
