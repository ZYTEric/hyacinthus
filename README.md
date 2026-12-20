# 风信子 · 多端学生课堂客户端（1.1.3）

一个面向学生的多端课堂辅助客户端，当前适配雨课堂（RainClassroom），包含 Android、iOS/iPadOS、HarmonyOS 三端源码，以及可选的自建云端服务端 `server/`。

本版本为 **1.1.3**：

- 客户端支持本机直连（签到、课件、答题、巡课签到、自动签到等）；
- 仓库同时开源了实际使用的自建服务端 `server/`：**多账号 Cookie 加密托管 + 动态二维码统一签到 + 云端 AI 辅助**；
- 仓库**不包含**任何线上服务器地址、管理员口令、Cookie、个人/学校信息或第三方 Token，需由使用者自行部署并配置服务地址。

- Android：Java + 原生 Activity，`minSdk 31 / targetSdk 35`，`applicationId` 为 `com.hyacinthus.rainclassroom`（Java 包名为 `io.github.rainstudent`），版本 `1.1.3`（versionCode 6）
- iOS/iPadOS：SwiftUI，最低 iOS 17.6，Bundle ID `com.hyacinthus.rainclassroom`
- HarmonyOS：ArkTS + ArkUI，最低 HarmonyOS 5.0（API 12），Bundle ID `com.hyacinthus.hmos`
- 服务端：Node.js ESM，需要 Node.js 20+，无第三方 npm 依赖

> 本项目仅用于个人学习与技术研究。请不要用于代签、伪造考勤等行为；使用云端共享与 AI 功能前请自行评估合规与风险。

## 功能

| 功能 | Android | iOS | HarmonyOS |
|---|:--:|:--:|:--:|
| 扫码登录、多账号切换 | ✅ | ✅ | ✅ |
| 手机号 + 验证码 / 手机号 + 密码登录 | 代码内置（入口隐藏） | ✅ | ✅ |
| 课堂列表、签到（`source:21`） | ✅ | ✅ | ✅ |
| 巡课入口签到（`source:91/92`） | ✅ | ✅ | ✅ |
| 本机自动签到（页面挂起/后台继续执行） | ✅ | ✅ | ✅ |
| 动态码扫码签到 | ✅ | ✅ | ✅ |
| 云端 Cookie 共享、多人动态码统一签到（需自建 `server/`） | ✅ | ✅ | ✅ |
| 云端 Cookie 健康检查与失效提醒（需自建 `server/`） | ✅ | ✅ | ✅ |
| 云端 AI 辅助答题（需自建 `server/` 与 AI 后端） | ✅ | ✅ | ✅ |
| 课件实时跟随（WebSocket `slidenav`） | ✅ | ✅ | ✅ |
| 课件全览、图片预缓存（12h / 约 300 张） | ✅ | ✅ | ✅ |
| 随堂答题：单选 / 多选 / 填空 / 主观 | ✅ | ✅ | ✅ |
| 收题/超时补交（`/problem/retry`） | ✅ | ✅ | ✅ |
| 位置签到（经纬度 + 范围校验，实验性） | ✅ | ✅ | ✅ |
| 课件导出 PDF | ✅ | ✅ | ✅ |
| 离线查看已缓存课件 | ✅ | ✅ | ✅ |
| 官方网页查看与网页图片合成 PDF | ✅ | — | — |

> 不部署服务端时，客户端会自动退化为纯本机功能；Android 也提供独立 `standalone` flavor 可构建完全不含云端代码的安装包。

## 目录结构

```
android-client/   Android 源码（Gradle / AGP）
ios-client/       iOS SwiftUI 工程（XcodeGen）
harmony-client/   HarmonyOS ArkTS 工程（DevEco Studio / hvigor）
server/           可选的 Node.js 自建云端服务（详见 server/README.md）
.github/          GitHub Actions（iOS 未签名 IPA 构建）
```

## 构建

### Android（Windows）

工具链：Android SDK（`build-tools/35.0.0` + `platforms/android-35`）+ JDK 17。

```powershell
cd android-client
.\gradlew.bat assembleOssDebug          # 开源自建版（在设置中填写自建服务地址）
.\gradlew.bat assembleStandaloneRelease # 纯单机版（移除云端功能）
```

