#!/bin/bash
# 打包 NewMacImageSearchApp.app（SPM release 二进制 → 标准 .app bundle）
set -e
cd "$(dirname "$0")/mac_new"

APP_NAME="NewMacImageSearchApp"
APP_DISPLAY="图片索引"
BIN=".build/arm64-apple-macosx/release/$APP_NAME"
DIST="dist"
APP_DIR="$DIST/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"

if [ ! -f "$BIN" ]; then
    echo "❌ 缺少 release 二进制，先执行: swift build -c release"
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN" "$CONTENTS/MacOS/$APP_NAME"
# 资源文件（与 Package.swift 声明一致）
cp Sources/NewMacImageSearchApp/Resources/yupoo_batch_download.py   "$CONTENTS/Resources/" 2>/dev/null || true
cp Sources/NewMacImageSearchApp/Resources/yupoo_cascade_download.py "$CONTENTS/Resources/" 2>/dev/null || true
cp Sources/NewMacImageSearchApp/Resources/_batch10_clean.txt        "$CONTENTS/Resources/" 2>/dev/null || true
cp Sources/NewMacImageSearchApp/Resources/yupoo_albums.json         "$CONTENTS/Resources/" 2>/dev/null || true

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>      <string>$APP_DISPLAY</string>
    <key>CFBundleIdentifier</key>       <string>com.ootd.imagesearchmac</string>
    <key>CFBundleExecutable</key>       <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>      <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleShortVersionString</key>    <string>3.5.0</string>
    <key>CFBundleVersion</key>              <string>350</string>
    <key>LSMinimumSystemVersion</key>    <string>13.0</string>
    <key>NSHighResolutionCapable</key>   <true/>
    <key>NSPrincipalClass</key>          <string>NSApplication</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.photography</string>
    <key>NSHumanReadableCopyright</key>  <string></string>
</dict>
</plist>
PLIST

# ad-hoc 签名（本机运行无需开发者证书）
codesign --force --deep --sign - "$APP_DIR" 2>/dev/null && echo "✅ 已签名 (ad-hoc)" || echo "⚠️ 签名跳过（可能需在正常终端执行）"

echo "✅ 打包完成: $APP_DIR"
du -sh "$APP_DIR"
