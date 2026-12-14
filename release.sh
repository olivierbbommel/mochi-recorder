#!/usr/bin/env bash
# Publish a Mochi release that every Mac picks up (Updater.swift), the owner's and everyone else's:
#   ./release.sh "What changed, one line"   (SUPABASE_PAT=... also fills the old private feed)
#
# Signs Mochi.app with Developer ID, has Apple notarize it and staples the ticket, so anyone can
# download and open it without a warning. Publishes Mochi-<build>.zip, Mochi.zip (a stable
# download link) and latest.json as a public GitHub release on olivierbbommel/mochi-recorder
# (gh must be logged in as olivierbbommel). Also still uploads to the private Supabase "releases"
# bucket, for Macs on builds from before the public feed.
#
# Once per Mac, store the notary login in the Keychain (an app-specific password from
# account.apple.com, never written to a file):
#   xcrun notarytool store-credentials mochi-notary --apple-id <apple id> --team-id MH28FR6W5Y
set -euo pipefail
cd "$(dirname "$0")"
NOTES=${1:-"Bug fixes and improvements."}
REF=your-project-ref
REPO=olivierbbommel/mochi-recorder
[ -z "$(git status --porcelain)" ] || { echo "Commit first: releases are built from a clean tree." >&2; exit 1; }

IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*(MH28FR6W5Y)\)".*/\1/p' | head -1)
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate for team MH28FR6W5Y in the Keychain." >&2; exit 1; }
MOCHI_SIGN_IDENTITY="$IDENTITY" ./build.sh

# Smoke test: the signed app must still be running 10 s after launch (build 222 crashed at launch
# and was published). Uses a throwaway data folder, so sync and real calls are untouched.
SMOKE=$(mktemp -d)
open -n build/Mochi.app --env MOCHI_ROOT="$SMOKE"
sleep 10
PID=$(pgrep -f "$(pwd)/build/Mochi.app/Contents/MacOS/Mochi" | head -1 || true)
[ -n "$PID" ] || { echo "Smoke test failed: the app is not running 10 s after launch. Not released." >&2; exit 1; }
kill "$PID"; rm -rf "$SMOKE"

BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" build/Mochi.app/Contents/Info.plist)
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" build/Mochi.app/Contents/Info.plist)
ZIP=build/Mochi-$BUILD.zip

# Notarize, staple the ticket into the app, then zip the stapled app.
rm -f "$ZIP"
ditto -c -k --keepParent build/Mochi.app "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile mochi-notary --wait
xcrun stapler staple build/Mochi.app
spctl --assess --type execute build/Mochi.app
rm -f "$ZIP"
ditto -c -k --keepParent build/Mochi.app "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
cp "$ZIP" build/Mochi.zip

TAG=build-$BUILD
URL=https://github.com/$REPO/releases/download/$TAG/Mochi-$BUILD.zip
python3 - "$VERSION" "$BUILD" "$SHA" "$NOTES" "$URL" > build/latest.json <<'PY'
import json, sys
version, build, sha, notes, url = sys.argv[1:]
print(json.dumps({"version": version, "build": int(build), "sha256": sha, "notes": notes, "url": url,
                  "path": f"mochi/Mochi-{build}.zip"}))
PY
gh release create "$TAG" --repo "$REPO" --title "Mochi $VERSION (build $BUILD)" --notes "$NOTES" --latest \
  "$ZIP" build/Mochi.zip build/latest.json

# The old private feed, only for Macs still on build 276 or older (none of the owner's since 9 Dec).
# Skipped without a SUPABASE_PAT that can reach the project.
if [ -z "${SUPABASE_PAT:-}" ]; then
  echo "released Mochi $VERSION build $BUILD: https://github.com/$REPO/releases/latest/download/Mochi.zip (old private feed skipped)"
  exit 0
fi
KEY=$(curl -s -H "Authorization: Bearer $SUPABASE_PAT" "https://api.supabase.com/v1/projects/$REF/api-keys?reveal=true" \
  | python3 -c "import json,sys; print(next(k['api_key'] for k in json.load(sys.stdin) if k['name']=='service_role'))")
STORAGE=https://$REF.supabase.co/storage/v1
upload() {  # upload <local file> <path in bucket> <content type>
  curl -sf -X POST "$STORAGE/object/releases/$2" -H "Authorization: Bearer $KEY" -H "x-upsert: true" \
    -H "Content-Type: $3" --data-binary "@$1" >/dev/null
}
upload "$ZIP" "mochi/Mochi-$BUILD.zip" application/zip
upload build/latest.json mochi/latest.json application/json
echo "released Mochi $VERSION build $BUILD: https://github.com/$REPO/releases/latest/download/Mochi.zip"
