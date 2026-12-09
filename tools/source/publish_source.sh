#!/bin/bash
# 10.5.7: after build.yml publishes a release, adds that build to the AltStore-format source on the `source`
# branch (https://raw.githubusercontent.com/Diam0ndNEX/NexPlay/source/source.json; FlareStore, ESign,
# Feather, SideStore...). A branch of its own, so updating it never starts another app build.
# usage: publish_source.sh <tag> <ipa file>   (needs push rights: the workflow's GITHUB_TOKEN)
set -u
TAG="$1"; IPA="$2"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
VERSION="$(grep -m1 'MARKETING_VERSION' project.yml | sed 's/.*: *"\{0,1\}\([^"]*\)"\{0,1\}/\1/')"
BUILD="$(grep -m1 'CURRENT_PROJECT_VERSION' project.yml | sed 's/.*: *"\{0,1\}\([^"]*\)"\{0,1\}/\1/')"
SIZE="$(stat -f%z "$IPA" 2>/dev/null || stat -c%s "$IPA")"
DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
WORK="$(mktemp -d)"
git config --global user.name "github-actions[bot]"
git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"
if git ls-remote --exit-code --heads origin source >/dev/null 2>&1; then
  git fetch -q --depth 1 origin source && git worktree add -q "$WORK/src" FETCH_HEAD
  (cd "$WORK/src" && git checkout -q -B source)
else
  git worktree add -q --detach "$WORK/src" && (cd "$WORK/src" && git checkout -q --orphan source && git rm -rq . >/dev/null 2>&1; true)
fi
python3 tools/source/update_source.py "$WORK/src/source.json" "$VERSION" "$BUILD" "$TAG" "$(basename "$IPA")" "$SIZE" "$DATE" || exit 0
[ -f "$WORK/src/icon.png" ] || python3 tools/make_icon.py "$WORK/src/icon.png" >/dev/null 2>&1 || true
cd "$WORK/src"
git add -A
git commit -qm "NexPlay $VERSION ($BUILD) in the source" && git push -q origin source && echo "source branch updated"
true
