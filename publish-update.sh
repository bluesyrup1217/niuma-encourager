#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf '用法：%s <安装包.dmg>\n' "$0"
    printf '%s\n' '用 ./package-dmg.sh --local 打包预览版，用 ./package-dmg.sh --release 打包正式版。' \
        '发布依据包内的架构和渠道。每次发布前请在 build.sh 中递增 VERSION。' \
        '发布需要本机钥匙串的渠道签名密钥和服务器 SSH 密钥。'
}

fail() { printf '%s\n' "$*" >&2; exit 1; }

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
if [[ "$#" != 1 ]]; then usage >&2; exit 2; fi
[[ -f "$1" && "$1" == *.dmg ]] || fail "请选择已打包的 DMG 文件。"
input="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"

cd "$(dirname "$0")"
source Tools/update-config.sh
stage="$(mktemp -d "${TMPDIR:-/tmp}/niuma-publish.XXXXXXXX")"
mount_point="$stage/mounted"
mkdir "$mount_point" "$stage/release"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]] && ! hdiutil detach "$mount_point" -quiet; then
        printf '请推出挂载点 %s 后清理 %s。\n' "$mount_point" "$stage" >&2
        return
    fi
    rm -r "$stage"
}
trap cleanup EXIT

hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_point" "$input" -quiet
mounted=true
app="$mount_point/牛马鼓励器.app"
plist="$app/Contents/Info.plist"
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ -f "$plist" && "$(plist_value CFBundleIdentifier)" == com.niuma.encourager &&
    "$(plist_value CFBundleExecutable)" == NiumaEncourager ]] || fail "安装包里的应用标识不匹配。"
version="$(plist_value CFBundleVersion)"
version_component='(0|[1-9][0-9]*)'
[[ "$version" =~ ^$version_component\.$version_component\.$version_component$ &&
    "$(plist_value CFBundleShortVersionString)" == "$version" ]] || fail "发布版本必须是三段递增的数字。"
display_version="$(update_display_version "$plist" "$version")"
architecture="$(update_architecture "$app/Contents/MacOS/NiumaEncourager")"
feed="$(plist_value SUFeedURL)"
case "$feed" in
    "$update_prefix/macos/$architecture/preview/appcast.xml") channel=preview ;;
    "$update_prefix/macos/$architecture/stable/appcast.xml") channel=stable ;;
    *) fail "安装包里的更新地址与架构不匹配。" ;;
esac
account="com.niuma.encourager.$channel"
public_key="$(update_public_key "$channel")"
[[ "$(plist_value SUPublicEDKey)" == "$public_key" && "$(plist_value SURequireSignedFeed)" == true &&
    "$(plist_value SUVerifyUpdateBeforeExtraction)" == true ]] || fail "安装包里的更新签名配置不匹配。"

codesign --verify --deep --strict --all-architectures "$app"
if [[ "$channel" == stable ]]; then
    codesign -dv --verbose=2 "$app" 2>&1 | awk '/^Authority=Developer ID Application:/ { valid = 1 } END { exit !valid }' ||
        fail "正式版需要 Developer ID Application 签名。"
    xcrun stapler validate "$input"
    codesign --verify --strict "$input"
    spctl --assess --type open --context context:primary-signature "$input"
    spctl --assess --type execute "$app"
fi
hdiutil detach "$mount_point" -quiet
mounted=false

sparkle_dir="$(Tools/fetch-sparkle.sh)"
[[ "$("$sparkle_dir/bin/generate_keys" --account "$account" -p)" == "$public_key" ]] ||
    fail "钥匙串中的 $channel 渠道签名密钥与应用不匹配。"
archive="NiumaEncourager-$display_version-$architecture.dmg"
cp "$input" "$stage/release/$archive"
"$sparkle_dir/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "${feed%/*}/" "$stage/release"
if [[ "$display_version" != "$version" ]]; then
    python3 - "$stage/release/appcast.xml" "$display_version" <<'PY'
import sys
import xml.etree.ElementTree as ET

path, version = sys.argv[1:]
namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", namespace)
feed = ET.parse(path)
title = feed.find("./channel/item/title")
display = feed.find(f"./channel/item/{{{namespace}}}shortVersionString")
if title is None or display is None:
    raise SystemExit("更新清单缺少版本标题或显示版本。")
title.text = version
display.text = version
feed.write(path, encoding="utf-8", xml_declaration=True)
PY
    "$sparkle_dir/bin/sign_update" --account "$account" "$stage/release/appcast.xml"
fi
"$sparkle_dir/bin/sign_update" --account "$account" --verify "$stage/release/appcast.xml"

receiver="$(python3 -c 'import shlex, sys; print(shlex.quote(sys.stdin.read()))' < Tools/receive-update.py)"
COPYFILE_DISABLE=1 tar --format ustar -cf - -C "$stage/release" "$archive" appcast.xml |
    ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes \
        -o ServerAliveInterval=10 -o ServerAliveCountMax=3 "root@$update_host" \
        "python3 -c $receiver $architecture $channel $version --display-version $display_version"
printf '更新地址 %s\n' "$feed"
