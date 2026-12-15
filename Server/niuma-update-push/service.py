import asyncio
import hmac
import json
import logging
import os
import re
import signal
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path


ARCHITECTURES = ("arm64", "universal")
CHANNELS = ("preview", "stable")
HEALTH_PATH = "/niuma-updates/push-health"
NOTIFY_PATH = "/internal/notify"
EVENTS_RE = re.compile(r"^/niuma-updates/macos/(arm64|universal)/(preview|stable)/events$")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
NUMERIC_VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"
DISPLAY_VERSION = NUMERIC_VERSION + r"(?:[a-z][a-z0-9]*)?"
MAX_HEADER_BYTES = 8192
MAX_NOTIFY_BYTES = 2048
HEADER_TIMEOUT = 5.0

LOGGER = logging.getLogger("niuma-update-push")


@dataclass(frozen=True)
class ReleaseInfo:
    architecture: str
    channel: str
    version: str
    display_version: str

    def to_dict(self):
        return {
            "architecture": self.architecture,
            "channel": self.channel,
            "version": self.version,
            "display_version": self.display_version,
        }


def parse_version_tuple(version):
    if not isinstance(version, str) or not re.fullmatch(NUMERIC_VERSION, version):
        raise ValueError(f"Invalid version: {version!r}")
    return tuple(map(int, version.split(".")))


def read_appcast_release(public_root, architecture, channel):
    path = Path(public_root) / "macos" / architecture / channel / "appcast.xml"
    if not path.is_file():
        return None
    root = ET.parse(path).getroot()
    channel_node = root.find("channel")
    if channel_node is None:
        return None
    items = channel_node.findall("item")
    if not items:
        return None
    best = None
    best_tuple = None
    for item in items:
        enclosure = item.find("enclosure")
        if enclosure is None:
            continue
        version = item.findtext(SPARKLE + "version") or enclosure.get(SPARKLE + "version", "")
        if not re.fullmatch(NUMERIC_VERSION, version):
            continue
        display_version = item.findtext(SPARKLE + "shortVersionString") or version
        if not re.fullmatch(DISPLAY_VERSION, display_version):
            display_version = version
        vtuple = parse_version_tuple(version)
        if best_tuple is None or vtuple > best_tuple:
            best_tuple = vtuple
            best = ReleaseInfo(
                architecture=architecture,
                channel=channel,
                version=version,
                display_version=display_version,
            )
    return best


def format_sse(event_name, release):
    payload = json.dumps(release.to_dict(), ensure_ascii=False, separators=(",", ":"))
    return (
        f"id: {release.version}\n"
        f"event: {event_name}\n"
        f"data: {payload}\n\n"
    ).encode("utf-8")


