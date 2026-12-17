#!/bin/sh
# Builds Dive.app into ~/Applications (build files in ~/.local/share/dive). Signs with "Dive Local Signing" when that identity exists,
# so macOS keeps Dive's permissions across rebuilds; otherwise signs ad hoc (permissions reset each build).
set -eu
cd "$(dirname "$0")/.."
OUT="$HOME/.local/share/dive"
APP="$HOME/Applications/Dive.app"
IDENTITY="Dive Local Signing"
BUNDLE_ID="${DIVE_BUNDLE_ID:-dev.dive.app}"  # macOS ties permissions to this id

swift build -c release --scratch-path "$OUT/build"
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
cp "$OUT/build/release/Dive" "$APP/Contents/MacOS/Dive"

if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP"
  echo "Signed with $IDENTITY: $APP"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  echo "Signed ad hoc (run scripts/make-signing-cert.sh once to keep permissions across rebuilds): $APP"
fi
codesign --verify "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated || true
