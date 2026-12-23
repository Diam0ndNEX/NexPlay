#!/bin/bash
# NexPlay 11.2.0: puts the Windows engine's complete source (Wine, FEX, DXMT, the build scripts) in place from NexPlay's
# own copy, so the engine can be built when the projects it came from are gone (BCD's GitHub account disappeared in
# December 2026). The copy is the branch engine-source/<version> (made with pack_source.sh, one commit, never merged into
# main); the workflow checks that branch out next to this repository.
# Usage: restore_source.sh <checkout of that branch> <folder to fill>
set -euo pipefail
FROM="$(cd "$1" && pwd)"; DEST="$2"
(cd "$FROM" && if command -v sha256sum >/dev/null 2>&1; then sha256sum -c SHA256SUMS; else shasum -a 256 -c SHA256SUMS; fi)
mkdir -p "$DEST"
cat "$FROM"/engine-source.tar.part-* | tar -C "$DEST" --strip-components 1 -xf -
# The outer repository first, then the ones inside it.
(cd "$DEST" && find . -name .git -type d -prune | awk '{print length($0), $0}' | sort -n | cut -d' ' -f2-) | while read -r g; do
  d="$DEST/${g%.git}"
  git -C "$d" reset -q --hard HEAD
  echo "$(git -C "$d" rev-parse HEAD | cut -c1-12)  ${g%/.git}"
done

# 12.1.0: NexPlay's own fixes to the engine (source-patches/<folder>/*.patch), committed on top with a fixed name and date, so
# the same patches always give the same commit: the build knows its saved parts by commit and makes only the changed ones new.
PATCHES="$(cd "$(dirname "$0")" && pwd)/source-patches"
for dir in "$PATCHES"/*/; do
  name="$(basename "$dir")"
  [ "$name" = main ] && name=.   # source-patches/main = the outer repository
  for patch in "$dir"*.patch; do
    git -C "$DEST/$name" apply --index "$patch"
    GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" git -C "$DEST/$name" \
      -c user.name=NexPlay -c user.email=nexplay@localhost -c commit.gpgsign=false commit -q --no-verify -m "NexPlay: $(basename "$patch" .patch)"
    echo "$(git -C "$DEST/$name" rev-parse HEAD | cut -c1-12)  $name: $(basename "$patch")"
  done
done
