#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_bin="$(mktemp -t niuma-update-push-tests.XXXXXX)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/niuma-push-test.XXXXXX")"
server_pid=""
cleanup() {
    if [[ -n "$server_pid" ]]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -f "$test_bin"
    rm -rf "$stage"
}
trap cleanup EXIT

swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 -o "$test_bin" \
  Sources/UpdatePushClient.swift Tests/UpdatePushTests.swift

mkdir -p "$stage/macos/arm64/preview"
appcast="$stage/macos/arm64/preview/appcast.xml"
cat > "$appcast" <<'XML'
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>牛马鼓励器</title>
    <item>
      <title>3.3.7</title>
      <sparkle:version>3.3.7</sparkle:version>
      <sparkle:shortVersionString>3.3.7</sparkle:shortVersionString>
      <enclosure url="https://111.228.10.63/niuma-updates/macos/arm64/preview/NiumaEncourager-3.3.7-arm64.dmg" length="1234" type="application/octet-stream" sparkle:edSignature="abc==" />
    </item>
  </channel>
</rss>
XML

port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
secret="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

NIUMA_UPDATE_PUSH_SECRET="$secret" \
NIUMA_UPDATES_PUBLIC_ROOT="$stage" \
NIUMA_UPDATE_PUSH_HOST="127.0.0.1" \
NIUMA_UPDATE_PUSH_PORT="$port" \
NIUMA_UPDATE_PUSH_HEARTBEAT="10" \
NIUMA_UPDATE_PUSH_POLL="60" \
  python3 -B Server/niuma-update-push/service.py >/dev/null 2>&1 &
server_pid=$!

for _ in $(seq 1 40); do
    if curl -fsS "http://127.0.0.1:$port/niuma-updates/push-health" >/dev/null 2>&1; then
        break
    fi
    sleep 0.05
done

NIUMA_TEST_SSE_URL="http://127.0.0.1:$port/niuma-updates/macos/arm64/preview/events" \
NIUMA_TEST_NOTIFY_URL="http://127.0.0.1:$port/internal/notify" \
NIUMA_TEST_NOTIFY_SECRET="$secret" \
NIUMA_TEST_APPCAST_PATH="$appcast" \
  "$test_bin"
