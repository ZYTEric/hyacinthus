# 风信子自建云端服务（Node.js ESM）

用于「多账号 Cookie 加密托管 + 动态二维码统一签到 + 云端 AI 辅助」的可选自建后端。
仓库不内置任何线上服务地址、管理员口令或第三方 Cookie；以下配置均由部署者自行提供。

> 请只托管你本人或已明确授权的账号，并遵守所在学校与雨课堂的使用规定。不要把服务端明文暴露在公网。

## 目录

```
server/
├─ server.mjs              核心 HTTP 服务：账号登记、Cookie 加密存储、扫码代签、扫码中继窗口、Cookie 健康检查、遥测/OTA 接口
├─ ai/
│  ├─ gateway.mjs          AI 网关：授权 grant、并发队列、题目推荐、SSE 流式输出
│  ├─ provider.mjs         AI 提供方：mock / soutijiang / OpenAI 兼容接口（vLLM 等）
│  └─ search.mjs           可选 SearXNG 检索客户端
└─ searxng/                可选的 SearXNG 配置示例
```

运行时仅依赖 Node.js 内置模块，需要 **Node.js 20+**（使用 `node:` 前缀与 `AbortSignal.any`）。

## 快速开始

```bash
cd server
umask 077

export ADMIN_TOKEN="$(openssl rand -base64 24)"   # 管理员口令；未设置时会生成到 data/admin.token
export COOKIE_KEY="$(openssl rand -hex 32)"       # 32 字节密钥（64 位 hex）；丢失后已保存 Cookie 无法解密
export HOST=127.0.0.1
export PORT=8788
export TRUST_PROXY=1          # 仅在 nginx/caddy 等反向代理之后设置为 1
export AI_PROVIDER=mock       # 先跑通签到可用 mock；配置 AI 见下文

node server.mjs
```

验证：

```bash
curl http://127.0.0.1:8788/health
# {"ok":true}
```

生产环境请使用 HTTPS 反向代理（如 nginx `listen 443 ssl` / 自定义端口 TLS）转发到 `127.0.0.1:PORT`，
`server.mjs` 默认只监听本机；`TRUST_PROXY=1` 时按 `X-Forwarded-For` 第一段作为客户端 IP，代理必须覆盖该请求头。

## 运行时数据

全部位于 `server/data/`（已加入 `.gitignore`，不要提交或公开）：

- `store.json`：账号信息、AES-256-GCM 加密后的 Cookie、AI grant、设备重置冷却等
- `cookie.key`：未通过 `COOKIE_KEY` 指定时自动生成的 32 字节密钥
- `admin.token`：未通过 `ADMIN_TOKEN` 指定时自动生成的管理员口令
- `ota/`、`telemetry/`：可选 OTA 与遥测数据
- `ai-backend.json`、`dxtj-cookie.txt`：可选 AI 提供方与第三方解题服务 Cookie

## 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8788` | 监听地址与端口 |
| `ADMIN_TOKEN` | 自动生成到 `data/admin.token` | 管理员口令（请求头 `X-Admin-Token`） |
| `COOKIE_KEY` | 自动生成到 `data/cookie.key` | Cookie 加密密钥，64 位 hex，必须跨重启保持一致 |
| `TRUST_PROXY` | 空 | 置 `1` 时信任反向代理传入的 `X-Forwarded-For` |
| `CONCURRENCY` | `16` | 单个扫码任务内的并发数 |
| `UPSTREAM_MAX` / `UPSTREAM_QUEUE_MAX` | `24` / `400` | 全局对上游并发上限与排队上限 |
| `VERIFY_WINDOW_MS` | `7000` | 单个动态码的验证窗口（毫秒） |
| `FETCH_TIMEOUT_MS` | `6000` | 单次上游请求超时（毫秒） |
| `COOKIE_CHECK_INTERVAL_MS` | 5 分钟 | 定时核验共享 Cookie 的间隔（最小 60 秒） |
| `YKT_BASE` | `https://www.yuketang.cn` | 上游地址（一般不改） |
| `AI_PROVIDER` | `mock` | `mock` / `soutijiang` / OpenAI 兼容模式（如 `openai`） |
| `AI_BASE_URL` / `AI_MODEL` / `AI_API_KEY` | 空 | OpenAI 兼容接口地址、模型名与密钥 |
| `AI_CONCURRENCY` / `AI_QUEUE_MAX` / `AI_MIN_INTERVAL_MS` / `AI_GRANT_TTL_MS` | `2` / `24` / `1500` / 3 小时 | AI 队列、限速与权限有效期 |
| `AI_PERSISTENT_USERS` / `AI_OPEN` | 空 | 管理员常驻白名单（逗号分隔 uid）或 `AI_OPEN=1` 全开放 |
| `DXTJ_COOKIE` 或 `DXTJ_COOKIE_FILE` | `data/dxtj-cookie.txt` | `soutijiang` 模式使用的第三方登录态 Cookie |
| `DXTJ_BASE` / `DXTJ_VERSION` / `DXTJ_OS` / `DXTJ_UA` | 内置默认 | 第三方解题服务协议参数，可按需覆盖 |
| `AI_INSECURE` / `AI_HOST_HEADER` / `AI_TIMEOUT_MS` | 空 / 空 / `90000` | 自签 HTTPS、Host 头覆盖与超时 |
| `SEARXNG_URL` / `SEARXNG_LIMIT` / `SEARXNG_LANGUAGE` / `SEARXNG_TIMEOUT_MS` | 空 / `4` / `zh-CN` / `8000` | 可选检索增强；需在 SearXNG 中启用 JSON 输出 |

## 客户端接入

- 客户端「设置」里填写你的服务地址（例如 `https://your-domain.example`）。Android 开源自建版（`oss` flavor）内置了「自建服务」地址设置；iOS / HarmonyOS 可在构建前放置本地私有配置文件（均已被 `.gitignore` 忽略）：
  - iOS：`ios-client/Sources/CloudConfig.plist` → `domain` 字段填写你的地址
  - HarmonyOS：`harmony-client/entry/src/main/resources/rawfile/cloud.json` → `{"domain":"https://your-domain.example","fallback":""}`
- 客户端首次开启「云端共享」会通过 `/api/users/self-register` 用该 Cookie 向上游核实归属后登记，Cookie 仅在服务端加密保存。
- 如需手动登记账号，可使用管理员接口 `POST /api/users/register`（需要 `X-Admin-Token`）。

## 关于 AI 辅助

- `AI_PROVIDER=mock` 只用于联调，不产生真实答案。
- 使用共同题库/视觉搜题服务时，需自行配置第三方账号 Cookie，并遵守对方服务条款。
- 使用本地 vLLM 或任意 OpenAI 兼容接口时，设置 `AI_PROVIDER=openai`（或其它非 `mock`/`soutijiang` 值）与 `AI_BASE_URL`、`AI_MODEL`、`AI_API_KEY`。
- AI 答案仅供参考，存在答错、触发上游风控等风险；是否启用由部署者与使用者自行评估。