class UpdatePushHub:
    def __init__(
        self,
        public_root,
        notify_secret,
        heartbeat_interval=25.0,
        poll_interval=5.0,
        max_subscribers=512,
        max_per_ip=16,
    ):
        self.public_root = Path(public_root)
        self.notify_secret = f"Bearer {notify_secret}".encode("ascii")
        self.heartbeat_interval = float(heartbeat_interval)
        self.poll_interval = float(poll_interval)
        self.max_subscribers = int(max_subscribers)
        self.max_per_ip = int(max_per_ip)

        self.releases = {}
        self._file_sigs = {}
        self._subscribers = {(arch, ch): set() for arch in ARCHITECTURES for ch in CHANNELS}
        self._ip_counts = {}
        self._total_subscribers = 0
        self._closing = False
        self._load_all_initial()

    @property
    def subscriber_count(self):
        return self._total_subscribers

    def _appcast_path(self, architecture, channel):
        return self.public_root / "macos" / architecture / channel / "appcast.xml"

    def _file_signature(self, path):
        try:
            st = path.stat()
            return (st.st_ino, st.st_mtime_ns, st.st_size)
        except OSError:
            return None

    def _load_all_initial(self):
        for arch in ARCHITECTURES:
            for ch in CHANNELS:
                key = (arch, ch)
                path = self._appcast_path(arch, ch)
                self._file_sigs[key] = self._file_signature(path)
                try:
                    release = read_appcast_release(self.public_root, arch, ch)
                except (OSError, ET.ParseError, ValueError) as error:
                    LOGGER.warning("Failed reading %s: %s", path, error)
                    release = None
                if release is not None:
                    self.releases[key] = release

    def refresh_route(self, architecture, channel, force_broadcast=False):
        key = (architecture, channel)
        path = self._appcast_path(architecture, channel)
        self._file_sigs[key] = self._file_signature(path)
        try:
            release = read_appcast_release(self.public_root, architecture, channel)
        except (OSError, ET.ParseError, ValueError) as error:
            LOGGER.warning("Failed reading %s: %s", path, error)
            return self.releases.get(key), 0

        previous = self.releases.get(key)
        if release is None:
            return previous, 0

        changed = previous != release
        if changed:
            self.releases[key] = release
        if changed or force_broadcast:
            notified = self._broadcast(key, "update", release)
            LOGGER.info(
                "Broadcast %s/%s %s (display=%s) to %d subscribers",
                architecture,
                channel,
                release.version,
                release.display_version,
                notified,
            )
            return release, notified
        return release, 0

    def poll_appcasts_once(self):
        total = 0
        for arch in ARCHITECTURES:
            for ch in CHANNELS:
                key = (arch, ch)
                sig = self._file_signature(self._appcast_path(arch, ch))
                if sig != self._file_sigs.get(key):
                    _, count = self.refresh_route(arch, ch, force_broadcast=False)
                    total += count
        return total

    async def poll_loop(self):
        while not self._closing:
            await asyncio.sleep(self.poll_interval)
            if self._closing:
                break
            self.poll_appcasts_once()

    def _broadcast(self, key, event_name, release):
        frame = format_sse(event_name, release)
        delivered = 0
        for queue in list(self._subscribers.get(key, ())):
            try:
                queue.put_nowait(frame)
                delivered += 1
            except asyncio.QueueFull:
                # Signal slow consumer to close without blocking healthy clients.
                try:
                    queue.get_nowait()
                except asyncio.QueueEmpty:
                    pass
                try:
                    queue.put_nowait(None)
                except asyncio.QueueFull:
                    pass
        return delivered

    def authenticate_notify(self, auth_header):
        return hmac.compare_digest(auth_header.encode("latin-1", "ignore"), self.notify_secret)

    def try_subscribe(self, architecture, channel, client_ip):
        if self._closing:
            return None, "closing"
        if self._total_subscribers >= self.max_subscribers:
            return None, "server_full"
        if self._ip_counts.get(client_ip, 0) >= self.max_per_ip:
            return None, "ip_limit"
        queue = asyncio.Queue(maxsize=8)
        self._subscribers[(architecture, channel)].add(queue)
        self._ip_counts[client_ip] = self._ip_counts.get(client_ip, 0) + 1
        self._total_subscribers += 1
        return queue, None

    def unsubscribe(self, architecture, channel, client_ip, queue):
        bucket = self._subscribers.get((architecture, channel))
        if bucket and queue in bucket:
            bucket.remove(queue)
            self._total_subscribers = max(0, self._total_subscribers - 1)
            remaining = self._ip_counts.get(client_ip, 1) - 1
            if remaining <= 0:
                self._ip_counts.pop(client_ip, None)
            else:
                self._ip_counts[client_ip] = remaining

    def close_all(self):
        self._closing = True
        for bucket in self._subscribers.values():
            for queue in list(bucket):
                try:
                    queue.put_nowait(None)
                except asyncio.QueueFull:
                    try:
                        queue.get_nowait()
                        queue.put_nowait(None)
                    except (asyncio.QueueEmpty, asyncio.QueueFull):
                        pass


async def _read_http_request(reader):
    buffer = bytearray()
    while b"\r\n\r\n" not in buffer:
        chunk = await asyncio.wait_for(reader.read(2048), timeout=HEADER_TIMEOUT)
        if not chunk:
            return None
        buffer.extend(chunk)
        if len(buffer) > MAX_HEADER_BYTES:
            raise ValueError("headers_too_large")
    header_end = buffer.index(b"\r\n\r\n")
    raw_headers = bytes(buffer[:header_end])
    remainder = bytes(buffer[header_end + 4 :])

    lines = raw_headers.split(b"\r\n")
    if not lines:
        raise ValueError("bad_request")
    parts = lines[0].decode("latin-1").split(" ")
    if len(parts) != 3:
        raise ValueError("bad_request")
    method, target, version = parts
    if not version.startswith("HTTP/1."):
        raise ValueError("bad_request")

    headers = {}
    for line in lines[1:]:
        if b":" not in line:
            raise ValueError("bad_request")
        name, val = line.split(b":", 1)
        headers[name.decode("latin-1").strip().lower()] = val.decode("latin-1").strip()

    path = target.split("?", 1)[0]
    body = b""
    if "content-length" in headers:
        try:
            length = int(headers["content-length"])
        except ValueError:
            raise ValueError("bad_content_length") from None
        if length < 0 or length > MAX_NOTIFY_BYTES:
            raise ValueError("body_too_large")
        if len(remainder) >= length:
            body = remainder[:length]
        else:
            needed = length - len(remainder)
            extra = await asyncio.wait_for(reader.readexactly(needed), timeout=HEADER_TIMEOUT)
            body = remainder + extra
    return method, path, headers, body


