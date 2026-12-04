#!/usr/bin/env bash
# Build native SwiftUI + Menu Bar ~/Applications/Colab Studio.app (v3.2)
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ -f "$HERE/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$HERE/.env"
  set +a
fi

APP_DIR="$HOME/Applications"
APP_PATH="$APP_DIR/Colab Studio.app"
CONTENTS="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
PLIST="$CONTENTS/Info.plist"
BUILD_TMP="$HERE/_tmp/colab-studio-build"
SRC_DIR="$HERE/macos/Sources"
APP_BUNDLE_ID="${APP_BUNDLE_ID:-com.colabstudio.app}"
BASE_URL="${COLAB_STUDIO_BASE_URL:-https://llm.example.com}"
VPS_LABEL="${VPS_LABEL:-vps-controller}"

cleanup() {
  rm -rf "$BUILD_TMP"
}
trap cleanup EXIT

# Quit running instance cleanly before replacing bundle
pkill -f "Colab Studio.app/Contents/MacOS/" 2>/dev/null || true
sleep 0.4

rm -rf "$BUILD_TMP" "$APP_PATH"
mkdir -p "$BUILD_TMP" "$MACOS_DIR" "$RES_DIR"

echo "Generating AppIcon.icns..."
swift "$SRC_DIR/gen_icon.swift" "$BUILD_TMP/AppIcon.iconset"
iconutil -c icns "$BUILD_TMP/AppIcon.iconset" -o "$RES_DIR/AppIcon.icns"

echo "Compiling Colab Studio (arm64 SwiftUI)..."
swiftc -O \
  -target arm64-apple-macosx14.0 \
  -framework SwiftUI -framework AppKit -framework Combine -framework UserNotifications \
  "$SRC_DIR/Models.swift" \
  "$SRC_DIR/AppState.swift" \
  "$SRC_DIR/StudioView.swift" \
  "$SRC_DIR/AccountsView.swift" \
  "$SRC_DIR/DashboardView.swift" \
  "$SRC_DIR/LogsView.swift" \
  "$SRC_DIR/ToolsView.swift" \
  "$SRC_DIR/AppDelegate.swift" \
  "$SRC_DIR/main.swift" \
  -o "$MACOS_DIR/Colab Studio"

cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>Colab Studio</string>
  <key>CFBundleExecutable</key>
  <string>Colab Studio</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$APP_BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Colab Studio</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>3.2.0</string>
  <key>CFBundleVersion</key>
  <string>320</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>用于调用工作区内的 Colab Studio 启停、模型热切换与状态查询脚本</string>
  <key>ColabHelperPath</key>
  <string>$HERE/scripts/colab-app-helper.sh</string>
  <key>ColabBaseURL</key>
  <string>$BASE_URL</string>
  <key>ColabVpsLabel</key>
  <string>$VPS_LABEL</string>
</dict>
</plist>
PLIST_EOF

chmod +x "$MACOS_DIR/Colab Studio" "$HERE/scripts/colab-app-helper.sh" "$HERE/scripts/ssh-vps.sh"

codesign --force --deep --sign - "$APP_PATH"
codesign -v --deep --strict "$APP_PATH"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_PATH" 2>/dev/null || true

echo "BUILT: $APP_PATH"
