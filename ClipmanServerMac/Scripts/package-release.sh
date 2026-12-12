#!/usr/bin/env zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SERVER_ROOT="$ROOT/ClipmanServerMac"
TEMP_ROOT="${CLIPMAN_TEMP_ROOT:-$HOME/Projects/Codex/Temp/clipman}"
DIST="${CLIPMAN_SERVER_MAC_DIST_DIR:-$TEMP_ROOT/server-mac-dist}"
APP="$DIST/ClipVault Server.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
VERSION="$(tr -d '[:space:]' < "$ROOT/ClipVaultServer/version.txt")"
BUILD_VERSION="$VERSION.0"
MINIMUM_MACOS="13.0"
TARGET_TRIPLE="$(uname -m)-apple-macosx$MINIMUM_MACOS"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "Invalid ClipVault Server version: $VERSION" >&2
  exit 1
fi

rm -rf "$DIST"
mkdir -p "$MACOS" "$RESOURCES"

swiftc \
  -target "$TARGET_TRIPLE" \
  -module-cache-path "$DIST/.module-cache" \
  -o "$MACOS/ClipVault Server" \
  "$SERVER_ROOT/Sources/ClipmanServer/main.swift" \
  "$SERVER_ROOT/Sources/ClipmanServer/ReleaseSignature.swift" \
  "$SERVER_ROOT/Sources/ClipmanServer/ServerAppReplacement.swift" \
  -framework AppKit
rm -rf "$DIST/.module-cache"

# A current SDK must not silently raise the minimum OS to the build host's OS.
BUILD_INFO="$(xcrun vtool -show-build "$MACOS/ClipVault Server")"
if ! awk -v minimum="$MINIMUM_MACOS" '$1 == "minos" { found = 1; if ($2 != minimum) exit 1 } END { if (!found) exit 1 }' <<< "$BUILD_INFO"; then
  echo "Server executable does not target macOS $MINIMUM_MACOS." >&2
  exit 1
fi

cp "${CLIPMAN_SERVER_SCRIPT:-$ROOT/ClipmanServerLinux/clipman_server.py}" "$RESOURCES/clipman_server.py"
if [[ -z "${CLIPMAN_WEB_ASSETS:-}" || ! -f "$CLIPMAN_WEB_ASSETS/client.wasm" ]]; then
  echo "Build browser assets first and set CLIPMAN_WEB_ASSETS to their folder." >&2
  exit 1
fi
cp -R "$CLIPMAN_WEB_ASSETS" "$RESOURCES/web"
cp "$ROOT/ClipVaultServer/Manual.html" "$RESOURCES/Manual.html"
cp "$ROOT/LICENSE.txt" "$RESOURCES/LICENSE.txt"
cp "$SERVER_ROOT/Resources/ClipVaultServer.icns" "$RESOURCES/ClipVaultServer.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>ClipVault Server</string>
  <key>CFBundleIconFile</key>
  <string>ClipVaultServer</string>
  <key>CFBundleIdentifier</key>
  <string>app.clipvault.server</string>
  <key>CFBundleName</key>
  <string>ClipVault Server</string>
  <key>CFBundleDisplayName</key>
  <string>ClipVault Server</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_VERSION</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MINIMUM_MACOS</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null

COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent "$APP" "$DIST/ClipmanServerMac-$VERSION.zip"
echo "Built $DIST/ClipmanServerMac-$VERSION.zip"
