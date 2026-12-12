#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP_ROOT="${CLIPMAN_TEMP_ROOT:-$HOME/Projects/Codex/Temp/clipman}"
SCRATCH="${CLIPMAN_MAC_BUILD_DIR:-$TEMP_ROOT/mac-dev-build}"
APP="${CLIPMAN_MAC_APP:-$TEMP_ROOT/mac-dev/ClipVault.app}"
LOG_DIR="$TEMP_ROOT/logs"
VERSION="$(zsh "$ROOT/Scripts/shared-version.sh" version)"
BUILD_VERSION="$(zsh "$ROOT/Scripts/shared-version.sh" build)"
BUILD_STAMP="$(zsh "$ROOT/Scripts/shared-version.sh" stamp)"

cleanup_build() {
  local exit_code=$?
  trap - EXIT
  if [[ -z "$SCRATCH" || "$SCRATCH" == "/" || "$SCRATCH" == "$HOME" || "$SCRATCH" == "$ROOT" ]]; then
    echo "Refusing to clean unsafe ClipVault build path: $SCRATCH" >&2
    exit 1
  fi
  rm -rf "$SCRATCH"
  exit "$exit_code"
}
trap cleanup_build EXIT
mkdir -p "$TEMP_ROOT" "$LOG_DIR"

swift build --package-path "$ROOT" --scratch-path "$SCRATCH"
swift run --package-path "$ROOT" --scratch-path "$SCRATCH" ClipmanCodecSmoke
swift run --package-path "$ROOT" --scratch-path "$SCRATCH" ClipmanSyncSmoke
swift run --package-path "$ROOT" --scratch-path "$SCRATCH" ClipmanFileHistorySmoke
BIN_DIR="$(swift build --package-path "$ROOT" --scratch-path "$SCRATCH" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ClipVault" "$APP/Contents/MacOS/ClipVault"
cp -R "$ROOT/Sources/Clipman/Resources/sounds" "$APP/Contents/Resources/sounds"
cp "$ROOT/../Manual.html" "$APP/Contents/Resources/Manual.html"
cp "$ROOT/../LICENSE.txt" "$APP/Contents/Resources/LICENSE.txt"
ICON="$ROOT/Sources/Clipman/Resources/ClipVault.icns"
if [[ ! -f "$ICON" ]]; then
  echo "ClipVault app icon is missing at $ICON." >&2
  exit 1
fi
cp "$ICON" "$APP/Contents/Resources/ClipVault.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>ClipVault</string>
  <key>CFBundleIconFile</key>
  <string>ClipVault</string>
  <key>CFBundleIdentifier</key>
  <string>app.clipvault.mac.dev</string>
  <key>CFBundleName</key>
  <string>ClipVault</string>
  <key>CFBundleDisplayName</key>
  <string>ClipVault</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_VERSION</string>
  <key>ClipmanBuildStampUtcMs</key>
  <string>$BUILD_STAMP</string>
  <key>NSNetworkVolumesUsageDescription</key>
  <string>ClipVault needs access to restore files you select from network shares and use your chosen history folder.</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >"$LOG_DIR/mac-dev-codesign.log" 2>&1 || true

if [[ "${1:-}" == "--restart" ]]; then
  pkill -f "$APP/Contents/MacOS/ClipVault|swift run.*Clipman" 2>/dev/null || true
  open -n "$APP" || (nohup "$APP/Contents/MacOS/ClipVault" >"$LOG_DIR/mac-dev.log" 2>&1 &)
fi

echo "$APP"
