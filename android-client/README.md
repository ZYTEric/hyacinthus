# 风信子（学生课堂客户端 Android · 1.1.3-Preview 单机版）

最低支持 Android 12（API 31），目标 API 35。应用包名为 `com.hyacinthus.rainclassroom`（Java 命名空间仍为 `io.github.rainstudent`），应用名为「风信子」，当前版本 `1.1.3-preview`（versionCode 6）。

单机版不连接任何第三方服务器，不包含云端 Cookie 共享、遥测上报或云端 AI 辅助；所有功能均在本机直连雨课堂官方接口完成。

## 使用

界面采用 Material 3 风格：Android 12 及以上读取系统动态取色生成配色，低版本使用内置配色；暗色模式使用灰色背景而非纯黑。应用跟随系统的旋转与方向锁定，不强制任何方向。

1. **登录**：底部「设置」→「扫码登录」，用微信扫码完成官方 App 登录。支持保存多个账号并切换；会话保存在本机，退出登录会清除本机会话与网页 Cookie。
2. **上课**：显示正在授课的课堂卡片，可「进入课堂」「仅签到」「位置签到（实验性）」或打开网页。
   - 动态二维码课堂会弹出内嵌相机预览的扫码框；旋转屏幕不会中断扫码，支持点按对焦与双指缩放。
   - 扫码框底部提供「使用巡课签到」，可免动态码以巡课入口（source=91/92）直接写入考勤名单；教师端会标注为「巡课」。
   - **自动签到**：在「设置 → 课堂签到」开启后，本机以前台服务持续检测进行中的课堂，按设定延迟（25–90 秒）自动以巡课入口签到；页面挂起、锁屏或退到后台仍会执行，通知栏会显示常驻通知。每节课每个账号只尝试一次，默认关闭。
   - 「进入课堂」可全屏查看课件、自动跟随老师翻页、左滑/右滑手动翻页并暂停跟随、点击课件页隐藏/显示工具栏、长按保存到相册或分享当前页、导出整份 PDF。
3. **课堂答题**：按「待答题目列表」展示多道题，含独立倒计时、图片题干显示与 PDF 解析；支持单选/多选/投票/填空/主观题。老师收题后保留补答入口，提交失败或已收题时自动走官方补交给通道 `/api/v3/lesson/problem/retry`；老师延长作答时间时倒计时自动恢复。
4. **课件**：列出已缓存课件（保留 12 小时、最多 5 节），可离线查看、导出 PDF 或单份删除；进入课堂后会后台预缓存整套课件。
5. **网页**：顶部操作条提供「查看或编辑 URL」「在外部浏览器中打开」「导出为 PDF」；网页内可选取已加载图片或从相册导入图片，按队列表合成 PDF（最多 80 页），工具面板自适应横竖屏。
6. **设置**：账号信息、登录/切换/退出、雨课堂节点、课堂签到（自动签到/巡课签到/延迟）、打开官方网页、清空课件缓存。

## 构建

使用 JDK 17、Android SDK 35 与 Gradle 8.9：

```powershell
cd android-client
.\gradlew.bat assembleDebug
.\gradlew.bat assembleRelease
```

产物：`app/build/outputs/apk/release/app-release.apk`。

发布签名从源码目录外的 `keystore.properties` 读取（参考 `build-release.ps1`）；不要把密钥库或口令提交到仓库。

## 源码入口

| 文件 | 职责 |
| --- | --- |
| `HomeActivity.java` | Material 3 外壳：上课 / 课件 / 设置；自动签到开关与巡课签到 |
| `AutoSignService.java` | 自动签到前台服务：页面挂起/后台按延迟执行巡课签到 |
| `YktLogin.java`、`QrLoginDialog.java` | 官方 App 扫码登录、多账号保存 |
| `RainClassroom.java` | 课堂发现、签到（21 / 91 / 92）、课件列表与拉取 |
| `LessonActivity.java` | 横屏课件查看器、跟随翻页、手势、答题与补交、PDF 导出 |
| `QrScanDialog.java` | 动态码扫码弹窗、旋转适配、本机 ticket 签到、巡课入口 |
| `YktSocket.java` | 课堂 WebSocket、心跳与自动重连 |
| `GeoCheckin.java`、`GeoCheckinActivity.java` | 位置签到 |
| `SlidePdf.java` | 图片读取与纯图 PDF 生成 |
| `MainActivity.java` | 官方网页与网页图片转 PDF |
