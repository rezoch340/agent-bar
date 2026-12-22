#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "1/4 Building Release binary..."
swift build -c release

BIN="$ROOT/.build/release/AgentBar"
APP="$ROOT/build/AgentBar.app"
ICON_WORK="$(mktemp -d "${TMPDIR:?}/agent-bar.XXXXXXXX")"
trap 'rm -rf "$ICON_WORK"' EXIT
ICONSET="$ICON_WORK/AgentBar.iconset"
APP_ID="org.agentbar.agent-bar"
ICNS="$APP/Contents/Resources/AgentBar.icns"

echo "2/4 Generating macOS .icns app icon..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swift "$ROOT/scripts/generate-icon.swift" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$ICNS"

echo "3/4 Assembling AgentBar.app bundle..."
cp "$BIN" "$APP/Contents/MacOS/AgentBar"
if [[ -d "$ROOT/.build/release/AgentBar_AgentBarCore.bundle" ]]; then
  cp -R "$ROOT/.build/release/AgentBar_AgentBarCore.bundle" "$APP/Contents/Resources/"
fi
if [[ -d "$ROOT/Sources/AgentBarCore/Resources/Icons" ]]; then
  cp -R "$ROOT/Sources/AgentBarCore/Resources/Icons" "$APP/Contents/Resources/Icons"
fi
cat >"$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Agent Bar</string>
  <key>CFBundleExecutable</key>
  <string>AgentBar</string>
  <key>CFBundleIconFile</key>
  <string>AgentBar</string>
  <key>CFBundleIdentifier</key>
  <string>$APP_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Agent Bar</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "4/4 Installing to /Applications/AgentBar.app..."
PLIST="$HOME/Library/LaunchAgents/$APP_ID.plist"
PREVIOUS_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' /Applications/AgentBar.app/Contents/Info.plist 2>/dev/null || true)"
HAD_LA=0
# 仅迁移指向同一安装位置的旧版登录项。
if [[ "$PREVIOUS_ID" != "$APP_ID" && "$PREVIOUS_ID" =~ ^[A-Za-z0-9.-]+\.agent-bar$ ]]; then
  PREVIOUS_PLIST="$HOME/Library/LaunchAgents/$PREVIOUS_ID.plist"
  if [[ -f "$PREVIOUS_PLIST" && "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$PREVIOUS_PLIST" 2>/dev/null || true)" == "/Applications/AgentBar.app/Contents/MacOS/AgentBar" ]]; then
    launchctl unload "$PREVIOUS_PLIST" 2>/dev/null || true
    rm -f "$PREVIOUS_PLIST"
    HAD_LA=1
  fi
fi
if [[ -f "$PLIST" ]]; then
  HAD_LA=1
  launchctl unload "$PLIST" 2>/dev/null || true
fi
pkill -x AgentBar 2>/dev/null || true
sleep 0.4
rm -rf "/Applications/AgentBar.app"
cp -R "$APP" "/Applications/AgentBar.app"
if [[ "$HAD_LA" == "1" ]]; then
  cat >"$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$APP_ID</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/AgentBar.app/Contents/MacOS/AgentBar</string>
  </array>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
PLISTEOF
  launchctl load -w "$PLIST" 2>/dev/null || true
fi

echo "Done! Installed /Applications/AgentBar.app"
