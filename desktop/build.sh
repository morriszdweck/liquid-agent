#!/bin/bash
# Builds the Liquid Agent Mac app into desktop/dist: Liquid Agent.app (Apple silicon and Intel in one),
# signed ad hoc, and the DMGs the website links to. Needs Xcode or its command line tools.
#   SWIFT_FLAGS="-D SELFTEST" OUT=/tmp/x EXTRA=selftest.swift  builds a test copy elsewhere
set -euo pipefail
cd "$(dirname "$0")"
NAME="Liquid Agent"
DMG=Liquid-Agent
OUT="${OUT:-dist}"
APP="$OUT/$NAME.app"
OBJ="$OUT/obj"
rm -rf "$APP" "$OBJ"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ"

for arch in arm64 x86_64; do
  # shellcheck disable=SC2086
  swiftc -Osize -swift-version 5 -target "$arch-apple-macos12.0" ${SWIFT_FLAGS:-} \
    -o "$OBJ/$NAME-$arch" main.swift ${EXTRA:-}
done
lipo -create -output "$APP/Contents/MacOS/$NAME" "$OBJ/$NAME-arm64" "$OBJ/$NAME-x86_64"
cp Info.plist "$APP/Contents/Info.plist"
cp setup.html "$APP/Contents/Resources/setup.html"

icons="$OBJ/icon.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" build/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) build/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$APP/Contents/Resources/icon.icns"
codesign --force --sign - "$APP"

[ -n "${NO_DMG:-}" ] && exit 0
# One app runs on both kinds of Mac; two names, so the links people already have keep working.
for arch in arm64 x64; do
  stage="$OBJ/dmg"
  rm -rf "$stage"
  mkdir -p "$stage"
  cp -R "$APP" "$stage/"
  ln -s /Applications "$stage/Applications"
  for try in 1 2 3; do # hdiutil sometimes finds the disk busy on build machines
    hdiutil create -volname "$NAME" -srcfolder "$stage" -ov -format UDZO "$OUT/$DMG-$arch.dmg" >/dev/null && break
    [ "$try" = 3 ] && exit 1
    sleep 5
  done
done
rm -rf "$OBJ"
ls -lh "$OUT"
