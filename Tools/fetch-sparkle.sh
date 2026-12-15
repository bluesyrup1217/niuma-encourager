#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
cache="$PWD/.sparkle/$version"
if [[ ! -f "$cache/LICENSE" || ! -x "$cache/bin/generate_appcast" ]]; then
    mkdir -p .sparkle
    stage="$(mktemp -d .sparkle/.download.XXXXXXXX)"
    trap 'rm -r "$stage"' EXIT
    archive="$stage/Sparkle.tar.xz"
    curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 120 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" \
        -o "$archive"
    printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c >&2
    mkdir "$stage/unpacked"
    tar -xJf "$archive" -C "$stage/unpacked" Sparkle.framework bin LICENSE
    python3 - "$stage/unpacked" "$cache" <<'PY'
import errno
import os
import sys

source, target = sys.argv[1:]
try:
    os.rename(source, target)
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY) or not os.path.isfile(
        os.path.join(target, "LICENSE")
    ):
        raise
PY
fi
printf '%s\n' "$cache"
