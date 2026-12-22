#!/bin/bash
# Installs or updates DynamicMac from its latest GitHub release:
#   curl -fsSL https://raw.githubusercontent.com/gaelp1986/DynamicMac/main/install.sh | bash
# It needs no password. It downloads the app, checks its signature, puts it in Applications and opens it.
set -euo pipefail

URL=https://github.com/gaelp1986/DynamicMac/releases/latest/download/DynamicMac.zip
# The certificate every release is signed with. A download signed by anyone else is refused.
CERTIFICATE=baeef23c4380d44fbf43ce7b5c496360e5148c82

fail() { echo "DynamicMac was not installed: $1" >&2; exit 1; }

# In a function, so a download of this script that breaks off halfway runs nothing.
main() {
    [ "$(uname)" = Darwin ] || fail "it only runs on a Mac."
    [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "it needs macOS 14 or later."

    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT
    echo "Downloading DynamicMac..."
    curl -fL --proto '=https' --progress-bar -o "$TMP/DynamicMac.zip" "$URL" || fail "the download didn't work."
    ditto -x -k "$TMP/DynamicMac.zip" "$TMP/new" || fail "the download is damaged."
    codesign --verify --deep --strict -R="identifier \"local.dynamicmac\" and certificate leaf = H\"$CERTIFICATE\"" \
        "$TMP/new/DynamicMac.app" 2>/dev/null || fail "the signature is wrong, so the app may have been tampered with."

    DEST=/Applications
    [ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; } # Without admin rights.
    # Copied in full first, so the old version stays if this goes wrong.
    rm -rf "$DEST/.DynamicMac.new"
    ditto "$TMP/new/DynamicMac.app" "$DEST/.DynamicMac.new" || fail "couldn't write to $DEST."
    pkill -U "$(id -u)" -x DynamicMac && sleep 1 || true
    rm -rf "$DEST/DynamicMac.app" 2>/dev/null \
        || fail "macOS didn't let Terminal replace the old version. Move $DEST/DynamicMac.app to the Trash and try again."
    mv "$DEST/.DynamicMac.new" "$DEST/DynamicMac.app"
    open "$DEST/DynamicMac.app"
    echo "Installed $DEST/DynamicMac.app. Look for the notch icon in the menu bar."
}

main
