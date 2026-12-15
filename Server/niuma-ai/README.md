# 牛马鼓励器 AI 服务

服务入口为 `https://111.228.10.63/niuma-ai/v1/run`。Nginx 负责 HTTPS，后端由 `niuma-ai.service` 托管，监听 `127.0.0.1:18792`。

## 配置腾讯云

登录服务器，编辑 `/etc/niuma-ai/niuma-ai.env`，在 `TOKENHUB_API_KEY=` 后填入企业套餐的 API Key，然后执行：

```sh
sudoedit /etc/niuma-ai/niuma-ai.env
sudo systemctl restart niuma-ai
sudo systemctl status niuma-ai --no-pager
```

广州套餐使用 `https://tokenhub.tencentmaas.com/plan/v3/chat/completions`，新加坡套餐将 `TOKENHUB_CHAT_URL` 改成 `https://tokenhub-intl.tencentmaas.com/plan/v3/chat/completions`。两者的模型 ID 均为 `deepseek/deepseek-flash`。以控制台所示开通地域为准。[腾讯云 Token Plan 企业版专业套餐](https://cloud.tencent.com/document/product/1823/130659)

`NIUMA_AI_ACCESS_TOKEN` 是首次安装时生成的独立内测凭证，与腾讯云 API Key 分开。通过服务器配置文件读取它，在测试客户端中保存。公开发行前应接入按用户或安装实例分发的凭证。修改当前内测凭证后重启服务即可使旧凭证失效。

## 调用接口

`GET /niuma-ai/health` 返回 `{"status":"ok"}`，用于检查 HTTPS 和服务进程。模型是否可用需要通过下方的生成接口确认。

`POST /niuma-ai/v1/run` 接收 `application/json` 和 `Authorization: Bearer <NIUMA_AI_ACCESS_TOKEN>`。请求示例可在 Bash 中执行，提示时粘贴内测凭证。

```bash
IFS= read -rs -p '内测凭证: ' NIUMA_AI_ACCESS_TOKEN
printf 'Authorization: Bearer %s\n' "$NIUMA_AI_ACCESS_TOKEN" |
  curl -sS --max-time 50 'https://111.228.10.63/niuma-ai/v1/run' \
    --header @- --header 'Content-Type: application/json' \
    --data-binary '{
      "feature": "work_week_summary",
      "input": {
        "current_week": {"days_worked": 5, "work_minutes": 2520, "overtime_minutes": 120},
        "previous_week": {"days_worked": 5, "work_minutes": 2340, "overtime_minutes": 60}
      }
    }'
unset NIUMA_AI_ACCESS_TOKEN
```

本周使用截至当前的汇总，上周使用完整一周的汇总。天数和分钟数均为整数，总工时包含加班。输入只接收示例中的字段。

打卡日历的每日建议使用 `daily_work_advice`。请求体如下。

```json
{
  "feature": "daily_work_advice",
  "input": {
    "yesterday": {"days_worked": 1, "work_minutes": 520, "overtime_minutes": 40, "break_minutes": 15},
    "current_period": {"days_worked": 6, "work_minutes": 3015, "overtime_minutes": 135, "break_minutes": 90},
    "today_is_workday": true
  }
}
```

Mac 客户端从 `~/Library/Application Support/com.niuma.encourager/ai-access-token` 读取内测凭证。文件只保存服务端生成的 64 位小写十六进制 `NIUMA_AI_ACCESS_TOKEN`，权限设为 `0600`。用户在打卡日历首次开启每日建议后，App 会在设定的上班时间后台发送已结算汇总，休息日也按同一时间生成。每天成功的第一条建议保存在本机，跨应用重启有效。隐私模式下暂停发送并隐藏建议。

成功响应的 HTTP 状态为 `200`，格式如下：

```json
{"feature":"work_week_summary","text":"本周累计工作 42 小时，比上周多 3 小时。","request_id":"示例请求编号"}
```

失败响应包含 `error.code` 和 `request_id`。Nginx 在代理前拦截的请求可能只返回 HTTP 状态。

| HTTP | 错误码 | 含义 |
| --- | --- | --- |
| 400 | `invalid_json` / `invalid_request` / `unknown_feature` / `invalid_input` | 检查请求格式和功能参数 |
| 401 | `unauthorized` | 检查服务的内测凭证 |
| 411 / 413 / 415 | `length_required` / `body_too_large` / `unsupported_media_type` | 使用 4 KiB 以内的 JSON 请求体 |
| 429 | `rate_limited` | 达到服务调用限额 |
| 502 | `provider_auth_failed` / `provider_error` | 检查腾讯云 Key、套餐地域或上游状态 |
| 503 | `provider_not_configured` / `provider_busy` / `busy` | 配置缺失，或上游、本服务暂时繁忙 |
| 504 | `provider_timeout` | 上游请求超时 |

收到 `Retry-After` 时，可等待指定秒数后由用户重试。服务对上游调用设置全局限额，每滚动一分钟最多 10 次，每滚动 24 小时最多 100 次，同时最多 4 次。计数保存在进程内，重启后重新计算。应用日志仅记录上游错误类型、状态和请求编号，业务请求正文和凭证不入日志。

## 扩展与部署

新增功能时，在 [service.py](service.py) 的 `FEATURES` 中注册功能名和输入转换函数。每项功能定义自己的输入校验和提示词，App 复用同一个 HTTP 接口。模型和腾讯云地址可在服务器配置中调整。

从项目根目录重新部署：

```bash
set -o pipefail
COPYFILE_DISABLE=1 tar -C Server/niuma-ai -cf - \
  service.py niuma-ai.env.example niuma-ai.service niuma-ai.nginx.conf install.sh |
  ssh root@111.228.10.63 'set -eu; stage=$(mktemp -d); trap "rm -rf -- \"$stage\"" EXIT; tar -xf - -C "$stage"; bash "$stage/install.sh"'
```

安装会保留已有的 API Key 和内测凭证。可以在本机运行 `cd Server/niuma-ai && python3 -B -m unittest -v` 测试接口和模拟的模型响应。
