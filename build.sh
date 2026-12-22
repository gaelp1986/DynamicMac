#!/bin/bash
# Builds build/DynamicMac.app. Pass --run to (re)launch it afterwards, or --install to copy it to /Applications and launch it there.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release & # Both at once when release.sh asks for Intel too.
if [ -n "${UNIVERSAL:-}" ]; then
    swift build -c release --triple x86_64-apple-macosx14.0 --scratch-path .build/x86
fi
wait $!
APP=build/DynamicMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
if [ -n "${UNIVERSAL:-}" ]; then
    lipo -create .build/release/DynamicMac .build/x86/release/DynamicMac -output "$APP/Contents/MacOS/DynamicMac"
else
    cp .build/release/DynamicMac "$APP/Contents/MacOS/"
fi
cp Info.plist "$APP/Contents/"
strip -S -x "$APP/Contents/MacOS/DynamicMac" # Debug symbols, which also hold the paths of the Mac it was built on.
mkdir -p "$APP/Contents/Resources"
cp Helper/claude-hook.sh Resources/AppIcon.icns "$APP/Contents/Resources/"
# The Now Playing helper runs inside Apple's perl, so it is a plain library rather than part of the Swift target.
# arm64 and x86_64 cover both slices /usr/bin/perl can run as.
clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
    -framework Foundation Helper/NowPlaying.m -o "$APP/Contents/Frameworks/DynamicMacNowPlaying.dylib"

# A real certificate keeps macOS permissions across rebuilds; "-" is ad-hoc.
# release.sh passes its own certificate and the keychain it is in.
IDENTITY=${IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
SIGN=(codesign --force --sign "${IDENTITY:--}" ${KEYCHAIN:+--keychain "$KEYCHAIN"})
# The hardened runtime stops other code from being loaded into the app. perl, which hosts the
# Now Playing helper, has no such check, so the app verifies its own signature before starting it.
"${SIGN[@]}" "$APP/Contents/Frameworks/DynamicMacNowPlaying.dylib"
"${SIGN[@]}" --options runtime --entitlements DynamicMac.entitlements "$APP"
echo "Built $PWD/$APP"

case "${1:-}" in
--run)
    pkill -x DynamicMac || true
    sleep 0.5
    open "$APP"
    ;;
--install)
    # Apps in /Applications are protected from changes by other apps.
    pkill -x DynamicMac || true
    sleep 0.5
    rm -rf /Applications/DynamicMac.app
    ditto "$APP" /Applications/DynamicMac.app
    open /Applications/DynamicMac.app
    echo "Installed /Applications/DynamicMac.app"
    ;;
esac