- `oss`：开源自建版，默认版本，不内置服务地址，在应用「设置 → 自建服务」中填写。
- `standalone`：纯单机版，无云端共享/遥测/云端 AI。
- `full`：可选内置地址版：在本地 `android-client/keystore.properties` 中配置 `cloudDomain`（及可选 `cloudFallback`）后构建 `assembleFullRelease`，配置不入库。

> 如需签名，在 `android-client/keystore.properties` 中配置自己的密钥库；未配置时 release 为未签名包。

### iOS（macOS）

需要 Xcode 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。若要启用内置云端地址，创建本地私有的 `ios-client/Sources/CloudConfig.plist`（已被 `.gitignore` 忽略）：

```xml
<dict>
  <key>domain</key><string>https://your-domain.example</string>
  <key>fallback</key><string></string>
</dict>
```

```bash
cd ios-client
xcodegen generate
xcodebuild -project Hyacinthus.xcodeproj -scheme Hyacinthus \
  -sdk iphoneos -configuration Release -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

### HarmonyOS（Windows / macOS）

需要 DevEco Studio（自带 HarmonyOS SDK 与 hvigor）。若要启用内置云端地址，创建本地私有的 `harmony-client/entry/src/main/resources/rawfile/cloud.json`（已被 `.gitignore` 忽略）：

```json
{"domain":"https://your-domain.example","fallback":""}
```

```powershell
$env:DEVECO_SDK_HOME = '<DevEco Studio SDK 路径>'
cd harmony-client
& '<DevEco Studio 安装目录>\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon
```

## 自建云端服务

仓库根目录的 `server/` 是实际可运行的服务端代码，包含账号登记与 Cookie AES-256-GCM 加密存储、动态码批量代签、扫码中继窗口、Cookie 健康检查、AI 授权网关与题目推荐等。快速体验：

```bash
cd server
umask 077
export ADMIN_TOKEN="$(openssl rand -base64 24)"
export COOKIE_KEY="$(openssl rand -hex 32)"
export HOST=127.0.0.1 PORT=8788 TRUST_PROXY=1
export AI_PROVIDER=mock
node server.mjs
```

- 生产环境请通过 HTTPS 反向代理暴露服务，**不要**把明文端口直接开放到公网；
- `server/data/` 保存加密 Cookie、密钥与任务数据，已被 `.gitignore` 忽略，不要提交或公开；
- 更完整的环境变量、AI 后端配置与接口说明见 [`server/README.md`](server/README.md)。

## 协议与实现要点

- 签到：`POST /api/v3/lesson/checkin`（`{"lessonId","source":21,"joinIfNotIn":true}`），响应头 `Set-Auth`
- 课堂列表：`GET /api/v3/classroom/on-lesson`
- 课件：`GET /api/v3/lesson/presentation/fetch?presentation_id=`
- 答题：`POST /api/v3/lesson/problem/answer`，失败走 `/api/v3/lesson/problem/retry`
- 位置签到：`/api/v3/lesson/location-checkin/{teacher-state,eligibility,preview,submit}`
- WebSocket：`wss://www.yuketang.cn/wsapp/`，`hello` / `xintiao` / `slidenav`
- 必需 Cookie：`sessionid`、`sid`、`csrftoken`、`django_language`
- 自建服务端：`GET /health`、`POST /api/users/self-register`、`POST /api/qr`、`POST /api/scan-session`、`/api/ai/*` 等

## 许可

本项目以 [GNU Affero General Public License v3.0](LICENSE)（AGPL-3.0）开源，Copyright (C) 2026 Hyacinthus Contributors。

- 你可以自由使用、修改、分发，但衍生作品必须继续以 AGPL-3.0 发布，并保留版权与许可声明；修改过的文件需标注更改
- 通过网络向用户提供服务时，必须按 AGPL-3.0 第 13 条向使用者提供对应源码
- 不提供任何担保，使用风险自负
- 相关平台名称与商标归其权利人所有；本项目为第三方非官方客户端，与其无任何关联
- 第三方组件（ZXing、AndroidX / CameraX / Material Components 等）仍遵循其各自的许可证
