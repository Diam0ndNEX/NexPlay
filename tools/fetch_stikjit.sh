#!/bin/bash
# 6.3.0: puts StikJIT.xcframework into vendor/StikJIT for NexPlay's JIT helper extension.
# StikJIT, https://github.com/StikDebug/StikJIT (MPL-2.0), bundles idevice by Jackson Coxson (MIT).
# 12.5.2: always built from source: StikJIT at the tag in tools/jit/stikjit.version, with idevice at the commit in
# tools/jit/idevice.commit + tools/jit/idevice-nexplay.patch. CI only (cached): vendor/ is never committed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d ' \n\r' < "$ROOT/tools/jit/stikjit.version")"
IDEVICE_COMMIT="$(tr -d ' \n\r' < "$ROOT/tools/jit/idevice.commit")"
PATCH="$(shasum -a 256 "$ROOT/tools/jit/idevice-nexplay.patch" | cut -c1-12)"
DEST="$ROOT/vendor/StikJIT"
# 8.7.7: read the whole output first; `xcodebuild -version | head -1` crashes xcodebuild 26.6 with a broken pipe.
XCODE_VERSION_TEXT="$(xcodebuild -version)"
STAMP="$VERSION / idevice ${IDEVICE_COMMIT:0:7} $PATCH / interface 2 / ${XCODE_VERSION_TEXT%%$'\n'*}"
# 7.13.2: the workflow caches vendor/StikJIT; reuse it when it was made for this version and this Xcode.
if [ -d "$DEST/StikJIT.xcframework" ] && [ "$(cat "$DEST/.stamp" 2>/dev/null)" = "$STAMP" ]; then
  echo "StikJIT $STAMP from the cache"
  exit 0
fi
rm -rf "$DEST"
mkdir -p "$DEST"
echo "StikJIT $STAMP"

FW="$DEST/StikJIT.xcframework/ios-arm64/StikJIT.framework"

# 11.2.0: the module and its main type are both called StikJIT, so Xcode 26 reads "StikJIT.DDIPaths" in the
# interface as a member of the type and stops. Names without the module in front mean the same thing.
unqualify() {
  local interface
  for interface in "$FW/Modules/StikJIT.swiftmodule/"*.swiftinterface; do
    [ -f "$interface" ] || continue
    python3 "$ROOT/tools/jit/unqualify_interface.py" "$interface" StikJIT
  done
}

# Can this Xcode read the interface?
readable() {
  local interface sdk ok=0
  sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
  for interface in "$FW/Modules/StikJIT.swiftmodule/"*.swiftinterface; do
    xcrun swift-frontend -typecheck-module-from-interface "$interface" -sdk "$sdk" \
      -module-cache-path "$DEST/interface-cache" -module-name StikJIT || ok=1
  done
  rm -rf "$DEST/interface-cache"
  return $ok
}

# 12.5.2: idevice with its upload fix. The library inside StikJIT 2.0.1 (jktcp 0.1.7) can cut a packet off in the middle
# of a large upload; the device then resets the connection, and the Developer Disk Image (20 MB) never gets installed.
IDEVICE="$DEST/idevice"
rm -rf "$IDEVICE" "$DEST/src"
git init -q "$IDEVICE"
git -C "$IDEVICE" fetch -q --depth 1 https://github.com/jkcoxson/idevice.git "$IDEVICE_COMMIT"
git -C "$IDEVICE" checkout -q FETCH_HEAD
git -C "$IDEVICE" apply "$ROOT/tools/jit/idevice-nexplay.patch"
command -v cargo >/dev/null || export PATH="$HOME/.cargo/bin:$PATH"
(cd "$IDEVICE" && rustup target add aarch64-apple-ios && \
  IPHONEOS_DEPLOYMENT_TARGET=17.4 cargo build --locked --release -p idevice-ffi --lib --target aarch64-apple-ios)
LIB="$IDEVICE/target/aarch64-apple-ios/release/libidevice_ffi.a"
test -s "$LIB"

git clone -q --depth 1 --branch "$VERSION" https://github.com/StikDebug/StikJIT.git "$DEST/src"
cp "$LIB" "$DEST/src/idevice/libidevice_ffi.a"
cp "$IDEVICE/ffi/idevice.h" "$DEST/src/idevice/idevice.h"
(cd "$DEST/src" && xcodegen generate && xcodebuild archive -quiet -project StikJIT.xcodeproj -scheme StikJIT \
  -destination 'generic/platform=iOS' -archivePath build/StikJIT-iOS \
  SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO)
xcodebuild -create-xcframework \
  -framework "$DEST/src/build/StikJIT-iOS.xcarchive/Products/Library/Frameworks/StikJIT.framework" \
  -output "$DEST/StikJIT.xcframework"
rm -rf "$DEST/src" "$IDEVICE"
readable || unqualify
readable || echo "::warning::This Xcode can't read the interface of the StikJIT it built itself."

if [ ! -d "$DEST/StikJIT.xcframework" ]; then
  echo "::error::No StikJIT.xcframework: built-in JIT can't be built."
  exit 1
fi
echo "StikJIT ready:"
ls "$DEST/StikJIT.xcframework"

if [ -d "$DEST/StikJIT.xcframework" ]; then echo "$STAMP" > "$DEST/.stamp"; fi
