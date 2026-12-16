#!/usr/bin/env bash
# 一键构建「牛马鼓励器.app」
# 用法：./build.sh            只编译 arm64（本机最快）
#       UNIVERSAL=1 ./build.sh 同时编译 Intel + Apple Silicon
set -euo pipefail
cd "$(dirname "$0")"
source Tools/update-config.sh

APP_NAME="牛马鼓励器"
EXEC_NAME="NiumaEncourager"
BUNDLE_ID="com.niuma.encourager"
VERSION="3.3.10"
DISPLAY_VERSION="$VERSION"
MIN_MACOS="14.0"

BUILD_DIR=".build"
APP="$BUILD_DIR/$APP_NAME.app"
update_channel="${NIUMA_UPDATE_CHANNEL:-preview}"
public_key="$(update_public_key "$update_channel")"
sparkle_dir="$(Tools/fetch-sparkle.sh)"

echo "==> 清理"
rm -rf "$BUILD_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

SOURCES=(Sources/*.swift)
SWIFT_FLAGS=(-O -swift-version 5 -suppress-warnings -F "$sparkle_dir"
             -Xlinker -rpath -Xlinker @executable_path/../Frameworks)

build_arch() {
  local arch="$1"
  local out="$BUILD_DIR/niuma-$arch"
  echo "==> 编译 $arch" >&2
  swiftc "${SWIFT_FLAGS[@]}" -target "$arch-apple-macos$MIN_MACOS" \
    -o "$out" "${SOURCES[@]}"
  echo "$out"
}

ARM_BIN=$(build_arch arm64)

if [ "${UNIVERSAL:-0}" = "1" ]; then
  X86_BIN=$(build_arch x86_64)
  lipo -create "$ARM_BIN" "$X86_BIN" -output "$APP/Contents/MacOS/$EXEC_NAME"
else
  cp "$ARM_BIN" "$APP/Contents/MacOS/$EXEC_NAME"
fi
architecture="$(update_architecture "$APP/Contents/MacOS/$EXEC_NAME")"

echo "==> 生成图标"
if [ ! -f "$BUILD_DIR/AppIcon.icns" ]; then
  mkdir -p "$BUILD_DIR/AppIcon.iconset"
  for spec in "16:16x16" "32:16x16@2x" "32:32x32" "64:32x32@2x" "128:128x128" \
              "256:128x128@2x" "256:256x256" "512:256x256@2x" "512:512x512" "1024:512x512@2x"; do
    px="${spec%%:*}"; name="${spec##*:}"
    sips -z "$px" "$px" Assets/AppIcon.png --out "$BUILD_DIR/AppIcon.iconset/icon_$name.png" >/dev/null
  done
  iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"
fi

echo "==> 写入 Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$EXEC_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>NiumaDisplayVersion</key><string>$DISPLAY_VERSION</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>仅供娱乐，不构成任何劳动报酬依据。</string>
    <key>SUFeedURL</key><string>$update_prefix/macos/$architecture/$update_channel/appcast.xml</string>
    <key>SUPublicEDKey</key><string>$public_key</string>
    <key>SUDefaultsDomain</key><string>$BUNDLE_ID.updates.$update_channel</string>
    <key>SURequireSignedFeed</key><true/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUAutomaticallyUpdate</key><false/>
</dict>
</plist>
PLIST

cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp Assets/DefaultAvatar.jpg "$APP/Contents/Resources/DefaultAvatar.jpg"
cp Assets/OpenAIBlossom.svg "$APP/Contents/Resources/OpenAIBlossom.svg"
cp "$sparkle_dir/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
ditto "$sparkle_dir/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 签名（ad-hoc）"
codesign --force --sign - "$APP"
codesign --verify --deep --strict --all-architectures "$APP"

echo "==> 完成：$APP"
du -sh "$APP" | awk '{print "    体积：" $1}'
