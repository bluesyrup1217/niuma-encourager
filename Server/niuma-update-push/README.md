# 牛马鼓励器更新推送服务

为 macOS 客户端提供按架构和渠道划分的实时 SSE（Server-Sent Events）新版本发布通知。服务由 `niuma-update-push.service` 托管，监听 `127.0.0.1:18793`，经 Nginx HTTPS 对外提供只读事件流。

## 接口

- `GET https://111.228.10.63/niuma-updates/push-health`
  返回 `{"status":"ok","subscribers":0}`，用于检查服务进程与当前在线客户端数。
- `GET https://111.228.10.63/niuma-updates/macos/{arm64|universal}/{preview|stable}/events`
  只读 SSE 事件流：
  - 连接建立后立即返回 `retry: 15000`，若该渠道存在已发布版本，下发一条 `event: latest` 快照。
  - 当 `./publish-update.sh` 激活新版本时，`Tools/receive-update.py` 通知本机 `POST http://127.0.0.1:18793/internal/notify`，服务立刻向对应 `(architecture, channel)` 的在线客户端广播 `event: update`。
  - 每 25 秒发送 `: keepalive` 心跳保活，同时每 5 秒轮询一次 `appcast.xml` 文件元信息作为兜底。
  - 推送仅作为触发指令，客户端收到后仍走 Sparkle EdDSA 签名校验下载安装。
- `POST http://127.0.0.1:18793/internal/notify`（仅本机回环访问，不经 Nginx 暴露）
  需要 `Authorization: Bearer <NIUMA_UPDATE_PUSH_SECRET>`，密钥保存在 `/etc/niuma-update-push/niuma-update-push.env`（`0600`）。

## 部署与测试

本机单元测试：

```bash
cd Server/niuma-update-push && python3 -B -m unittest -v
```

从项目根目录部署到服务器：

```bash
set -o pipefail
COPYFILE_DISABLE=1 tar -C Server/niuma-update-push -cf - \
  service.py niuma-update-push.env.example niuma-update-push.service niuma-update-push.nginx.conf install.sh |
  ssh root@111.228.10.63 'set -eu; stage=$(mktemp -d); trap "rm -rf -- \"$stage\"" EXIT; tar -xf - -C "$stage"; bash "$stage/install.sh"'
```

部署后可用 `curl` 验证：

```bash
curl -fsS https://111.228.10.63/niuma-updates/push-health
curl -N --max-time 5 https://111.228.10.63/niuma-updates/macos/arm64/preview/events
```
