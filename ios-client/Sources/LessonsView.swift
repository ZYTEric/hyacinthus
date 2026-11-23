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

                                        Button("位置签到") {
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
        } catch {
            alertMessage = error.localizedDescription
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
