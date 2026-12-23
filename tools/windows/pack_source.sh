#!/bin/bash
# NexPlay 11.2.0: packs an engine source checkout (the tree and all its submodules, each with a shallow .git) into one file.
# Only the .git folders are packed: they hold every file, small and with checksums; restore_source.sh checks them out again.
# FEX's test programs and range-v3's web pages (100 MB) are left out: the engine is built without tests.
# The result is a folder for the branch that keeps it: engine-source.tar.part-* (GitHub takes files up to 100 MB) and
# SHA256SUMS. Usage: pack_source.sh <checkout> <out folder>
set -euo pipefail
SRC="$(cd "$1" && pwd)"; OUT="$2"; NAME=engine
mkdir -p "$OUT"
LIST=$(mktemp)
(cd "$SRC" && find . -name .git -type d -prune | sed 's|^\./||' | grep -vE 'fex-[a-z-]*tests?-bins|fex-posixtest-bins|gh-pages' | sort) > "$LIST"
echo "$(wc -l < "$LIST" | tr -d ' ') repositories"
tar -C "$SRC" --transform "s|^|$NAME/|" -cf - -T "$LIST" | split -b 90m - "$OUT/engine-source.tar.part-"
(cd "$OUT" && sha256sum engine-source.tar.part-* > SHA256SUMS)
ls -la "$OUT"
