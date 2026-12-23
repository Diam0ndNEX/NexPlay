#!/bin/bash
# NexPlay: BCD's staging step links changed copies of a few Wine modules from the object files of the PE builds. The saved Linux
# build has none (they are dropped to keep the cache small), so make just those modules' objects again: a minute.
# Usage: wine_objects.sh <bcd root>   (runs right before "Stage Wine 12 PE farms", see fix_bcd.py)
set -euo pipefail
BCD="$(cd "$1" && pwd)"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc)}"
export PATH="${MINGW:-$BCD/toolchains/llvm-mingw-20260421-ucrt-macos-universal/bin}:$PATH"
MODULES="$(python3 -B - "$BCD" <<'PY'
import re, sys
sys.path.insert(0, sys.argv[1] + "/build/wine12")
import profiles
names = {"winegstreamer", "ddraw", "ntdll"}
for task in profiles.tasks():
    found = re.match(r"(?:dlls|programs)/([^/]+)/", str(task[2]))
    if found: names.add(found.group(1))
print("|".join(sorted(re.escape(n) for n in names)))
PY
)"
for arch in arm64ec aarch64 i386; do
  cd "$BCD/wine/build-$arch"
  LIST=()
  while read -r o; do [ -f "$o" ] || LIST+=("$o"); done < <(grep -oE "^(dlls|programs)/($MODULES)/$arch-windows/[^ :]+\.o:" Makefile | tr -d : | sort -u)
  echo "wine_objects: $arch: ${#LIST[@]} object files to make ($MODULES)"
  [ "${#LIST[@]}" -gt 0 ] || continue
  # The source is newer than the saved Makefile here; that must not start a new configure.
  make -o Makefile -o config.status -o ../configure -j"$JOBS" "${LIST[@]}" > /tmp/wine-objects-$arch.log 2>&1 ||
    { tail -30 /tmp/wine-objects-$arch.log; echo "::error::wine_objects: $arch failed"; exit 1; }
done
