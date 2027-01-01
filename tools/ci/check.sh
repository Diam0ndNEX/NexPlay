#!/bin/bash
# NexPlay 11.0.0: the quick checks before (and beside) the Xcode build. About a minute on Linux, no Xcode needed; the
# build workflow's check job runs it and stops the slow Mac build when something here fails. Also runs by hand.
#   1. every Swift file parses (missing braces, half-replaced lines)
#   2. the logic in NexPlay/Core passes its tests
#   3. no file outside Windows/BCD shares a name with one inside it (Xcode: "filename used twice")
#   4. page scripts parse, the web cheat engine's tests pass, WebCheatsScript.swift matches its source
#   5. the changelog's newest entry is the version in project.yml
set -uo pipefail
cd "$(dirname "$0")/../.."
FAIL=0
bad() { echo "::error::$1"; FAIL=1; }

echo "== versions"
VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\([^"]*\)".*/\1/p' project.yml | head -1)"
# 12.0.0: only a release needs its changelog entry; a test build of another branch gets a warning (it was stopped by this).
note() { if [ -n "${GITHUB_REF_NAME:-}" ] && [ "$GITHUB_REF_NAME" != main ]; then echo "::warning::$1"; else bad "$1"; fi; }
grep -q "^\*\*$VERSION:" docs/CHANGELOG.md || note "docs/CHANGELOG.md has no entry for $VERSION"
[ "$(grep -m1 -oE '^\*\*[0-9]+\.[0-9]+\.[0-9]+:' docs/CHANGELOG.md)" = "**$VERSION:" ] || note "The changelog's newest entry is not $VERSION"

echo "== file names"
DOUBLE="$(comm -12 <(find NexPlay -name '*.swift' -not -path '*/Windows/BCD/*' -exec basename {} \; | sort -u) <(find NexPlay/Windows/BCD -name '*.swift' -exec basename {} \; | sort -u))"
[ -z "$DOUBLE" ] || bad "Used twice, inside and outside Windows/BCD: $DOUBLE"

echo "== scripts"
if command -v node >/dev/null; then
  node tools/webcheats/test.js > /tmp/webcheats.txt 2>&1 || { tail -20 /tmp/webcheats.txt; bad "tools/webcheats/test.js failed"; }
  node tools/tests/game_fix_test.js NexPlay/Core/GameFixScript.swift > /tmp/gamefix.txt 2>&1 || { tail -5 /tmp/gamefix.txt; bad "tools/tests/game_fix_test.js failed"; }
  node tools/tests/audio_guard_test.js || bad "tools/tests/audio_guard_test.js failed"
  cp NexPlay/WebCheatsScript.swift /tmp/before.swift
  python3 tools/webcheats/gen.py >/dev/null 2>&1
  cmp -s /tmp/before.swift NexPlay/WebCheatsScript.swift || { cp /tmp/before.swift NexPlay/WebCheatsScript.swift; bad "WebCheatsScript.swift is not what tools/webcheats/gen.py makes"; }
fi
for f in $(git ls-files 'tools/*.sh'); do bash -n "$f" || bad "$f doesn't parse"; done
python3 - <<'PY' || bad "A Python tool doesn't parse"
import ast, subprocess
for f in subprocess.check_output(["git", "ls-files", "tools/*.py"], text=True).split():
    ast.parse(open(f, encoding="utf-8").read(), f)
PY

echo "== Swift"
if command -v swiftc >/dev/null; then
  git ls-files 'NexPlay/*.swift' 'NexPlayJITHelper/*.swift' 'NexPlayTunnel/*.swift' 'tools/*.swift' | xargs -P "$(getconf _NPROCESSORS_ONLN)" -n 12 swiftc -frontend -parse > /tmp/parse.txt 2>&1
  if grep -q ' error: ' /tmp/parse.txt; then
    grep ' error: ' /tmp/parse.txt | head -20
    bad "$(grep -m1 ' error: ' /tmp/parse.txt)"
  fi
  if swiftc -o /tmp/nexplay-logic NexPlay/Core/*.swift NexPlay/Windows/WindowsPE.swift tools/tests/logic/main.swift 2>/tmp/logic.txt; then
    /tmp/nexplay-logic /tmp/link.js /tmp/pieces.json || bad "The NexPlay/Core tests failed"
    if command -v node >/dev/null; then
      node tools/tests/translate_test.js NexPlay/Core/TranslationScript.swift /tmp/pieces.json || bad "tools/tests/translate_test.js failed"
    fi
  else
    cat /tmp/logic.txt; bad "NexPlay/Core doesn't compile: $(grep -m1 'error:' /tmp/logic.txt)"
  fi
else
  echo "::warning::No Swift here, so Swift files were not checked"
fi
[ $FAIL = 0 ] && echo "All checks passed for $VERSION"
exit $FAIL
