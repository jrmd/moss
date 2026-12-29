#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$ROOT/moss}"
ICON="$ROOT/design/icon/moss.icns"
NERD_FONT="$ROOT/design/fonts/SymbolsNerdFont-Regular.ttf"
NERD_LICENSE="$ROOT/design/fonts/SymbolsNerdFont-LICENSE"
APP="$ROOT/build/Moss.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

if [[ ! -f "$BIN" ]]; then
  echo "error: binary not found: $BIN" >&2
  exit 1
fi
if [[ ! -f "$ICON" ]]; then
  echo "error: icon not found: $ICON" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

cp "$BIN" "$MACOS/moss"
chmod +x "$MACOS/moss"
cp "$ICON" "$RESOURCES/moss.icns"
if [[ -f "$NERD_FONT" ]]; then
  cp "$NERD_FONT" "$RESOURCES/SymbolsNerdFont-Regular.ttf"
fi
if [[ -f "$NERD_LICENSE" ]]; then
  cp "$NERD_LICENSE" "$RESOURCES/SymbolsNerdFont-LICENSE"
fi
if [[ -d "$ROOT/design/icons" ]]; then
  rm -rf "$RESOURCES/icons"
  mkdir -p "$RESOURCES/icons"
  cp "$ROOT/design/icons/"*.svg "$RESOURCES/icons/"
fi

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Moss</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>blood</string>
      </array>
      <key>CFBundleTypeIconFile</key>
      <string>moss</string>
      <key>CFBundleTypeName</key>
      <string>Blood Source File</string>
      <key>CFBundleTypeRole</key>
      <string>Editor</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
    </dict>
  </array>
  <key>CFBundleExecutable</key>
  <string>moss</string>
  <key>CFBundleIconFile</key>
  <string>moss</string>
  <key>CFBundleIdentifier</key>
  <string>dev.moss.editor</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Moss</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "$CONTENTS/Info.plist"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP"
fi

touch "$APP"
echo "Bundled $APP"
