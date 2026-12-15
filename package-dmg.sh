#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/update-config.sh

usage() {
  printf '用法：%s [--release | --local] [--no-build]\n' "$0"
  printf '默认构建正式发布包。--local 生成仅供本机测试的安装包。\n'
}

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

mode=release
build=true
for option in "$@"; do
  case "$option" in
    --release) mode=release ;;
    --local) mode=local ;;
    --no-build) build=false ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ "$mode" == release ]]; then
  identities="$(security find-identity -v -p codesigning |
    awk '/"Developer ID Application: / { print $2 }')"
  [[ -n "$identities" ]] || fail "找不到有效的 Developer ID Application 证书及私钥，无法生成正式发布包。"
  identity="${NIUMA_SIGN_IDENTITY:-}"
  if [[ -z "$identity" ]]; then
    [[ "$identities" != *$'\n'* ]] || fail "找到多个 Developer ID Application 证书，请用 NIUMA_SIGN_IDENTITY 指定证书的 SHA-1。"
    identity="$identities"
  fi
  if ! awk -v identity="$identity" '$0 == identity { found = 1 } END { exit !found }' <<< "$identities"; then
    fail "NIUMA_SIGN_IDENTITY 对应的 Developer ID Application 证书及私钥不可用。"
  fi
  notary_profile="${NIUMA_NOTARY_PROFILE:-}"
  [[ -n "$notary_profile" ]] || fail "请先用 notarytool store-credentials 创建钥匙串配置，再设置 NIUMA_NOTARY_PROFILE。"
fi

command -v python3 >/dev/null || fail "打包 Finder 背景需要 Python 3 和 pip。"

channel=preview
if [[ "$mode" == release ]]; then channel=stable; fi
if [[ "$build" == true ]]; then
  NIUMA_UPDATE_CHANNEL="$channel" ./build.sh
fi

app_name="牛马鼓励器"
app_file="$app_name.app"
source_app=".build/$app_file"
plist="$source_app/Contents/Info.plist"
[[ -f "$plist" ]] || fail "找不到构建产物，请先运行 ./build.sh。"
plutil -lint "$plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "安装包版本必须由三段数字组成。"
display_version="$(update_display_version "$plist" "$version")"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
architecture="$(update_architecture "$source_app/Contents/MacOS/$executable")"
feed="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist")"
[[ "$feed" == "$update_prefix/macos/$architecture/$channel/appcast.xml" ]] ||
  fail "此构建产物不属于 $channel 渠道，请移除 --no-build 重新打包。"
codesign --verify --deep --strict --all-architectures "$source_app"

