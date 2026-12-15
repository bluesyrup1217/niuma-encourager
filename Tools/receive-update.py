#!/usr/bin/env python3
"""Receive a macOS release over SSH and activate its signed appcast."""

import argparse
import fcntl
import filecmp
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tarfile
from tempfile import TemporaryDirectory
from urllib.request import ProxyHandler, Request, build_opener
import xml.etree.ElementTree as ET

ROOT = Path("/srv/niuma-updates")
ORIGIN = "https://111.228.10.63/niuma-updates"
PUSH_ENV_PATH = Path("/etc/niuma-update-push/niuma-update-push.env")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
NUMERIC_VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


def read_push_config(env_path=PUSH_ENV_PATH):
    if not env_path.is_file():
        return None
    values = {}
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip()
    secret = values.get("NIUMA_UPDATE_PUSH_SECRET", "")
    if not secret:
        return None
    host = values.get("NIUMA_UPDATE_PUSH_HOST", "127.0.0.1")
    port = int(values.get("NIUMA_UPDATE_PUSH_PORT", "18793"))
    return host, port, secret


def notify_push_service(architecture, channel, env_path=PUSH_ENV_PATH):
    try:
        config = read_push_config(env_path)
        if config is None:
            return None
        host, port, secret = config
        payload = json.dumps({"architecture": architecture, "channel": channel}).encode("utf-8")
        request = Request(
            f"http://{host}:{port}/internal/notify",
            data=payload,
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {secret}",
            },
            method="POST",
        )
        opener = build_opener(ProxyHandler({}))
        with opener.open(request, timeout=3) as response:
            result = json.loads(response.read().decode("utf-8"))
        notified = result.get("notified")
        return notified if isinstance(notified, int) else None
    except Exception as error:
        print(f"提示：新版本已发布，但通知实时推送服务失败（{error}），服务端将在 5 秒内自动同步。", file=sys.stderr)
        return None


def version_tuple(version):
    if not re.fullmatch(NUMERIC_VERSION, version):
        raise ValueError(f"Invalid version: {version!r}")
    return tuple(map(int, version.split(".")))


def feed_item(path):
    channel = ET.parse(path).getroot().find("channel")
    if channel is None:
        raise ValueError("Missing appcast channel")
    items = channel.findall("item")
    if not items:
        return None, None, None
    if len(items) != 1:
        raise ValueError("Expected one release in the appcast")
    item = items[0]
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise ValueError("Missing appcast enclosure")
    version = item.findtext(SPARKLE + "version") or enclosure.get(SPARKLE + "version", "")
    display_version = item.findtext(SPARKLE + "shortVersionString") or version
    return version_tuple(version), display_version, enclosure


def unpack(stream, staging, archive):
    limits = {archive: 512 * 1024 * 1024, "appcast.xml": 1024 * 1024}
    with tarfile.open(mode="r|", fileobj=stream) as payload:
        for member in payload:
            limit = limits.pop(member.name, 0)
            if not member.isfile() or not 0 < member.size <= limit:
                raise ValueError(f"Unexpected upload member: {member.name!r}")
            with payload.extractfile(member) as source, (staging / member.name).open("xb") as target:
                shutil.copyfileobj(source, target)
    if limits:
        raise ValueError("Incomplete upload")


def publish(root, stream, architecture, channel, version, display_version=None):
    incoming = root / "incoming"
    route = f"macos/{architecture}/{channel}"
    destination = root / "public/niuma-updates" / route
    new_version = version_tuple(version)
    display_version = display_version if display_version is not None else version
    if not re.fullmatch(NUMERIC_VERSION + r"(?:[a-z][a-z0-9]*)?", display_version):
        raise ValueError(f"Invalid display version: {display_version!r}")
    archive = f"NiumaEncourager-{display_version}-{architecture}.dmg"

    with TemporaryDirectory(dir=incoming) as directory:
        staging = Path(directory)
        unpack(stream, staging, archive)
        feed = staging / "appcast.xml"
        artifact = staging / archive
        item_version, item_display, enclosure = feed_item(feed)
        if (item_version != new_version or item_display != display_version or enclosure is None or
                enclosure.get("url") != f"{ORIGIN}/{route}/{archive}" or
                enclosure.get("length") != str(artifact.stat().st_size) or
                not enclosure.get(SPARKLE + "edSignature")):
            raise ValueError("The appcast does not match the uploaded archive")

        with (incoming / "publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            current_feed = destination / "appcast.xml"
            current_version = None
            if current_feed.exists():
                current_version, current_display, _ = feed_item(current_feed)
                if current_version is not None and new_version < current_version:
                    raise ValueError("The version is older than the current release")
                if current_version == new_version and current_display != display_version:
                    raise ValueError("This build number already has a different display version")

            published_archive = destination / archive
            if published_archive.exists():
                if not filecmp.cmp(artifact, published_archive, shallow=False):
                    raise ValueError("This version already has a different archive")
            else:
                artifact.chmod(0o644)
                os.link(artifact, published_archive)

            activated = current_version != new_version
            if activated:
                feed.chmod(0o644)
                os.replace(feed, current_feed)
        notified = notify_push_service(architecture, channel) if activated else None
        if notified is not None:
            print(f"已发布 {route} {version}（已推送 {notified} 个在线客户端）")
        else:
            print(f"已发布 {route} {version}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("architecture", choices=("arm64", "universal"))
    parser.add_argument("channel", choices=("preview", "stable"))
    parser.add_argument("version")
    parser.add_argument("--display-version")
    args = parser.parse_args()
    try:
        publish(ROOT, sys.stdin.buffer, args.architecture, args.channel, args.version, args.display_version)
    except (OSError, ValueError, tarfile.TarError, ET.ParseError) as error:
        parser.exit(1, f"发布失败：{error}\n")


if __name__ == "__main__":
    main()
