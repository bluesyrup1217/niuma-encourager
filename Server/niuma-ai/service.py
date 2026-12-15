import hmac
import json
import logging
import os
import threading
import time
import uuid
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener


RUN_PATH = "/niuma-ai/v1/run"
HEALTH_PATH = "/niuma-ai/health"
MAX_REQUEST_BYTES = 4096
MAX_PROVIDER_BYTES = 65536
LOGGER = logging.getLogger("niuma-ai")


class APIError(Exception):
    def __init__(self, status, code, retry_after=None):
        super().__init__(code)
        self.status = status
        self.code = code
        self.retry_after = retry_after


def activity_totals(value, max_days, include_breaks=False):
    minutes = max_days * (1500 if include_breaks else 1440)
    limits = {"days_worked": max_days, "work_minutes": minutes, "overtime_minutes": minutes}
    if include_breaks:
        limits["break_minutes"] = minutes
    if not isinstance(value, dict) or value.keys() != limits.keys():
        raise APIError(400, "invalid_input")
    for field, limit in limits.items():
        count = value[field]
        if type(count) is not int or not 0 <= count <= limit:
            raise APIError(400, "invalid_input")
    if value["overtime_minutes"] > value["work_minutes"]:
        raise APIError(400, "invalid_input")
    if include_breaks and value["break_minutes"] > value["work_minutes"]:
        raise APIError(400, "invalid_input")
    return value


def work_week_summary(value):
    if not isinstance(value, dict) or value.keys() != {"current_week", "previous_week"}:
        raise APIError(400, "invalid_input")
    current = activity_totals(value["current_week"], 7)
    previous = activity_totals(value["previous_week"], 7)
    summary = {
        "current_week": current,
        "previous_week": previous,
        "difference": {field: current[field] - previous[field] for field in current},
    }
    return [
        {
            "role": "system",
            "content": (
                "你是「牛马鼓励器」的工作记录助手。根据用户提供的本周截至目前、上周的打卡汇总及"
                "已算好的差值，用简体中文写一段不超过 180 字的工作小结。"
                "只陈述汇总能够支持的结论，避免从工时推断效率或工作内容。"
                "work_minutes 为总工时分钟数，已包含 overtime_minutes。"
            ),
        },
        {"role": "user", "content": json.dumps(summary, ensure_ascii=False)},
    ]


def daily_work_advice(value):
    if not isinstance(value, dict) or value.keys() != {"yesterday", "current_period", "today_is_workday"}:
        raise APIError(400, "invalid_input")
    if type(value["today_is_workday"]) is not bool:
        raise APIError(400, "invalid_input")
    yesterday = activity_totals(value["yesterday"], 1, include_breaks=True)
    period = activity_totals(value["current_period"], 62, include_breaks=True)
    period_days = period["days_worked"]
    summary = {
        "yesterday": {field: minutes for field, minutes in yesterday.items() if field != "days_worked"},
        "current_period": {
            "recorded_day_average_work_minutes": period["work_minutes"] // period_days if period_days else None,
            "overtime_minutes": period["overtime_minutes"],
            "break_minutes": period["break_minutes"],
        },
        "today_is_workday": value["today_is_workday"],
    }
    return [
        {
            "role": "system",
            "content": (
                "你是「牛马鼓励器」的上班助手。直接给用户今天可执行的工作节奏、加班取舍和休息建议。"
                "用自然的简体中文写 1 到 2 段纯文本，合计 60 到 100 字，不加标题或列表。"
                "把汇总当作背景，不复述数字。今天若非工作日就以休息为主。"
                "总工时包含加班，休息时长仅代表主动记录的部分。缺少记录时给一般建议。"
                "不判断出勤是否连续、工作效率或健康状况，不建议用休息时间补工时。"
            ),
        },
        {"role": "user", "content": json.dumps(summary, ensure_ascii=False)},
    ]


FEATURES = {"work_week_summary": work_week_summary, "daily_work_advice": daily_work_advice}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        return None


class TokenHub:
    def __init__(self, endpoint, model, key, opener=None):
        self.endpoint = endpoint
        self.model = model
        self.key = key
        self.opener = opener or build_opener(ProxyHandler({}), NoRedirect())

    def generate(self, messages, request_id):
        payload = {
            "model": self.model,
            "messages": messages,
            "max_tokens": 512,
            "stream": False,
            "thinking": {"type": "disabled"},
        }
        request = Request(
            self.endpoint,
            data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {self.key}"},
        )
        try:
            with self.opener.open(request, timeout=30) as response:
                raw = response.read(MAX_PROVIDER_BYTES + 1)
            if len(raw) > MAX_PROVIDER_BYTES:
                raise ValueError("Provider response exceeded size limit")
            choice = json.loads(raw)["choices"][0]
            content = choice["message"]["content"]
            if not isinstance(content, str) or not content.strip() or choice["finish_reason"] != "stop":
                raise ValueError("Provider response did not contain completed text")
            content = content.strip()
            content.encode("utf-8")
            return content
        except HTTPError as error:
            error.close()
            LOGGER.warning("%s provider HTTP %s", request_id, error.code)
            if error.code in (401, 403):
                raise APIError(502, "provider_auth_failed") from None
            if error.code == 429:
                raise APIError(503, "provider_busy", retry_after=30) from None
            raise APIError(502, "provider_error") from None
        except TimeoutError:
            LOGGER.warning("%s provider timed out", request_id)
            raise APIError(504, "provider_timeout") from None
        except URLError as error:
            if isinstance(error.reason, TimeoutError):
                LOGGER.warning("%s provider timed out", request_id)
                raise APIError(504, "provider_timeout") from None
            LOGGER.warning("%s provider connection failed", request_id)
            raise APIError(502, "provider_error") from None
        except (OSError, ValueError, KeyError, IndexError, TypeError, RecursionError) as error:
            LOGGER.warning("%s provider response failed: %s", request_id, type(error).__name__)
            raise APIError(502, "provider_error") from None


