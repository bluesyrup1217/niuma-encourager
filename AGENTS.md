# 本机交付

用户已授权本项目的本机更新。每次修改应用并通过构建和相关检查后，使用 ./install.sh --no-build 安装已验证的构建产物到 /Applications，退出旧版并启动新版。交付前确认启动的是新安装的应用。

# AI 服务接入

新增 AI 功能时，App 统一调用 `POST https://111.228.10.63/niuma-ai/v1/run`。请求头使用 `Content-Type: application/json` 和 `Authorization: Bearer <NIUMA_AI_ACCESS_TOKEN>`。请求体由 `feature` 和 `input` 组成，成功响应包含 `feature`、`text` 和 `request_id`。处理失败时先判断 HTTP 状态，再读取可用的 `error.code` 和 `request_id`。

现有功能 `work_week_summary` 的请求示例：

```json
{
  "feature": "work_week_summary",
  "input": {
    "current_week": {"days_worked": 5, "work_minutes": 2520, "overtime_minutes": 120},
    "previous_week": {"days_worked": 5, "work_minutes": 2340, "overtime_minutes": 60}
  }
}
```

本周使用截至当前的打卡汇总，上周使用完整一周的汇总。天数和分钟数均为整数，总工时包含加班。App 在本机完成统计，用户确认后只发送该功能需要的汇总字段。

服务器配置位于 `/etc/niuma-ai/niuma-ai.env`。腾讯云 TokenHub API Key 填入 `TOKENHUB_API_KEY`，模型为 `deepseek/deepseek-flash`，`TOKENHUB_CHAT_URL` 按套餐开通地域配置。改完运行 `sudo systemctl restart niuma-ai`。腾讯云 Key 仅保存在服务器，`NIUMA_AI_ACCESS_TOKEN` 是独立的内测凭证，避免写入源码或随公开安装包分发。

新增功能在 [service.py](Server/niuma-ai/service.py) 的 `FEATURES` 中注册，分别定义输入校验和提示词，继续复用同一个 HTTP 入口。可运行 `(cd Server/niuma-ai && python3 -B -m unittest -v)` 做本机检查。`GET https://111.228.10.63/niuma-ai/health` 检查服务进程，填入 Key 后用生成接口验证模型调用。完整的 `curl` 示例、错误码和部署命令见 [AI 服务文档](Server/niuma-ai/README.md)。