def _json_response(status, reason, payload, extra_headers=None):
    data = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    lines = [
        f"HTTP/1.1 {status} {reason}",
        "Content-Type: application/json; charset=utf-8",
        "Cache-Control: no-store",
        f"Content-Length: {len(data)}",
        "Connection: close",
    ]
    if extra_headers:
        for k, v in extra_headers.items():
            lines.append(f"{k}: {v}")
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + data


async def handle_connection(hub, reader, writer):
    try:
        try:
            parsed = await _read_http_request(reader)
            if parsed is None:
                return
            method, path, headers, body = parsed
        except asyncio.TimeoutError:
            return
        except (ValueError, asyncio.IncompleteReadError, ConnectionError) as error:
            code = str(error)
            if code == "body_too_large":
                writer.write(_json_response(413, "Payload Too Large", {"error": {"code": "body_too_large"}}))
            else:
                writer.write(_json_response(400, "Bad Request", {"error": {"code": "bad_request"}}))
            await _safe_drain(writer)
            return

        if path == HEALTH_PATH:
            if method != "GET":
                writer.write(_json_response(405, "Method Not Allowed", {"error": {"code": "method_not_allowed"}}))
                await _safe_drain(writer)
                return
            writer.write(_json_response(200, "OK", {"status": "ok", "subscribers": hub.subscriber_count}))
            await _safe_drain(writer)
            return

        if path == NOTIFY_PATH:
            if method != "POST":
                writer.write(_json_response(405, "Method Not Allowed", {"error": {"code": "method_not_allowed"}}))
                await _safe_drain(writer)
                return
            if not hub.authenticate_notify(headers.get("authorization", "")):
                writer.write(
                    _json_response(
                        401,
                        "Unauthorized",
                        {"error": {"code": "unauthorized"}},
                        {"WWW-Authenticate": "Bearer"},
                    )
                )
                await _safe_drain(writer)
                return
            try:
                payload = json.loads(body.decode("utf-8")) if body else {}
            except (UnicodeDecodeError, ValueError):
                writer.write(_json_response(400, "Bad Request", {"error": {"code": "invalid_json"}}))
                await _safe_drain(writer)
                return
            arch = payload.get("architecture")
            channel = payload.get("channel")
            force = bool(payload.get("force", False))
            if arch not in ARCHITECTURES or channel not in CHANNELS:
                writer.write(_json_response(400, "Bad Request", {"error": {"code": "invalid_route"}}))
                await _safe_drain(writer)
                return
            release, notified = hub.refresh_route(arch, channel, force_broadcast=force)
            if release is None:
                writer.write(_json_response(404, "Not Found", {"error": {"code": "no_release"}}))
                await _safe_drain(writer)
                return
            writer.write(
                _json_response(
                    200,
                    "OK",
                    {
                        "notified": notified,
                        "architecture": release.architecture,
                        "channel": release.channel,
                        "version": release.version,
                        "display_version": release.display_version,
                    },
                )
            )
            await _safe_drain(writer)
            return

        match = EVENTS_RE.match(path)
        if match:
            if method != "GET":
                writer.write(_json_response(405, "Method Not Allowed", {"error": {"code": "method_not_allowed"}}))
                await _safe_drain(writer)
                return
            arch, channel = match.group(1), match.group(2)
            peer = writer.get_extra_info("peername")
            peer_ip = peer[0] if isinstance(peer, tuple) and peer else "unknown"
            client_ip = headers.get("x-real-ip", "").strip() or peer_ip
            queue, reject_reason = hub.try_subscribe(arch, channel, client_ip)
            if queue is None:
                status = 429 if reject_reason == "ip_limit" else 503
                reason = "Too Many Requests" if status == 429 else "Service Unavailable"
                writer.write(
                    _json_response(
                        status,
                        reason,
                        {"error": {"code": reject_reason}},
                        {"Retry-After": "30"},
                    )
                )
                await _safe_drain(writer)
                return

            try:
                await _serve_sse(hub, arch, channel, queue, reader, writer)
            finally:
                hub.unsubscribe(arch, channel, client_ip, queue)
            return

        writer.write(_json_response(404, "Not Found", {"error": {"code": "not_found"}}))
        await _safe_drain(writer)
    except (ConnectionError, BrokenPipeError, TimeoutError, asyncio.CancelledError):
        pass
    finally:
        writer.close()
        try:
            await writer.wait_closed()
        except Exception:
            pass


