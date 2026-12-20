#!/bin/bash
# Builds build/DynamicMac.app. Pass --run to (re)launch it afterwards.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/DynamicMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/DynamicMac "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"

# A real certificate keeps macOS permissions across rebuilds; "-" is ad-hoc.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
# The hardened runtime stops other code from being loaded into the app and using its permissions.
codesign --force --options runtime --entitlements DynamicMac.entitlements --sign "${IDENTITY:--}" "$APP"
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--run" ]]; then
    pkill -x DynamicMac || true
    sleep 0.5
    open "$APP"
fi
