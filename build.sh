#!/bin/bash
set -e
cd "$(dirname "$0")"

APP_NAME="安卓模拟启动器"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

echo "[1/5] 编译 Swift 源码…"
swiftc -swift-version 5 -O -target arm64-apple-macos13.0 \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -framework SwiftUI -framework AppKit \
  Sources/FlyNiuEmu/*.swift -o "$APP_DIR/Contents/MacOS/AndroidEmuLauncher"

echo "[2/5] 拷贝图标…"
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"

echo "[3/5] 生成 Info.plist…"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>安卓模拟启动器</string>
    <key>CFBundleDisplayName</key><string>安卓模拟启动器</string>
    <key>CFBundleIdentifier</key><string>com.hongfu.androidemulauncher</string>
    <key>CFBundleVersion</key><string>2.0</string>
    <key>CFBundleShortVersionString</key><string>2.0</string>
    <key>CFBundleExecutable</key><string>AndroidEmuLauncher</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHumanReadableCopyright</key><string>本地安卓模拟器管理工具</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Android Package</string>
            <key>CFBundleTypeExtensions</key><array><string>apk</string><string>apks</string><string>xapk</string></array>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "[4/5] 签名…"
xattr -cr "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - --identifier com.hongfu.androidemulauncher "$APP_DIR" 2>&1

echo "[5/5] 校验…"
codesign --verify --deep --strict "$APP_DIR" && echo "  签名 OK"
echo "完成: $APP_DIR"
