import asyncio
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from service import (
    HEALTH_PATH,
    NOTIFY_PATH,
    UpdatePushHub,
    read_appcast_release,
    start_push_server,
)


def make_appcast(version, display_version=None):
    display = display_version or version
    return f"""<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>牛马鼓励器</title>
    <item>
      <title>{display}</title>
      <sparkle:version>{version}</sparkle:version>
      <sparkle:shortVersionString>{display}</sparkle:shortVersionString>
      <enclosure url="https://111.228.10.63/niuma-updates/macos/arm64/preview/NiumaEncourager-{display}-arm64.dmg" length="1234" type="application/octet-stream" sparkle:edSignature="abc==" />
    </item>
  </channel>
</rss>
"""


def make_empty_appcast():
    return """<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel><title>牛马鼓励器</title></channel>
</rss>
"""


async def read_http_response(reader):
    raw_headers = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=2.0)
    lines = raw_headers[:-4].decode("latin-1").split("\r\n")
    status = int(lines[0].split(" ")[1])
    headers = {}
    for line in lines[1:]:
        k, v = line.split(":", 1)
        headers[k.strip().lower()] = v.strip()
    body = b""
    if "content-length" in headers:
        body = await asyncio.wait_for(reader.readexactly(int(headers["content-length"])), timeout=2.0)
    return status, headers, body


async def read_sse_event(reader, timeout=2.0):
    event = None
    event_id = None
    data_lines = []
    deadline = asyncio.get_running_loop().time() + timeout
    while True:
        remaining = deadline - asyncio.get_running_loop().time()
        if remaining <= 0:
            raise asyncio.TimeoutError()
        line = await asyncio.wait_for(reader.readline(), timeout=remaining)
        if not line:
            raise EOFError("SSE stream closed")
        text = line.decode("utf-8").rstrip("\r\n")
        if text == "":
            if data_lines:
                return event, event_id, json.loads("\n".join(data_lines))
            continue
        if text.startswith(":"):
            return "comment", None, text[1:].strip()
        if text.startswith("event:"):
            event = text.split(":", 1)[1].strip()
        elif text.startswith("id:"):
            event_id = text.split(":", 1)[1].strip()
        elif text.startswith("data:"):
            data_lines.append(text.split(":", 1)[1].strip())


class UpdatePushServiceTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tempdir = TemporaryDirectory()
        self.addCleanup(self.tempdir.cleanup)
        self.public_root = Path(self.tempdir.name)
        for arch in ("arm64", "universal"):
            for ch in ("preview", "stable"):
                route_dir = self.public_root / "macos" / arch / ch
                route_dir.mkdir(parents=True)
                (route_dir / "appcast.xml").write_text(make_empty_appcast(), encoding="utf-8")
        (self.public_root / "macos/arm64/preview/appcast.xml").write_text(
            make_appcast("3.3.7"), encoding="utf-8"
        )
        self.secret = "a" * 64
        self.hub = UpdatePushHub(
            public_root=self.public_root,
            notify_secret=self.secret,
            heartbeat_interval=0.25,
            poll_interval=0.1,
            max_subscribers=8,
            max_per_ip=3,
        )
        self.server, self.poll_task = await start_push_server(self.hub, host="127.0.0.1", port=0)
        self.port = self.server.sockets[0].getsockname()[1]

    async def asyncTearDown(self):
        self.hub.close_all()
        self.poll_task.cancel()
        self.server.close()
        await self.server.wait_closed()
        try:
            await self.poll_task
        except asyncio.CancelledError:
            pass

    async def http_request(self, method, path, headers=None, body=b""):
        reader, writer = await asyncio.open_connection("127.0.0.1", self.port)
        try:
            hdrs = {"Host": "localhost"}
            if headers:
                hdrs.update(headers)
            if body:
                hdrs["Content-Length"] = str(len(body))
            req = f"{method} {path} HTTP/1.1\r\n" + "".join(
                f"{k}: {v}\r\n" for k, v in hdrs.items()
            ) + "\r\n"
            writer.write(req.encode("ascii") + body)
            await writer.drain()
            return await read_http_response(reader)
        finally:
            writer.close()
            await writer.wait_closed()

    async def open_sse(self, arch, channel, ip=None):
        reader, writer = await asyncio.open_connection("127.0.0.1", self.port)
        extra = f"X-Real-IP: {ip}\r\n" if ip else ""
        req = (
            f"GET /niuma-updates/macos/{arch}/{channel}/events HTTP/1.1\r\n"
            f"Host: localhost\r\n"
            f"{extra}\r\n"
        )
        writer.write(req.encode("ascii"))
        await writer.drain()
        status, headers, _ = await read_http_response(reader)
        return status, headers, reader, writer

    async def test_health_and_initial_latest_event(self):
        status, _, body = await self.http_request("GET", HEALTH_PATH)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"status": "ok", "subscribers": 0})

        status, headers, reader, writer = await self.open_sse("arm64", "preview")
        try:
            self.assertEqual(status, 200)
            self.assertIn("text/event-stream", headers["content-type"])
            self.assertEqual(headers["x-accel-buffering"], "no")
            event, event_id, payload = await read_sse_event(reader)
            self.assertEqual(event, "latest")
            self.assertEqual(event_id, "3.3.7")
            self.assertEqual(
                payload,
                {
                    "architecture": "arm64",
                    "channel": "preview",
                    "version": "3.3.7",
                    "display_version": "3.3.7",
                },
            )
            status, _, body = await self.http_request("GET", HEALTH_PATH)
            self.assertEqual(json.loads(body)["subscribers"], 1)
        finally:
            writer.close()
            await writer.wait_closed()

    async def test_notify_broadcasts_only_to_matching_channel_and_arch(self):
        _, _, preview_r, preview_w = await self.open_sse("arm64", "preview", ip="10.0.0.1")
        _, _, stable_r, stable_w = await self.open_sse("arm64", "stable", ip="10.0.0.2")
        try:
            ev, _, _ = await read_sse_event(preview_r)
            self.assertEqual(ev, "latest")

            # Write new preview release
            (self.public_root / "macos/arm64/preview/appcast.xml").write_text(
                make_appcast("3.3.8", "3.3.8beta1"), encoding="utf-8"
            )
            # Unauthorized notify must fail
            bad_status, _, _ = await self.http_request(
                "POST",
                NOTIFY_PATH,
                headers={"Authorization": "Bearer wrong", "Content-Type": "application/json"},
                body=json.dumps({"architecture": "arm64", "channel": "preview"}).encode(),
            )
            self.assertEqual(bad_status, 401)

            status, _, body = await self.http_request(
                "POST",
                NOTIFY_PATH,
                headers={
                    "Authorization": f"Bearer {self.secret}",
                    "Content-Type": "application/json",
                },
                body=json.dumps({"architecture": "arm64", "channel": "preview"}).encode(),
            )
            self.assertEqual(status, 200)
            result = json.loads(body)
            self.assertEqual(result["notified"], 1)
            self.assertEqual(result["version"], "3.3.8")
            self.assertEqual(result["display_version"], "3.3.8beta1")

            # Preview subscriber receives update event
            while True:
                ev, eid, payload = await read_sse_event(preview_r)
                if ev == "comment":
                    continue
                self.assertEqual(ev, "update")
                self.assertEqual(eid, "3.3.8")
                self.assertEqual(payload["display_version"], "3.3.8beta1")
                break

            # Stable subscriber only receives heartbeat comments, never preview update
            ev, _, _ = await read_sse_event(stable_r)
            self.assertEqual(ev, "comment")
        finally:
            preview_w.close()
            stable_w.close()
            await preview_w.wait_closed()
            await stable_w.wait_closed()

    async def test_poll_fallback_detects_appcast_change(self):
        _, _, reader, writer = await self.open_sse("arm64", "preview")
        try:
            ev, _, _ = await read_sse_event(reader)
            self.assertEqual(ev, "latest")
            (self.public_root / "macos/arm64/preview/appcast.xml").write_text(
                make_appcast("3.3.9"), encoding="utf-8"
            )
            while True:
                ev, eid, payload = await read_sse_event(reader, timeout=2.0)
                if ev == "comment":
                    continue
                self.assertEqual(ev, "update")
                self.assertEqual(eid, "3.3.9")
                self.assertEqual(payload["version"], "3.3.9")
                break
        finally:
            writer.close()
            await writer.wait_closed()

    async def test_per_ip_limit_and_invalid_routes(self):
        conns = []
        try:
            for _ in range(3):
                status, _, r, w = await self.open_sse("arm64", "preview", ip="203.0.113.5")
                self.assertEqual(status, 200)
                conns.append((r, w))
            status, headers, _, w = await self.open_sse("arm64", "preview", ip="203.0.113.5")
            w.close()
            await w.wait_closed()
            self.assertEqual(status, 429)
            self.assertEqual(headers["retry-after"], "30")

            status, _, _ = await self.http_request("GET", "/niuma-updates/macos/x86/preview/events")
            self.assertEqual(status, 404)
            status, _, _ = await self.http_request("POST", "/niuma-updates/macos/arm64/preview/events")
            self.assertEqual(status, 405)
        finally:
            for _, w in conns:
                w.close()
                await w.wait_closed()

    def test_read_empty_appcast_returns_none(self):
        self.assertIsNone(read_appcast_release(self.public_root, "arm64", "stable"))

    async def test_client_disconnect_releases_subscriber_immediately(self):
        _, _, reader, writer = await self.open_sse("arm64", "preview", ip="198.51.100.1")
        await read_sse_event(reader)
        self.assertEqual(self.hub.subscriber_count, 1)
        writer.close()
        await writer.wait_closed()
        for _ in range(40):
            if self.hub.subscriber_count == 0:
                break
            await asyncio.sleep(0.01)
        self.assertEqual(self.hub.subscriber_count, 0)

    async def test_receive_update_notify_hook_integration(self):
        import importlib.util

        repo_root = Path(__file__).resolve().parents[2]
        spec = importlib.util.spec_from_file_location("receive_update", repo_root / "Tools/receive-update.py")
        receive_update = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(receive_update)

        env_file = self.public_root / "push.env"
        env_file.write_text(
            f"NIUMA_UPDATE_PUSH_SECRET={self.secret}\n"
            f"NIUMA_UPDATE_PUSH_HOST=127.0.0.1\n"
            f"NIUMA_UPDATE_PUSH_PORT={self.port}\n",
            encoding="utf-8",
        )
        _, _, reader, writer = await self.open_sse("arm64", "preview", ip="198.51.100.2")
        try:
            await read_sse_event(reader)
            (self.public_root / "macos/arm64/preview/appcast.xml").write_text(
                make_appcast("3.4.0"), encoding="utf-8"
            )
            notified = await asyncio.to_thread(
                receive_update.notify_push_service, "arm64", "preview", env_file
            )
            self.assertEqual(notified, 1)
            while True:
                ev, eid, payload = await read_sse_event(reader)
                if ev == "comment":
                    continue
                self.assertEqual((ev, eid, payload["version"]), ("update", "3.4.0", "3.4.0"))
                break
        finally:
            writer.close()
            await writer.wait_closed()


if __name__ == "__main__":
    unittest.main()
