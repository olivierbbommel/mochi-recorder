#!/usr/bin/env bash
# Build Mochi.app: release binary, app bundle, stable code signature.
#
#   ./build.sh            -> build/Mochi.app
#   ./build.sh --install  -> also copies it to /Applications/Mochi.app (replaces old Mochi)
#
# The signature must stay the same across rebuilds: macOS ties the microphone and system audio
# permissions to it. Releases are signed with Developer ID (release.sh sets MOCHI_SIGN_IDENTITY)
# so anyone can open them; local builds default to the Apple Development identity.
set -euo pipefail
cd "$(dirname "$0")"

IDENTITY=${MOCHI_SIGN_IDENTITY:-"-"}
BUNDLE_ID=${MOCHI_BUNDLE_ID:-com.example.mochi}
VERSION=2.0.0
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo dev)
APP=build/Mochi.app

INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    *) echo "unknown option $arg"; exit 2 ;;
  esac
done

swift build -c release --product Mochi
BIN=$(swift build -c release --product Mochi --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Mochi" "$APP/Contents/MacOS/Mochi"
# SwiftPM resource bundles (FluidAudio) sit next to the binary.
for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s|<string>com.example.mochi</string>|<string>$BUNDLE_ID</string>|" \
    -e "s|__VERSION__|$VERSION|" -e "s|__BUILD__|$BUILD|" -e "s|__COMMIT__|$COMMIT|" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# What Settings > Set Up Mochi Sync puts on a new owner's Supabase project (ServerSetup.swift).
mkdir -p "$APP/Contents/Resources/supabase/functions"
cp -R supabase/migrations "$APP/Contents/Resources/supabase/"
for fn in mochi-api mochi-mcp; do
  mkdir -p "$APP/Contents/Resources/supabase/functions/$fn"
  cp "supabase/functions/$fn/index.ts" "$APP/Contents/Resources/supabase/functions/$fn/"
done
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Notarization (release.sh) needs a secure timestamp on Developer ID signatures.
TIMESTAMP=()
case "$IDENTITY" in "Developer ID"*) TIMESTAMP=(--timestamp) ;; esac
codesign --force --options runtime ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} --entitlements Resources/Mochi.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "built $APP ($BUNDLE_ID $VERSION build $BUILD)"

if [ "$INSTALL" = 1 ]; then
  rm -rf /Applications/Mochi.app
  cp -R "$APP" /Applications/Mochi.app
  echo "installed /Applications/Mochi.app"
fi