class Gateway:
    def __init__(self, access_token, provider):
        self.access_token = f"Bearer {access_token}".encode("ascii")
        self.provider = provider
        self.in_flight = threading.BoundedSemaphore(4)
        self.quota_lock = threading.Lock()
        self.calls = deque()

    def authenticate(self, header):
        if not hmac.compare_digest(header.encode("latin-1"), self.access_token):
            raise APIError(401, "unauthorized")

    def run(self, payload, request_id):
        if not isinstance(payload, dict) or payload.keys() != {"feature", "input"}:
            raise APIError(400, "invalid_request")
        name = payload["feature"]
        if not isinstance(name, str) or name not in FEATURES:
            raise APIError(400, "unknown_feature")
        messages = FEATURES[name](payload["input"])
        if not self.provider.key:
            raise APIError(503, "provider_not_configured")
        if not self.in_flight.acquire(blocking=False):
            raise APIError(503, "busy", retry_after=2)
        try:
            self.record_call()
            text = self.provider.generate(messages, request_id)
            if name == "daily_work_advice":
                paragraphs = [line.strip() for line in text.splitlines() if line.strip()]
                text = "\n\n".join(paragraphs[:2])
            return {"feature": name, "text": text}
        finally:
            self.in_flight.release()

    def record_call(self):
        with self.quota_lock:
            now = time.monotonic()
            while self.calls and self.calls[0] <= now - 86400:
                self.calls.popleft()
            if len(self.calls) >= 100:
                raise APIError(429, "rate_limited", retry_after=int(self.calls[0] + 86400 - now) + 1)
            if len(self.calls) >= 10 and self.calls[-10] > now - 60:
                raise APIError(429, "rate_limited", retry_after=int(self.calls[-10] + 60 - now) + 1)
            self.calls.append(now)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path == HEALTH_PATH:
            self.send_json(200, {"status": "ok"})
        else:
            self.send_json(404, {"error": {"code": "not_found"}})

    def do_POST(self):
        request_id = uuid.uuid4().hex
        try:
            if self.path != RUN_PATH:
                raise APIError(404, "not_found")
            self.server.gateway.authenticate(self.headers.get("Authorization", ""))
            result = self.server.gateway.run(self.read_json(), request_id)
            self.send_json(200, {**result, "request_id": request_id})
        except APIError as error:
            self.send_json(error.status, {"error": {"code": error.code}, "request_id": request_id}, error.retry_after)

    def read_json(self):
        if self.headers.get_content_type() != "application/json":
            raise APIError(415, "unsupported_media_type")
        try:
            size = int(self.headers.get("Content-Length", ""))
        except ValueError:
            raise APIError(411, "length_required") from None
        if size < 1:
            raise APIError(400, "invalid_request")
        if size > MAX_REQUEST_BYTES:
            raise APIError(413, "body_too_large")
        try:
            raw = self.rfile.read(size)
            if len(raw) != size:
                raise ValueError("Incomplete request")
            return json.loads(raw.decode("utf-8"))
        except (ValueError, RecursionError):
            raise APIError(400, "invalid_json") from None

    def send_json(self, status, payload, retry_after=None):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response_only(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        if status == 401:
            self.send_header("WWW-Authenticate", "Bearer")
        if retry_after is not None:
            self.send_header("Retry-After", str(retry_after))
        self.end_headers()
        self.wfile.write(data)


def main():
    logging.basicConfig(level=logging.INFO)
    access_token = os.environ["NIUMA_AI_ACCESS_TOKEN"].strip()
    if len(access_token) < 32:
        raise SystemExit("Set a random NIUMA_AI_ACCESS_TOKEN with at least 32 characters")
    endpoint = os.environ["TOKENHUB_CHAT_URL"]
    if urlsplit(endpoint).scheme != "https":
        raise SystemExit("TOKENHUB_CHAT_URL must use HTTPS")
    provider = TokenHub(
        endpoint,
        os.environ["TOKENHUB_MODEL"],
        os.environ.get("TOKENHUB_API_KEY", "").strip(),
    )
    with ThreadingHTTPServer(("127.0.0.1", 18792), Handler) as server:
        server.gateway = Gateway(access_token, provider)
        LOGGER.info("Listening on 127.0.0.1:18792; provider configured: %s", bool(provider.key))
        server.serve_forever()


if __name__ == "__main__":
    main()
