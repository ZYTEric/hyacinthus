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
    @State private var pendingPatrolLesson: Lesson?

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
            .alert("使用巡课入口签到", isPresented: Binding(
                get: { pendingPatrolLesson != nil },
                set: { if !$0 { pendingPatrolLesson = nil } }
            )) {
                Button("取消", role: .cancel) { pendingPatrolLesson = nil }
                Button("签到") {
                    let lesson = pendingPatrolLesson
                    pendingPatrolLesson = nil
                    if let lesson { Task { await patrolSign(lesson) } }
                }
            } message: {
                Text("会以「巡课」身份写入考勤名单，教师端显示为巡课。确定现在签到吗？")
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
        do {
            _ = try await YktAPI.shared.enterLesson(lesson, account: account)
            alertMessage = "签到成功"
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
        scanStatus = "对准屏幕上的动态二维码"
        scanTarget = lesson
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
        Task {
            do {
                let entry = try await YktAPI.shared.joinByDynamicQr(account: account, qrContent: code)
                await MainActor.run {
                    scanEntry = entry
                    scanStatus = "扫码完成"
                    finishScan(lesson: lesson)
                }
            } catch {
                await MainActor.run {
                    scanning = false
                    scanStatus = "签到失败，请对准屏幕重试"
                }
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
            active = ActiveLesson(lesson: lesson, entry: entry)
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
