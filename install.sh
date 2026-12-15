#!/usr/bin/env bash
# 编译、安装并启动应用。--no-build 使用已有构建产物。
set -euo pipefail
cd "$(dirname "$0")"

case "$#" in
  0) ./build.sh ;;
  1)
    if [[ "$1" != --no-build ]]; then
      printf '用法：%s [--no-build]\n' "$0" >&2
      exit 2
    fi
    ;;
  *) printf '用法：%s [--no-build]\n' "$0" >&2; exit 2 ;;
esac

SOURCE=".build/牛马鼓励器.app"
TARGET="/Applications/牛马鼓励器.app"
BUNDLE_ID="com.niuma.encourager"

codesign --verify --deep --strict "$SOURCE"
if [[ -e "$TARGET" ]] &&
   [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist")" != "$BUNDLE_ID" ]]; then
  printf '安装路径上的应用标识不匹配：%s\n' "$TARGET" >&2
  exit 1
fi

stage="$(mktemp -d /Applications/.niuma-update.XXXXXX)"
staged_app="$stage/牛马鼓励器.app"
previous_app="$stage/旧版.app"
cleanup() {
  if [[ -e "$previous_app" && ! -e "$TARGET" ]]; then
    if ! mv "$previous_app" "$TARGET"; then
      printf '旧版备份位于：%s\n' "$previous_app" >&2
      return
    fi
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
ditto "$SOURCE" "$staged_app"
codesign --verify --deep --strict "$staged_app"

swift - "$BUNDLE_ID" <<'SWIFT'
import AppKit

let apps = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[1])
for app in apps where !app.isTerminated {
    _ = app.terminate()
}
let deadline = Date().addingTimeInterval(10)
while apps.contains(where: { !$0.isTerminated }) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if apps.contains(where: { !$0.isTerminated }) {
    FileHandle.standardError.write(Data("旧版尚未退出。请处理应用的关闭提示后重试。\n".utf8))
    exit(1)
}
SWIFT

if [[ -e "$TARGET" ]]; then
  mv "$TARGET" "$previous_app"
fi
mv "$staged_app" "$TARGET"

if ! open "$TARGET"; then
  mv "$TARGET" "$staged_app"
  exit 1
fi

echo "==> 已安装并启动：$TARGET"