async def _safe_drain(writer):
    try:
        await asyncio.wait_for(writer.drain(), timeout=5.0)
    except (ConnectionError, TimeoutError):
        pass


async def _serve_sse(hub, arch, channel, queue, reader, writer):
    header_bytes = (
        "HTTP/1.1 200 OK\r\n"
        "Content-Type: text/event-stream; charset=utf-8\r\n"
        "Cache-Control: no-cache, no-store\r\n"
        "X-Accel-Buffering: no\r\n"
        "Connection: close\r\n\r\n"
        "retry: 15000\n\n"
    ).encode("ascii")
    writer.write(header_bytes)
    current = hub.releases.get((arch, channel))
    if current is not None:
        writer.write(format_sse("latest", current))
    await asyncio.wait_for(writer.drain(), timeout=10.0)

    eof_task = asyncio.create_task(reader.read(1))
    try:
        while not hub._closing:
            get_task = asyncio.create_task(queue.get())
            try:
                done, _ = await asyncio.wait(
                    {get_task, eof_task},
                    timeout=hub.heartbeat_interval,
                    return_when=asyncio.FIRST_COMPLETED,
                )
            except BaseException:
                get_task.cancel()
                try:
                    await get_task
                except asyncio.CancelledError:
                    pass
                raise

            if eof_task in done:
                get_task.cancel()
                try:
                    await get_task
                except asyncio.CancelledError:
                    pass
                break

            if get_task in done:
                frame = get_task.result()
                if frame is None:
                    break
                writer.write(frame)
                await asyncio.wait_for(writer.drain(), timeout=10.0)
            else:
                get_task.cancel()
                try:
                    await get_task
                except asyncio.CancelledError:
                    pass
                writer.write(b": keepalive\n\n")
                await asyncio.wait_for(writer.drain(), timeout=10.0)
    finally:
        eof_task.cancel()
        try:
            await eof_task
        except (asyncio.CancelledError, ConnectionError):
            pass


async def start_push_server(hub, host="127.0.0.1", port=18793):
    server = await asyncio.start_server(
        lambda r, w: handle_connection(hub, r, w),
        host=host,
        port=port,
        backlog=128,
    )
    poll_task = asyncio.create_task(hub.poll_loop())
    return server, poll_task


async def run_service():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    secret = os.environ["NIUMA_UPDATE_PUSH_SECRET"].strip()
    if len(secret) < 32:
        raise SystemExit("Set NIUMA_UPDATE_PUSH_SECRET with at least 32 characters")
    public_root = os.environ.get("NIUMA_UPDATES_PUBLIC_ROOT", "/srv/niuma-updates/public/niuma-updates")
    host = os.environ.get("NIUMA_UPDATE_PUSH_HOST", "127.0.0.1")
    port = int(os.environ.get("NIUMA_UPDATE_PUSH_PORT", "18793"))
    heartbeat = float(os.environ.get("NIUMA_UPDATE_PUSH_HEARTBEAT", "25"))
    poll_interval = float(os.environ.get("NIUMA_UPDATE_PUSH_POLL", "5"))
    max_subscribers = int(os.environ.get("NIUMA_UPDATE_PUSH_MAX_SUBSCRIBERS", "512"))
    max_per_ip = int(os.environ.get("NIUMA_UPDATE_PUSH_MAX_PER_IP", "16"))

    hub = UpdatePushHub(
        public_root=public_root,
        notify_secret=secret,
        heartbeat_interval=heartbeat,
        poll_interval=poll_interval,
        max_subscribers=max_subscribers,
        max_per_ip=max_per_ip,
    )
    server, poll_task = await start_push_server(hub, host=host, port=port)
    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    LOGGER.info("Listening on %s:%d; public_root=%s", host, port, public_root)
    try:
        await stop_event.wait()
    finally:
        hub.close_all()
        poll_task.cancel()
        server.close()
        await server.wait_closed()
        try:
            await poll_task
        except asyncio.CancelledError:
            pass


def main():
    asyncio.run(run_service())


if __name__ == "__main__":
    main()