output_dir="$PWD/dist"
mkdir -p "$output_dir"
stage="$(mktemp -d "$output_dir/.dmg.XXXXXXXX")"
mount_root=""
mounted=false
cleanup() {
  if [[ "$mounted" == true ]] && ! hdiutil detach "$mount_point" -quiet; then
    printf '请手动推出挂载点 %s，再清理 %s 和 %s。\n' "$mount_point" "$mount_root" "$stage" >&2
    return
  fi
  if [[ -n "$mount_root" ]]; then
    rm -rf "$mount_root"
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

unmount_image() {
  hdiutil detach "$mount_point" -quiet
  mounted=false
}

name="NiumaEncourager-$display_version-$architecture"
volume_name="$app_name"
if [[ "$mode" == local ]]; then
  name="$name-local"
  volume_name="$app_name 测试"
fi
image="$stage/$name.dmg"
payload="$stage/payload"
staged_app="$payload/$app_file"
mkdir -p "$payload"
ditto "$source_app" "$staged_app"
ln -s /Applications "$payload/Applications"
cp Assets/InstallerBackground.tiff "$payload/.background.tiff"

if [[ "$mode" == release ]]; then
  echo "==> Developer ID 签署应用"
  signing_flags=(--force --options runtime --timestamp --sign "$identity")
  framework="$staged_app/Contents/Frameworks/Sparkle.framework"
  helpers="$framework/Versions/Current"
  codesign "${signing_flags[@]}" "$helpers/XPCServices/Installer.xpc"
  codesign "${signing_flags[@]}" --preserve-metadata=entitlements "$helpers/XPCServices/Downloader.xpc"
  codesign "${signing_flags[@]}" "$helpers/Autoupdate"
  codesign "${signing_flags[@]}" "$helpers/Updater.app"
  codesign "${signing_flags[@]}" "$framework"
  codesign "${signing_flags[@]}" "$staged_app"
  codesign --verify --deep --strict --all-architectures "$staged_app"
fi

echo "==> 创建拖拽安装 DMG"
layout_tools="$PWD/.dmg-tools"
if [[ ! -d "$layout_tools/ds_store" || ! -d "$layout_tools/mac_alias" ]]; then
  python3 -m pip install --disable-pip-version-check --no-deps --only-binary=:all: \
    --target "$layout_tools" 'ds-store==1.3.1' 'mac-alias==2.2.2'
fi
writable_image="$stage/layout.dmg"
hdiutil create -fs 'HFS+' -format UDRW -volname "$volume_name" -srcfolder "$payload" "$writable_image" -quiet
# 在实际磁盘镜像上记录背景图的 Finder 别名，再转换为只读格式。
hdiutil attach -nobrowse -noautoopen -plist "$writable_image" > "$stage/layout-mount.plist"
mount_point="$(python3 -c '
import plistlib, sys
with open(sys.argv[1], "rb") as stream:
    entities = plistlib.load(stream)["system-entities"]
print(next(entity["mount-point"] for entity in entities if "mount-point" in entity))
' "$stage/layout-mount.plist")"
mounted=true
PYTHONPATH="$layout_tools" python3 Tools/dmg-layout.py "$mount_point" "$app_file"
unmount_image
hdiutil convert "$writable_image" -format UDZO -o "$image" -quiet

if [[ "$mode" == release ]]; then
  codesign --timestamp --sign "$identity" --identifier "$bundle_id.dmg" "$image"
  echo "==> 提交 Apple 公证并等待结果"
  result="$stage/notary-result.json"
  xcrun notarytool submit "$image" --keychain-profile "$notary_profile" --wait --output-format json > "$result"
  status="$(plutil -extract status raw -o - "$result")"
  submission_id="$(plutil -extract id raw -o - "$result")"
  if [[ "$status" != Accepted ]]; then
    printf 'Apple 公证状态 %s，提交编号 %s。\n' "$status" "$submission_id" >&2
    xcrun notarytool log "$submission_id" --keychain-profile "$notary_profile" >&2 || true
    fail "未生成正式发布包。"
  fi
  xcrun stapler staple "$image"
  xcrun stapler validate "$image"
  codesign --verify --strict "$image"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$image"
fi

echo "==> 验证镜像和安装内容"
hdiutil verify "$image" -quiet
mount_root="$(mktemp -d /tmp/niuma-dmg-mount.XXXXXXXX)"
mount_point="$mount_root/mounted"
mkdir "$mount_point"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_point" "$image"
mounted=true
[[ "$(readlink "$mount_point/Applications")" == /Applications ]] || fail "应用程序拖拽目标不正确。"
cmp Assets/InstallerBackground.tiff "$mount_point/.background.tiff"
[[ -s "$mount_point/.DS_Store" ]] || fail "找不到 Finder 布局。"
mounted_app="$mount_point/$app_file"
codesign --verify --deep --strict --all-architectures "$mounted_app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$mounted_app/Contents/Info.plist")" == "$version" ]] ||
  fail "镜像内的应用版本不正确。"
if [[ "$mode" == release ]]; then
  spctl --assess --type execute --verbose=2 "$mounted_app"
fi
unmount_image

mv -f "$image" "$output_dir/$name.dmg"
printf '==> macOS %s 安装包 %s\n' "$architecture" "$output_dir/$name.dmg"
if [[ "$mode" == local ]]; then
  printf '此包仅供本机测试。正式分发需要 Developer ID 签名和 Apple 公证。\n'
fi
