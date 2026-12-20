import SwiftUI

struct ActiveLesson: Identifiable, Hashable {
    var id: String { entry.lessonId }
    var lesson: Lesson
    var entry: LessonEntry

    static func == (left: ActiveLesson, right: ActiveLesson) -> Bool {
        left.id == right.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct LessonsView: View {
    @EnvironmentObject private var app: AppState
    @State private var active: ActiveLesson?
    @State private var geo: ActiveLesson?
    @State private var alertMessage: String?
    @State private var signingLesson: String?
    @State private var scanTarget: Lesson?
    @State private var scanEntry: LessonEntry?
    @State private var scanStatus = "对准屏幕上的动态二维码"
    @State private var scanning = false
    @State private var lastScannedCode = ""
    @State private var qrRounds = 0
    @State private var checkedInLesson: Lesson?
    @State private var pendingPatrolLesson: Lesson?
    /// 普通签到成功后提示「仍要扫码签到」。
    @State private var checkinResultLesson: Lesson?
    /// 巡课签到成功后提示「进入课堂 / 仍要扫码签到」。
    @State private var patrolResult: ActiveLesson?
    /// 30 秒扫码中继窗口；为空表示这一轮还没开窗。
    @State private var windowId = ""
    private let maxQrRounds = 6
    /// 同一个未签账号连续扫满 3 轮仍未签上即熔断，避免被异常账号拖住。
    private let fuseRounds = 3

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("正在上课")
                            .font(.system(size: 22, weight: .bold))
                        Spacer()
                        Button("刷新") {
                            Task { await app.refreshLessons() }
                        }
                        .font(.system(size: 14, weight: .medium))
                    }
                    .padding(.top, 8)

                    Text(app.statusText.isEmpty ? "正在读取登录状态…" : app.statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.onSurfaceVariant)

                    if let account = app.active {
                        Text("\(account.display) · \(account.uid)")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }

                    if app.busy {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }

                    ForEach(app.lessons) { lesson in
                        Card {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(lesson.title)
                                    .font(.system(size: 17, weight: .semibold))
                                Text(lesson.id)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        Button(signingLesson == lesson.id ? "签到中…" : "进入课堂") {
                                            Task { await enter(lesson) }
                                        }
                                        .buttonStyle(FilledButtonStyle())
                                        .disabled(app.busy || signingLesson != nil)

                                        Button("仅签到") {
                                            Task { await signIn(lesson) }
                                        }
                                        .buttonStyle(TonalButtonStyle())
                                        .disabled(app.busy || signingLesson != nil)

                                        Button("位置签到（实验性）") {
                                            Task { await openGeo(lesson) }
                                        }
                                        .buttonStyle(TonalButtonStyle())
                                        .disabled(app.busy || signingLesson != nil)
                                    }
                                }
                            }
                        }
                    }

                    if app.lessons.isEmpty && !app.busy {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("没有进行中的课堂")
                                    .font(.system(size: 16, weight: .semibold))
                                Text("请确认已扫码登录，且老师已经开始授课。")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationDestination(item: $active) { item in
                LessonView(lesson: item.lesson, entry: item.entry, offline: false)
                    .environmentObject(app)
            }
            .sheet(item: $geo) { item in
                GeoCheckinView(lesson: item.lesson, entry: item.entry)
                    .environmentObject(app)
            }
            .sheet(item: $scanTarget) { lesson in
                QRScannerView(title: "扫码签到", status: scanStatus,
                              onCode: { code in handleScan(code, lesson: lesson) },
                              onClose: { closeScan() },
                              onPatrol: {
                                  scanTarget = nil
                                  pendingPatrolLesson = lesson
                              })
            }
            // iPad 上 confirmationDialog 会退化成顶部一条很窄的气泡，这里统一用 alert。
            .alert("已签到", isPresented: Binding(
                get: { checkedInLesson != nil },
                set: { if !$0 { checkedInLesson = nil } }
            )) {
                Button("仍要扫码签到") {
                    if let lesson = checkedInLesson { openScan(lesson) }
                }
                Button("知道了", role: .cancel) { checkedInLesson = nil }
            } message: {
                Text("云端已为当前账号完成签到。")
            }
            .alert("签到结果", isPresented: Binding(
                get: { checkinResultLesson != nil },
                set: { if !$0 { checkinResultLesson = nil } }
            )) {
                Button("仍要扫码签到") {
                    let lesson = checkinResultLesson
                    checkinResultLesson = nil
                    if let lesson { openScan(lesson) }
                }
                Button("知道了", role: .cancel) { checkinResultLesson = nil }
            } message: {
                Text("雨课堂已接受签到请求，可以在教师名单核对考勤。")
            }
            .alert("已通过巡课入口签到", isPresented: Binding(
                get: { patrolResult != nil },
                set: { if !$0 { patrolResult = nil } }
            )) {
                Button("仍要扫码签到") {
                    let item = patrolResult
                    patrolResult = nil
                    if let item { openScan(item.lesson) }
                }
                Button("进入课堂") {
                    let item = patrolResult
                    patrolResult = nil
                    active = item
                }
            } message: {
                Text("已以「巡课」身份写入考勤名单，可进入课堂，或仍用二维码扫码签到。")
            }
            .task {
                if app.lessons.isEmpty { await app.refreshLessons() }
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
        .overlay { patrolConfirmOverlay }
    }

    /// 巡课签到确认弹窗：按钮统一白色文字，避免系统取消按钮的灰色文字看起来像不可点。
    @ViewBuilder
    private var patrolConfirmOverlay: some View {
        if let lesson = pendingPatrolLesson {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { pendingPatrolLesson = nil }
                VStack(spacing: 14) {
                    Text("使用巡课入口签到")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("会以「巡课」身份写入考勤名单，教师端显示为巡课。确定现在签到吗？")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("取消") { pendingPatrolLesson = nil }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.white.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Button("签到") {
                            pendingPatrolLesson = nil
                            Task { await patrolSign(lesson) }
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.white.opacity(0.22),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(20)
                .frame(maxWidth: 380)
                .background(Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.96),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.5)
                )
                .padding(.horizontal, 24)
            }
            .transition(.opacity)
        }
    }

    private func enter(_ lesson: Lesson) async {
        guard let account = app.active else {
            alertMessage = "请先在设置里扫码登录"
            return
        }
        signingLesson = lesson.id
        defer { signingLesson = nil }
        app.busy = true
        do {
            var entry = try await YktAPI.shared.enterLesson(lesson, account: account)
            let presentation = try? await YktAPI.shared.presentation(
                id: entry.activePresentationId, entry: entry, account: account)
            entry.presentation = presentation
            active = ActiveLesson(lesson: lesson, entry: entry)
        } catch YktError.dynamicQr {
            openScan(lesson)
        } catch {
            alertMessage = error.localizedDescription
        }
        app.busy = false
    }

    private func signIn(_ lesson: Lesson) async {
        guard let account = app.active else {
            alertMessage = "请先在设置里扫码登录"
            return
        }
        signingLesson = lesson.id
        defer { signingLesson = nil }
        if let checkin = try? await CloudClient.shared.lastCheckin(uid: account.uid),
           checkin.ok, checkin.classroomId == lesson.id,
           Date().timeIntervalSince1970 * 1000 - Double(checkin.at) < 15 * 60 * 1000 {
            checkedInLesson = lesson
            return
        }
        do {
            _ = try await YktAPI.shared.enterLesson(lesson, account: account)
            checkinResultLesson = lesson
        } catch YktError.dynamicQr {
            openScan(lesson)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func openScan(_ lesson: Lesson) {
        scanEntry = nil
        scanning = false
        lastScannedCode = ""
        qrRounds = 0
        windowId = ""
        scanStatus = "对准屏幕上的动态二维码"
        scanTarget = lesson
        // 在打开取景框之前预同步课堂池：动态码只有约 8 秒有效，
        // 绝不能等到扫到码之后再发同步请求，否则会白白耗掉有效窗口。
        Task { await app.presync(lesson) }
    }

    private func closeScan() {
        let entry = scanEntry
        let lesson = scanTarget
        scanTarget = nil
        scanning = false
        if entry != nil, let lesson {
            finishScan(lesson: lesson)
        } else {
            scanEntry = nil
        }
    }

    private func handleScan(_ code: String, lesson: Lesson) {
        guard let account = app.active, !scanning else { return }
        guard code.contains("/api/v3/lesson/check-in/dynamic-qr-code"),
              code != lastScannedCode else { return }
        lastScannedCode = code
        scanning = true
        scanStatus = "签到中…"
        let openId = windowId
        let scanStarted = Date().timeIntervalSince1970 * 1000
        Task {
            let uid = account.uid
            let registered = CloudClient.shared.registered(uid)
            // 第一次扫码开窗，之后每次二维码刷新都推进同一个 30 秒窗口，
            // 让云端用新码继续补签尚未签到的账号。
            var window: CloudScanWindow?
            var sessionId = openId
            for attempt in 0..<2 where window == nil {
                do {
                    if sessionId.isEmpty {
                        let result = try await CloudClient.shared.startScanWindow(
                            uid: uid, classroomId: lesson.id, poolId: lesson.classroomId,
                            qrContent: code)
                        window = result.window
                        sessionId = result.window.sessionId
                    } else {
                        let result = try await CloudClient.shared.pushScanWindow(
                            uid: uid, sessionId: sessionId, qrContent: code)
                        window = result.window
                        sessionId = result.window.sessionId
                    }
                } catch {
                    // 窗口可能刚好过期：清掉 ID 后重开一个，别让这一轮白扫。
                    if attempt == 0 { sessionId = "" }
                }
            }
            // 本机账号没进云端代签池时，服务端不会给它签，必须自己直接签；
            // 必须在轮询前立刻签，否则会拖过二维码 8 秒有效期。
            var localEntry: LessonEntry?
            if !registered {
                localEntry = try? await YktAPI.shared.joinByDynamicQr(account: account, qrContent: code)
            }
            if var current = window {
                for _ in 0..<8 {
                    // 最近一次云端任务还在跑时不提前判断完成，等它把今轮账号结算完。
                    if current.expiresInMs <= 0 || !current.running { break }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard let next = try? await CloudClient.shared.scanWindow(
                        uid: uid, sessionId: current.sessionId) else { break }
                    current = next
                }
                window = current
            }
            let total = window?.total ?? 0
            let remaining = window?.remaining ?? -1
            let expiresInMs = window?.expiresInMs ?? 0
            let allDone = window != nil && !(window?.running ?? false) && (total == 0 || remaining <= 0)
            if window == nil, localEntry == nil {
                // 云端不可用或窗口查询失败：本机兜底签到
                localEntry = try? await YktAPI.shared.joinByDynamicQr(account: account, qrContent: code)
            }
            let fallbackEntry = window == nil ? localEntry : nil
            let nextRounds = qrRounds + 1
            let fused = !allDone && fallbackEntry == nil && nextRounds >= fuseRounds
            var selfOk = false
            if fused {
                if let session = window?.sessionId, !session.isEmpty {
                    await CloudClient.shared.closeScanWindow(uid: uid, sessionId: session)
                }
                if let mine = try? await CloudClient.shared.lastCheckin(uid: uid),
                   mine.ok || mine.ignored, Double(mine.at) >= scanStarted - 120_000 {
                    selfOk = true
                }
            }
            // 与 Android 一致：熔断且本机还没签上时，若开启了巡课签到则兜底入课。
            var patrolEntry: LessonEntry?
            if fused, !selfOk, SignPrefs.patrol(uid) {
                await MainActor.run { scanStatus = "正在通过巡课签到入课…" }
                patrolEntry = try? await YktAPI.shared.checkInByPatrol(lessonId: lesson.id,
                                                                      account: account)
            }
            await MainActor.run {
                windowId = fused ? "" : (window?.sessionId ?? "")
                if allDone {
                    if let localEntry { scanEntry = localEntry }
                    scanStatus = "扫码完成"
                    finishScan(lesson: lesson)
                    return
                }
                if let fallbackEntry {
                    scanEntry = fallbackEntry
                    scanStatus = "扫码完成"
                    finishScan(lesson: lesson)
                    return
                }
                scanning = false
                qrRounds = nextRounds
                if fused {
                    if selfOk {
                        scanStatus = "扫码完成"
                        finishScan(lesson: lesson)
                    } else if let patrolEntry {
                        scanEntry = patrolEntry
                        scanStatus = "已通过巡课签到入课"
                        finishScan(lesson: lesson)
                    } else {
                        scanStatus = "扫码窗口已关闭，可进入课堂"
                    }
                    return
                }
                let canRetry = expiresInMs > 0 && qrRounds < maxQrRounds
                scanStatus = canRetry
                    ? "已识别二维码，请继续对准屏幕等待下一张"
                    : "本轮扫码已结束，可进入课堂"
            }
        }
    }

    /// 以巡课入口签到（source=91/92 免动态码），成功后直接进入课堂。
    private func patrolSign(_ lesson: Lesson) async {
        guard let account = app.active else {
            alertMessage = "请先在设置里扫码登录"
            return
        }
        signingLesson = lesson.id
        defer { signingLesson = nil }
        do {
            var entry = try await YktAPI.shared.checkInByPatrol(lessonId: lesson.id, account: account)
            if entry.lessonToken.isEmpty {
                try? await YktAPI.shared.refreshTokens(&entry, account: account)
            }
            if entry.presentation == nil, !entry.activePresentationId.isEmpty,
               let loaded = try? await YktAPI.shared.presentation(
                   id: entry.activePresentationId, entry: entry, account: account) {
                entry.presentation = loaded
            }
            await app.refreshLessons()
            patrolResult = ActiveLesson(lesson: lesson, entry: entry)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    private func finishScan(lesson: Lesson) {
        guard let account = app.active else { return }
        let entry = scanEntry
        scanEntry = nil
        scanTarget = nil
        scanning = false
        Task {
            var ready = entry
            if ready == nil {
                ready = try? await YktAPI.shared.enterLesson(lesson, account: account)
            }
            guard let ready else {
                await MainActor.run {
                    alertMessage = "已签到，请回到列表重新进入课堂"
                }
                await app.refreshLessons()
                return
            }
            await MainActor.run {
                active = ActiveLesson(lesson: lesson, entry: ready)
            }
        }
    }

    private func openGeo(_ lesson: Lesson) async {
        guard let account = app.active else {
            alertMessage = "请先在设置里扫码登录"
            return
        }
        signingLesson = lesson.id
        defer { signingLesson = nil }
        do {
            let entry = try await YktAPI.shared.enterLesson(lesson, account: account)
            geo = ActiveLesson(lesson: lesson, entry: entry)
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}
