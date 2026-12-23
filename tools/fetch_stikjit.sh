#!/bin/bash
# 6.3.0: puts StikJIT.xcframework into vendor/StikJIT for NexPlay's JIT helper extension.
# StikJIT, https://github.com/StikDebug/StikJIT (MPL-2.0), bundles idevice by Jackson Coxson (MIT).
# The release in tools/jit/stikjit.version is used when this Xcode can read its Swift interface;
# otherwise the same tag is built from source with this Xcode. CI only: vendor/ is never committed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d ' \n\r' < "$ROOT/tools/jit/stikjit.version")"
DEST="$ROOT/vendor/StikJIT"
# 8.7.7: read the whole output first; `xcodebuild -version | head -1` crashes xcodebuild 26.6 with a broken pipe.
XCODE_VERSION_TEXT="$(xcodebuild -version)"
STAMP="$VERSION / interface 2 / ${XCODE_VERSION_TEXT%%$'\n'*}"
# 7.13.2: the workflow caches vendor/StikJIT; reuse it when it was made for this version and this Xcode.
if [ -d "$DEST/StikJIT.xcframework" ] && [ "$(cat "$DEST/.stamp" 2>/dev/null)" = "$STAMP" ]; then
  echo "StikJIT $STAMP from the cache"
  exit 0
fi
rm -rf "$DEST"
mkdir -p "$DEST"
echo "StikJIT $STAMP"

if curl -fsSL -o "$DEST/StikJIT.xcframework.zip" \
    "https://github.com/StikDebug/StikJIT/releases/download/$VERSION/StikJIT.xcframework.zip"; then
  (cd "$DEST" && unzip -q StikJIT.xcframework.zip && rm -f StikJIT.xcframework.zip)
else
  echo "::warning::Couldn't download the StikJIT $VERSION release."
fi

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

OK=0
if [ -d "$FW" ]; then
  # The release as it is, else with plain names.
  if readable; then OK=1; else unqualify; if readable; then OK=1; fi; fi
fi

if [ "$OK" != "1" ]; then
  echo "::warning::The StikJIT release doesn't fit this Xcode; building StikJIT $VERSION from source."
  rm -rf "$DEST/StikJIT.xcframework" "$DEST/src"
  git clone --depth 1 --branch "$VERSION" https://github.com/StikDebug/StikJIT.git "$DEST/src"
  (cd "$DEST/src" && xcodegen generate && xcodebuild archive -project StikJIT.xcodeproj -scheme StikJIT \
    -destination 'generic/platform=iOS' -archivePath build/StikJIT-iOS \
    SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO)
  xcodebuild -create-xcframework \
    -framework "$DEST/src/build/StikJIT-iOS.xcarchive/Products/Library/Frameworks/StikJIT.framework" \
    -output "$DEST/StikJIT.xcframework"
  rm -rf "$DEST/src"
  readable || unqualify
  readable || echo "::warning::This Xcode can't read the interface of the StikJIT it built itself."
fi

if [ ! -d "$DEST/StikJIT.xcframework" ]; then
  echo "::error::No StikJIT.xcframework: built-in JIT can't be built."
  exit 1
fi
echo "StikJIT ready:"
ls "$DEST/StikJIT.xcframework"

if [ -d "$DEST/StikJIT.xcframework" ]; then echo "$STAMP" > "$DEST/.stamp"; fi
