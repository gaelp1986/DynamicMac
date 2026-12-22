#!/bin/bash
# Packages build/release/DynamicMac.zip for a GitHub release, for Apple silicon and Intel. It publishes nothing.
# The version comes from Info.plist. The signing certificate lives outside the project and must never be shared.
set -euo pipefail
cd "$(dirname "$0")"

KEYS="${DYNAMICMAC_SIGNING:-$HOME/Library/Application Support/DynamicMac Release Signing}"
[ -f "$KEYS/signing.keychain-db" ] || { echo "No signing certificate in $KEYS" >&2; exit 1; }
CERTIFICATE=$(/usr/bin/openssl x509 -in "$KEYS/certificate.pem" -outform der | shasum | cut -d' ' -f1)
grep -q "^CERTIFICATE=$CERTIFICATE$" install.sh || { echo "install.sh expects another certificate" >&2; exit 1; }

security unlock-keychain -p "$(cat "$KEYS/keychain-password")" "$KEYS/signing.keychain-db"
trap 'security lock-keychain "$KEYS/signing.keychain-db"' EXIT
UNIVERSAL=1 IDENTITY=$(echo "$CERTIFICATE" | tr a-f A-F) KEYCHAIN="$KEYS/signing.keychain-db" ./build.sh

APP=build/DynamicMac.app
codesign --verify --deep --strict -R="identifier \"local.dynamicmac\" and certificate leaf = H\"$CERTIFICATE\"" "$APP"
if grep -rqaF "$HOME" "$APP"; then echo "The app contains a path from this Mac" >&2; exit 1; fi

OUT=build/release
rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" "$OUT/DynamicMac.zip"
(cd "$OUT" && shasum -a 256 DynamicMac.zip > DynamicMac.zip.sha256)
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
echo "Packaged version $VERSION: $PWD/$OUT/DynamicMac.zip"
echo "To publish: gh release create v$VERSION $OUT/DynamicMac.zip $OUT/DynamicMac.zip.sha256 --title \"DynamicMac $VERSION\" --notes-file <file>"
