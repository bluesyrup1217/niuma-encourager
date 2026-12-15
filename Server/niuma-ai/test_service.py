import http.client
import io
import json
import threading
import unittest
from unittest.mock import Mock
from urllib.error import HTTPError

from service import Gateway, Handler, HEALTH_PATH, RUN_PATH, ThreadingHTTPServer, TokenHub


def weekly_request():
    return {
        "feature": "work_week_summary",
        "input": {
            "current_week": {"days_worked": 5, "work_minutes": 2520, "overtime_minutes": 120},
            "previous_week": {"days_worked": 5, "work_minutes": 2340, "overtime_minutes": 60},
        },
    }


class ServiceTests(unittest.TestCase):
    def setUp(self):
        self.opener = Mock()
        self.provider = TokenHub("https://provider.example/plan/v3/chat/completions",
                                 "deepseek/deepseek-flash", "example-provider-key", self.opener)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.gateway = Gateway("example-app-token", self.provider)
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.01})
        self.thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.shutdown)
        provider_reply = {"choices": [{"message": {"content": "本周多工作 3 小时。"}, "finish_reason": "stop"}]}
        self.opener.open.side_effect = lambda *_args, **_kwargs: io.BytesIO(json.dumps(provider_reply).encode())

    def request(self, payload=None, token="example-app-token", path=RUN_PATH, method="POST"):
        connection = http.client.HTTPConnection(*self.server.server_address, timeout=2)
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        try:
            connection.request(method, path, body=json.dumps(payload), headers=headers)
            response = connection.getresponse()
            return response.status, json.loads(response.read()), response.headers
        finally:
            connection.close()

    def test_success_and_provider_contract(self):
        status, result, headers = self.request(weekly_request())
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(result["feature"], "work_week_summary")
        self.assertEqual(result["text"], "本周多工作 3 小时。")
        self.assertTrue(result["request_id"])
        request = self.opener.open.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.headers["Authorization"], "Bearer example-provider-key")
        self.assertEqual(payload["model"], "deepseek/deepseek-flash")
        self.assertEqual(payload["thinking"], {"type": "disabled"})
        self.assertEqual(json.loads(payload["messages"][1]["content"])["difference"]["work_minutes"], 180)

    def test_health_and_auth(self):
        self.assertEqual(self.request(token=None, path=HEALTH_PATH, method="GET")[0], 200)
        self.assertEqual(self.request(weekly_request(), token=None)[0], 401)
        self.assertEqual(self.request(weekly_request(), token="wrong")[0], 401)
        self.opener.open.assert_not_called()

    def test_daily_advice_only_accepts_activity_totals(self):
        yesterday = {"days_worked": 1, "work_minutes": 490, "overtime_minutes": 40, "break_minutes": 15}
        current = {"days_worked": 10, "work_minutes": 4500, "overtime_minutes": 200, "break_minutes": 100}
        data = {"yesterday": yesterday, "current_period": current, "today_is_workday": True}
        request = {"feature": "daily_work_advice", "input": data}
        reply = {"choices": [{"message": {"content": "第一段。\n\n第二段。\n\n第三段。"}, "finish_reason": "stop"}]}
        self.opener.open.side_effect = lambda *_args, **_kwargs: io.BytesIO(json.dumps(reply).encode())

        status, result, _ = self.request(request)
        self.assertEqual(status, 200)
        self.assertEqual(result["feature"], "daily_work_advice")
        self.assertEqual(result["text"], "第一段。\n\n第二段。")
        payload = json.loads(self.opener.open.call_args.args[0].data)
        self.assertEqual(json.loads(payload["messages"][1]["content"]), {
            "yesterday": {"work_minutes": 490, "overtime_minutes": 40, "break_minutes": 15},
            "current_period": {
                "recorded_day_average_work_minutes": 450,
                "overtime_minutes": 200,
                "break_minutes": 100,
            },
            "today_is_workday": True,
        })
        self.assertIn("1 到 2 段", payload["messages"][0]["content"])

        yesterday["salary"] = 20000
        self.assertEqual(self.request(request)[1]["error"]["code"], "invalid_input")
        del yesterday["salary"]
        data["today_is_workday"] = 1
        self.assertEqual(self.request(request)[1]["error"]["code"], "invalid_input")
        self.assertEqual(self.opener.open.call_count, 1)

    def test_invalid_feature_and_data_never_reach_provider(self):
        for feature in ["unknown", []]:
            request = weekly_request()
            request["feature"] = feature
            self.assertEqual(self.request(request)[1]["error"]["code"], "unknown_feature")
        request = weekly_request()
        request["input"]["current_week"]["salary"] = 20000
        self.assertEqual(self.request(request)[1]["error"]["code"], "invalid_input")
        request = weekly_request()
        request["input"]["previous_week"]["days_worked"] = True
        self.assertEqual(self.request(request)[0], 400)
        self.opener.open.assert_not_called()

    def test_unconfigured_and_bad_provider_credentials(self):
        self.provider.key = ""
        status, result, _ = self.request(weekly_request())
        self.assertEqual((status, result["error"]["code"]), (503, "provider_not_configured"))
        self.opener.open.assert_not_called()
        self.provider.key = "invalid"
        self.opener.open.side_effect = HTTPError(self.provider.endpoint, 401, "", {}, io.BytesIO(b"private"))
        with self.assertLogs("niuma-ai", level="WARNING"):
            status, result, _ = self.request(weekly_request())
        self.assertEqual((status, result["error"]["code"]), (502, "provider_auth_failed"))
        self.assertNotIn("private", json.dumps(result))

    def test_local_quota_caps_provider_calls(self):
        for _ in range(10):
            self.assertEqual(self.request(weekly_request())[0], 200)
        status, result, headers = self.request(weekly_request())
        self.assertEqual((status, result["error"]["code"]), (429, "rate_limited"))
        self.assertGreater(int(headers["Retry-After"]), 0)
        self.assertEqual(self.opener.open.call_count, 10)


if __name__ == "__main__":
    unittest.main()
