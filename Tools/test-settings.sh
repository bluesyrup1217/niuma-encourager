#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
sparkle_dir="$(Tools/fetch-sparkle.sh)"
test_bin="$(mktemp -t niuma-settings-tests.XXXXXX)"
trap 'rm "$test_bin"' EXIT
app_sources=()
for source in Sources/*.swift; do
  if [ "$source" != "Sources/main.swift" ]; then
    app_sources+=("$source")
  fi
done
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 -o "$test_bin" \
  -F "$sparkle_dir" -Xlinker -rpath -Xlinker "$sparkle_dir" \
  "${app_sources[@]}" Tests/SettingsTests.swift
TZ=Asia/Shanghai "$test_bin"
