# 风信子 · 多端学生课堂客户端（1.1.3-Preview 单机版）

一个面向学生的多端课堂辅助客户端，当前适配雨课堂（RainClassroom），包含 Android、iOS/iPadOS、HarmonyOS 三端源码。

本分支是 **1.1.3-Preview 单机版**：所有登录、签到、课件与答题均在本机直连官方接口完成，不包含任何云端 Cookie 共享、遥测上报、云端 AI 辅助或自建服务器配置。

- Android：Java + 原生 Activity，`minSdk 31 / targetSdk 35`，`applicationId` 为 `com.hyacinthus.rainclassroom`（Java 包名为 `io.github.rainstudent`），版本 `1.1.3-preview`（versionCode 6）
- iOS/iPadOS：SwiftUI，最低 iOS 17.6，Bundle ID `com.hyacinthus.rainclassroom`
- HarmonyOS：ArkTS + ArkUI，最低 HarmonyOS 5.0（API 12），Bundle ID `com.hyacinthus.hmos`

> 本项目仅用于个人学习与技术研究。请不要用于代签、伪造考勤等行为。

## 功能（单机版）

| 功能 | Android | iOS | HarmonyOS |
|---|:--:|:--:|:--:|
| 扫码登录、多账号切换 | ✅ | ✅ | ✅ |
| 手机号 + 验证码 / 手机号 + 密码登录 | 代码内置（入口隐藏） | ✅ | ✅ |
| 课堂列表、签到（`source:21`） | ✅ | ✅ | ✅ |
| 巡课入口签到（`source:91/92`） | ✅ | ✅ | ✅ |
| 本机自动签到（页面挂起/后台前台服务继续执行） | ✅ | — | — |
| 动态码扫码签到（扫码弹窗支持横竖屏切换） | ✅ | ✅ | ✅ |
| 课件实时跟随（WebSocket `slidenav`） | ✅ | ✅ | ✅ |
| 课件全览、图片预缓存（12h / 约 300 张） | ✅ | ✅ | ✅ |
| 随堂答题：单选 / 多选 / 填空 / 主观 | ✅ | ✅ | ✅ |
| 收题/超时补交（`/problem/retry`） | ✅ | ✅ | ✅ |
| 位置签到（经纬度 + 范围校验，实验性） | ✅ | ✅ | ✅ |
| 课件导出 PDF | ✅ | ✅ | ✅ |
| 离线查看已缓存课件 | ✅ | ✅ | ✅ |
| 官方网页查看与网页图片合成 PDF | ✅ | — | — |

## 目录结构

```
android-client/   Android 源码（Gradle / AGP）
ios-client/       iOS SwiftUI 工程（XcodeGen）
harmony-client/   HarmonyOS ArkTS 工程（DevEco Studio / hvigor）
.github/          GitHub Actions（iOS 未签名 IPA 构建）
```

## 构建

### Android（Windows）

工具链：Android SDK（`build-tools/35.0.0` + `platforms/android-35`）+ JDK 17。

```powershell
cd android-client
.\gradlew.bat assembleRelease
```

产物：`android-client/app/build/outputs/apk/release/app-release.apk`。

> 如需签名，在 `android-client/keystore.properties` 中配置自己的密钥库；未配置时 release 为未签名包。`build-debug.ps1` / `build-release.ps1` 为早期无 Gradle 直编脚本，仍可使用。

### iOS（macOS）

需要 Xcode 15+ 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
cd ios-client
xcodegen generate
xcodebuild -project Hyacinthus.xcodeproj -scheme Hyacinthus \
  -sdk iphoneos -configuration Release -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p Payload && cp -R build/Build/Products/Release-iphoneos/Hyacinthus.app Payload/
zip -qr Hyacinthus-unsigned.ipa Payload
```

### HarmonyOS（Windows / macOS）

需要 DevEco Studio 26.0+（自带 HarmonyOS SDK 与 hvigor）。

```powershell
$env:DEVECO_SDK_HOME = '<DevEco Studio SDK 路径>'
cd harmony-client
& '<DevEco Studio 安装目录>\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`。

## 协议与实现要点

- 签到：`POST /api/v3/lesson/checkin`（`{"lessonId","source":21,"joinIfNotIn":true}`），响应头 `Set-Auth`
- 课堂列表：`GET /api/v3/classroom/on-lesson`
- 课件：`GET /api/v3/lesson/presentation/fetch?presentation_id=`
- 答题：`POST /api/v3/lesson/problem/answer`，失败走 `/api/v3/lesson/problem/retry`
- 位置签到：`/api/v3/lesson/location-checkin/{teacher-state,eligibility,preview,submit}`
- WebSocket：`wss://www.yuketang.cn/wsapp/`，`hello` / `xintiao` / `slidenav`
- 必需 Cookie：`sessionid`、`sid`、`csrftoken`、`django_language`

## 许可

本项目以 [GNU Affero General Public License v3.0](LICENSE)（AGPL-3.0）开源，Copyright (C) 2026 Hyacinthus Contributors。

- 你可以自由使用、修改、分发，但衍生作品必须继续以 AGPL-3.0 发布，并保留版权与许可声明；修改过的文件需标注更改
- 通过网络向用户提供服务时，必须按 AGPL-3.0 第 13 条向使用者提供对应源码
- 不提供任何担保，使用风险自负
- 相关平台名称与商标归其权利人所有；本项目为第三方非官方客户端，与其无任何关联
- 第三方组件（ZXing、AndroidX / CameraX / Material Components 等）仍遵循其各自的许可证
