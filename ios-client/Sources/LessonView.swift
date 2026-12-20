import SwiftUI
import UIKit

struct LessonView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    let lesson: Lesson
    let offline: Bool
    @State private var entry: LessonEntry
    @State private var presentation: Presentation?
    @State private var page = 0
    @State private var status = "正在连接课堂…"
    @State private var socket: YktSocket?
    @State private var problems: [Problem] = []
    @State private var deadlines: [String: Date] = [:]
    /// 老师已收题/结束的题目：没有倒计时也要显示「已收题」，而不是一直「等待收题」。
    @State private var closedProblems: Set<String> = []
    @State private var showOverview = false
    @State private var showProblems = false
    @State private var showShare = false
    @State private var pdfURL: URL?
    @State private var exporting = false
    /// 课件加载请求序号与加载中标记：只应用最新一次请求，避免旧请求覆盖老师刚切的新课件。
    @State private var loadToken = 0
    @State private var loading = false
    @State private var pendingPage = -1
    /// 是否跟随老师当前放映的课件与页码；手动翻页或按按钮可暂停。
    @State private var followTeacher = true
    /// 暂停跟随后老师的最新位置，恢复跟随时一次性追上去。
    @State private var pendingPresentationId = ""
    /// 顶部状态与底部工具栏是否显示；单击课件页可切换，6 秒无操作自动隐藏。
    @State private var chromeVisible = true
    @State private var idleTask: Task<Void, Never>?
    @State private var showSlideMenu = false

    init(lesson: Lesson, entry: LessonEntry, offline: Bool) {
        self.lesson = lesson
        self.offline = offline
        _entry = State(initialValue: entry)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 600
            ZStack {
                Color.black
                slide
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    controls(columns: wide ? 10 : 5)
                        .padding(.bottom, 10)
                }
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
            }
            .background(Color(red: 0.106, green: 0.114, blue: 0.129))
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { setup() }
        .onDisappear {
            idleTask?.cancel()
            idleTask = nil
            socket?.close()
        }
        .sheet(isPresented: $showOverview) {
            if let presentation {
                OverviewView(presentation: presentation, page: Binding(
                    get: { page },
                    set: { newValue in
                        pauseFollowForManual()
                        page = newValue
                    }
                ))
            }
        }
        .sheet(isPresented: $showProblems) {
            if let account = app.active {
                ProblemsSheet(problems: problems, deadlines: deadlines,
                              closed: closedProblems, entry: entry, account: account)
            }
        }
        .sheet(isPresented: $showShare) {
            if let pdfURL {
                ShareSheet(items: [pdfURL])
            }
        }
        .alert("第 \(page + 1) 页", isPresented: $showSlideMenu) {
            Button("保存到相册") { saveCurrentPage() }
            Button("分享") { shareCurrentPage() }
            Button("取消", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(presentation?.title ?? lesson.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer()
            Text("\(presentation == nil ? 0 : page + 1) / \(presentation?.slides.count ?? 0)")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.45))
    }

    private var slide: some View {
        ZStack {
            Color.black
            if let presentation, presentation.slides.indices.contains(page) {
                SlideImageView(url: presentation.slides[page].cover)
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text(offline ? "没有可用的缓存课件" : "等待老师放映课件…")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { toggleChrome() }
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    showChrome()
                    openSlideMenu()
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) >= 60, abs(dx) > abs(dy) * 1.5 else { return }
                    showChrome()
                    pauseFollowForManual()
                    // 与 Android 一致：左滑看上一页，右滑看下一页。
                    turn(dx < 0 ? -1 : 1)
                }
        )
    }

    @ViewBuilder
    private func controls(columns: Int) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // iOS 26+ 每个操作按钮直接使用系统 Liquid Glass（可交互），不再套一层毛玻璃底板。
            controlGrid(columns: columns)
                .padding(.horizontal, 14)
        } else {
            legacyControls(columns: columns)
        }
        #else
        legacyControls(columns: columns)
        #endif
    }

    private func legacyControls(columns: Int) -> some View {
        controlGrid(columns: columns)
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .padding(.horizontal, 14)
    }

    private func controlGrid(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns),
                  spacing: 6) {
            action("上一页", enabled: page > 0) {
                pauseFollowForManual()
                turn(-1)
            }
            Text(pageText)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 40)
            action("下一页", enabled: canGoNext) {
                pauseFollowForManual()
                turn(1)
            }
            action(followTeacher ? "暂停跟随" : "跟随") { toggleFollow() }
            action("答题\(problems.isEmpty ? "" : " \(problems.count)")",
                   enabled: !problems.isEmpty) {
                showProblems = true
            }
            action("全览", enabled: presentation != nil) { showOverview = true }
            action("换课") { switchLesson() }
            action("重连", enabled: !offline) { reconnect() }
            action(exporting ? "导出中…" : "导出 PDF", enabled: presentation != nil && !exporting) {
                exportPDF()
            }
            action("关闭") { close() }
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.45) {
            showChrome()
            openSlideMenu()
        }
    }

    private var pageText: String {
        guard let presentation else { return "--" }
        return "\(page + 1)/\(presentation.slides.count)"
    }

    private var canGoNext: Bool {
        guard let presentation else { return false }
        return page + 1 < presentation.slides.count
    }

    @ViewBuilder
    private func action(_ title: String, enabled: Bool = true,
                        perform: @escaping () -> Void) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Button {
                showChrome()
                perform()
            } label: {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white.opacity(enabled ? 0.98 : 0.35))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(enabled),
                         in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .disabled(!enabled)
        } else {
            legacyActionButton(title, enabled: enabled, perform: perform)
        }
        #else
        legacyActionButton(title, enabled: enabled, perform: perform)
        #endif
    }

    private func legacyActionButton(_ title: String, enabled: Bool,
                                    perform: @escaping () -> Void) -> some View {
        Button {
            showChrome()
            perform()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(Color.white.opacity(enabled ? 0.12 : 0.05),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(.white.opacity(enabled ? 0.95 : 0.35))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(enabled ? 0.14 : 0.06), lineWidth: 0.5)
                )
        }
        .disabled(!enabled)
    }

    // MARK: - 工具栏显隐

    private func showChrome() {
        if !chromeVisible {
            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible = true }
        }
        restartIdleTimer()
    }

    private func hideChrome() {
        idleTask?.cancel()
        idleTask = nil
        guard chromeVisible else { return }
        withAnimation(.easeInOut(duration: 0.25)) { chromeVisible = false }
    }

    private func toggleChrome() {
        if chromeVisible {
            hideChrome()
        } else {
            showChrome()
        }
    }

    private func restartIdleTimer() {
        idleTask?.cancel()
        idleTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 6_000_000_000)
            } catch {
                return
            }
            if !Task.isCancelled { hideChrome() }
        }
    }

    // MARK: - 跟随老师 / 手动翻页

    private func shouldFollowTeacher() -> Bool {
        followTeacher || presentation == nil
    }

    private func pauseFollowForManual() {
        guard followTeacher else { return }
        followTeacher = false
    }

    private func toggleFollow() {
        followTeacher.toggle()
        if followTeacher {
            status = "已恢复跟随教师课件"
            resumeTeacherPresentation()
        } else {
            status = "已暂停跟随，可自行翻页"
        }
    }

    private func rememberTeacherPosition(_ pres: String?, page target: Int) {
        if let pres, !pres.isEmpty { pendingPresentationId = pres }
        if target > 0 { pendingPage = target }
    }

    /// 恢复跟随时直接跳到老师当前所在的课件和页码。
    private func resumeTeacherPresentation() {
        let pres = pendingPresentationId
        let target = pendingPage
        pendingPresentationId = ""
        pendingPage = -1
        let active = presentation?.id ?? entry.activePresentationId
        if !pres.isEmpty && (presentation == nil || pres != active) {
            load(pres, target: target)
        } else if target > 0, let count = presentation?.slides.count, count > 0 {
            page = min(max(0, target - 1), count - 1)
        }
    }

    // MARK: - 长按菜单：保存 / 分享

    private func openSlideMenu() {
        guard presentation != nil, presentation?.slides.indices.contains(page) == true else {
            status = "还没有可用的课件页"
            return
        }
        showSlideMenu = true
    }

    private func currentSlideCover() -> String? {
        guard let presentation, presentation.slides.indices.contains(page) else { return nil }
        let cover = presentation.slides[page].cover
        return cover.isEmpty ? nil : cover
    }

    private func saveCurrentPage() {
        guard let cover = currentSlideCover() else {
            status = "还没有可用的课件页"
            return
        }
        let number = page + 1
        status = "正在保存第 \(number) 页…"
        Task {
            do {
                let image = try await SlideCache.shared.image(for: cover)
                await MainActor.run {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    status = "第 \(number) 页已保存到相册"
                }
            } catch {
                await MainActor.run {
                    status = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func shareCurrentPage() {
        guard let cover = currentSlideCover() else {
            status = "还没有可用的课件页"
            return
        }
        let number = page + 1
        let lessonId = entry.lessonId
        status = "正在准备分享第 \(number) 页…"
        Task {
            do {
                let image = try await SlideCache.shared.image(for: cover)
                guard let data = image.jpegData(compressionQuality: 0.92) else {
                    throw YktError.message("图片编码失败")
                }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("share", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let old = try? FileManager.default.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: nil) {
                    for file in old { try? FileManager.default.removeItem(at: file) }
                }
                let file = dir.appendingPathComponent("hyacinthus-\(lessonId)-p\(number).jpg")
                try data.write(to: file, options: .atomic)
                await MainActor.run {
                    status = "第 \(number) 页已准备分享"
                    SharePresenter.present([file], cleanup: [file])
                }
            } catch {
                await MainActor.run {
                    status = "分享失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 连接与控制

    private func setup() {
        restartIdleTimer()
        if let cached = entry.presentation {
            apply(cached, target: 0)
        }
        if offline {
            status = presentation == nil ? "没有可用的缓存课件" : "缓存课件 · 离线查看"
            return
        }
        if presentation == nil { status = "等待老师放映课件…" }
        connect()
    }

    private func connect() {
        guard let account = app.active else {
            status = "请先登录"
            return
        }
        socket?.close()
        let socket = YktSocket(site: app.site, lessonId: entry.lessonId,
                               userId: account.uid, lessonToken: entry.lessonToken,
                               cookie: account.cookie)
        socket.onOpen = { status = "已连接课堂" }
        socket.onClosed = { reason in
            status = "连接断开：\(reason)，正在重连"
        }
        socket.onEvent = { event in handle(event) }
        socket.connect()
        self.socket = socket
    }

    private func reconnect() {
        status = "正在重连…"
        connect()
    }

    private func turn(_ delta: Int) {
        guard let presentation else { return }
        let next = page + delta
        guard presentation.slides.indices.contains(next) else { return }
        page = next
    }

    private func switchLesson() {
        socket?.close()
        dismiss()
        Task { await app.refreshLessons() }
    }

    private func close() {
        socket?.close()
        dismiss()
    }

    private func handle(_ event: [String: Any]) {
        let op = event["op"] as? String ?? ""
        switch op {
        case "hello":
            if let message = event["message"] as? String, !message.isEmpty {
                status = "课堂鉴权失败，请点「重连」"
                return
            }
            status = "已连接课堂"
            parseTimeline(event)
            let pres = presId(event) ?? ""
            let target = pageOf(event)
            if !pres.isEmpty {
                if shouldFollowTeacher() {
                    load(pres, target: target)
                } else {
                    rememberTeacherPosition(pres, page: target)
                }
            } else if presentation == nil {
                status = "已连接课堂，等待老师放映课件…"
            }
        case "slidenav", "slide", "slideupdated", "presentationon", "slideshow":
            slideEvent(event)
        case "showpresentation":
            parseTimeline(event)
            if let pres = presId(event), !pres.isEmpty {
                let target = pageOf(event)
                if shouldFollowTeacher() {
                    load(pres, target: target)
                } else {
                    rememberTeacherPosition(pres, page: target)
                }
            }
        case "presentationupdated", "presentationcreated":
            if let pres = presId(event), !pres.isEmpty {
                if shouldFollowTeacher() {
                    load(pres, target: -1, force: true)
                } else {
                    rememberTeacherPosition(pres, page: -1)
                }
            }
        case "unlockproblem", "problem":
            handleProblem(event)
        case "probleminfo":
            updateDeadline(event)
        case "extendtime":
            extend(event)
        case "problemfinished", "problemremark":
            closeProblem(event)
        case "showfinished", "presentationoff", "presentationstop":
            status = "老师已结束课件放映"
        case "lessonfinished":
            status = "课堂已结束"
            if let account = app.active {
                Task {
                    await CloudClient.shared.reportLessonEnd(uid: account.uid,
                                                             lessonId: entry.lessonId)
                }
            }
        default:
            break
        }
    }

    private func slideEvent(_ event: [String: Any]) {
        let pres = presId(event)
        let target = pageOf(event)
        if !shouldFollowTeacher() {
            rememberTeacherPosition(pres, page: target)
            if target > 0 {
                status = "老师在第 \(target) 页 · 已暂停跟随"
            }
            return
        }
        let active = presentation?.id ?? entry.activePresentationId
        if let pres, !pres.isEmpty, pres != active {
            pendingPage = target
            load(pres, target: target)
        } else if target > 0 {
            pendingPage = target
            let next = target - 1
            if !loading, let count = presentation?.slides.count, next < count, next >= 0 {
                page = next
                pendingPage = -1
            }
        }
    }

    private func parseTimeline(_ event: [String: Any]) {
        var pres = presId(event) ?? ""
        var target = -1
        guard let timeline = event["timeline"] as? [[String: Any]] else {
            if !pres.isEmpty {
                if shouldFollowTeacher() {
                    load(pres, target: target)
                } else {
                    rememberTeacherPosition(pres, page: target)
                }
            }
            return
        }
        for item in timeline {
            let type = item["type"] as? String ?? ""
            if type == "slide" {
                if pres.isEmpty { pres = item["pres"] as? String ?? "" }
                let si = intValue(item["si"])
                if si > 0 { target = si }
            } else if type == "problem" {
                let id = item["prob"] as? String ?? item["problemid"] as? String ?? ""
                if let problem = problemById(id) {
                    let node = item["problem"] as? [String: Any]
                    addProblem(problem, limit: limitOf(node, item),
                               dt: dtOf(node, item))
                }
            }
        }
        if !pres.isEmpty {
            if shouldFollowTeacher() {
                load(pres, target: target)
            } else {
                rememberTeacherPosition(pres, page: target)
            }
        }
        // 与其他端一致：进入课堂时只加载历史题目，不自动弹出答题面板；
        // 老师新推送题目（unlockproblem / problem）时再由 handleProblem 自动打开。
    }

    private func handleProblem(_ event: [String: Any]) {
        let node = (event["problem"] ?? event["Problem"] ?? event["problemData"]) as? [String: Any]
        guard let node,
              let problem = YktAPI.shared.parseProblem(node, cover: coverForProblem(node)) else { return }
        // 限时字段可能挂在题目对象上，也可能在事件根节点，大小写也不统一。
        closedProblems.remove(problem.id)
        addProblem(problem, limit: limitOf(node, event), dt: dtOf(node, event))
        showProblems = true
    }

    private func coverForProblem(_ node: [String: Any]) -> String {
        let id = node["ProblemID"] as? String ?? node["problemId"] as? String ?? node["id"] as? String ?? ""
        return problemById(id)?.cover ?? ""
    }

    private func addProblem(_ problem: Problem, limit: Int, dt: Int64) {
        if !problems.contains(where: { $0.id == problem.id }) {
            problems.append(problem)
        }
        guard limit > 0 else { return }
        let deadline = startDate(dt).addingTimeInterval(TimeInterval(limit))
        deadlines[problem.id] = deadline
        let remain = deadline.timeIntervalSinceNow
        if remain <= 0 { status = "有题目已超时，仍可补答" }
    }

    private func problemById(_ id: String) -> Problem? {
        if let existing = problems.first(where: { $0.id == id }) { return existing }
        return presentation?.slides.compactMap(\.problem).first(where: { $0.id == id })
    }

    private func updateDeadline(_ event: [String: Any]) {
        let id = problemIdOf(event)
        guard !id.isEmpty else { return }
        let limit = limitOf(nil, event)
        if limit <= 0 {
            // 老师已收题：清掉倒计时并标记结束，否则会一直停在「等待收题」。
            deadlines.removeValue(forKey: id)
            closedProblems.insert(id)
            return
        }
        closedProblems.remove(id)
        deadlines[id] = startDate(dtOf(nil, event)).addingTimeInterval(TimeInterval(limit))
    }

    private func extend(_ event: [String: Any]) {
        let id = problemIdOf(event)
        guard !id.isEmpty else { return }
        // 延长的限时通常挂在题目对象里，根节点也可能带。
        let limit = limitOf(event["problem"] as? [String: Any], event)
        let extra = limit > 0 ? limit
            : (intValue(event["time"]) > 0 ? intValue(event["time"]) : intValue(event["extend"]))
        guard extra > 0 else { return }
        closedProblems.remove(id)
        deadlines[id] = startDate(dtOf(event["problem"] as? [String: Any], event))
            .addingTimeInterval(TimeInterval(extra))
    }

    /// 老师结束/收题：保留题目卡片可补答，只把状态改为「已收题」。
    private func closeProblem(_ event: [String: Any]) {
        let id = problemIdOf(event)
        guard !id.isEmpty else { return }
        closedProblems.insert(id)
        deadlines.removeValue(forKey: id)
    }

    private func load(_ id: String, target: Int, force: Bool = false) {
        if !force, presentation?.id == id {
            if target > 0, let count = presentation?.slides.count, target - 1 < count {
                page = target - 1
            }
            return
        }
        guard let account = app.active else { return }
        status = "正在加载课件…"
        let current = entry
        // 只应用最后一次请求的结果；加载期间老师翻页的页码先记下来，加载完成后再对齐。
        let token = loadToken + 1
        loadToken = token
        loading = true
        let want = target >= 0 ? target : pendingPage
        Task {
            do {
                let loaded = try await YktAPI.shared.presentation(id: id, entry: current, account: account)
                await MainActor.run {
                    guard token == loadToken else { return }
                    loading = false
                    apply(loaded, target: want)
                }
                await PresentationCache.shared.save(loaded)
                Task {
                    await SlideCache.shared.prefetch(loaded.slides.map(\.cover))
                }
            } catch {
                var refreshed = current
                if error.localizedDescription.contains("令牌") {
                    do {
                        try await YktAPI.shared.refreshTokens(&refreshed, account: account)
                        await MainActor.run { entry = refreshed }
                        if let retried = try? await YktAPI.shared.presentation(
                            id: id, entry: refreshed, account: account) {
                            await MainActor.run {
                                guard token == loadToken else { return }
                                loading = false
                                apply(retried, target: want)
                            }
                            await PresentationCache.shared.save(retried)
                            return
                        }
                    } catch {
                        await MainActor.run {
                            guard token == loadToken else { return }
                            loading = false
                            status = error.localizedDescription
                        }
                        return
                    }
                }
                await MainActor.run {
                    guard token == loadToken else { return }
                    loading = false
                    status = error.localizedDescription
                }
            }
        }
    }

    private func apply(_ presentation: Presentation, target: Int) {
        self.presentation = presentation
        entry.activePresentationId = presentation.id
        entry.presentation = presentation
        if target > 0 {
            page = min(max(0, target - 1), max(0, presentation.slides.count - 1))
            pendingPage = -1
        } else {
            page = min(page, max(0, presentation.slides.count - 1))
        }
        status = "\(presentation.slides.count) 页 · \(presentation.title)"
        for slide in presentation.slides {
            if let problem = slide.problem {
                addProblem(problem, limit: 0, dt: problem.dt)
            }
        }
    }

    private func exportPDF() {
        guard let presentation else { return }
        exporting = true
        Task {
            do {
                let url = try await PDFExporter.export(presentation)
                await MainActor.run {
                    pdfURL = url
                    exporting = false
                    showShare = true
                }
            } catch {
                await MainActor.run {
                    exporting = false
                    status = error.localizedDescription
                }
            }
        }
    }

    private func presId(_ event: [String: Any]) -> String? {
        if let value = event["presentation"] as? String, !value.isEmpty { return value }
        if let value = event["presentation"] as? NSNumber { return value.stringValue }
        if let value = event["presentationid"] as? String, !value.isEmpty { return value }
        if let value = event["presentationid"] as? NSNumber { return value.stringValue }
        if let slide = event["slide"] as? [String: Any] {
            for key in ["pres", "presentation", "presentationid"] {
                if let value = slide[key] as? String, !value.isEmpty { return value }
            }
        }
        return nil
    }

    private func pageOf(_ event: [String: Any]) -> Int {
        var value = intValue(event["si"])
        if value <= 0 { value = intValue(event["page"]) }
        if value <= 0 {
            let index = intValue(event["slideindex"]) > 0 ? intValue(event["slideindex"]) : intValue(event["index"])
            if index >= 0 { value = index }
        }
        if let slide = event["slide"] as? [String: Any] {
            if value <= 0 { value = intValue(slide["si"]) }
            if value <= 0 { value = intValue(slide["page"]) }
        }
        return value
    }

    /// 题目事件里的题目编号字段名不统一，统一在这里取。
    private func problemIdOf(_ event: [String: Any]) -> String {
        for key in ["prob", "problemid", "problemId", "ProblemID", "problemID"] {
            if let value = event[key] as? String, !value.isEmpty { return value }
            if let value = event[key] as? NSNumber { return value.stringValue }
        }
        if let node = (event["problem"] ?? event["Problem"] ?? event["remark"]) as? [String: Any] {
            for key in ["ProblemID", "problemID", "problemId", "problemid", "prob", "id"] {
                if let value = node[key] as? String, !value.isEmpty { return value }
            }
        }
        return ""
    }

    /// 限时（秒）可能在题目对象或事件根节点上，字段大小写也不统一。
    private func limitOf(_ node: [String: Any]?, _ event: [String: Any]) -> Int {
        for source in [node, event] {
            guard let source else { continue }
            for key in ["limit", "Limit"] {
                let value = intValue(source[key])
                if value > 0 { return value }
            }
        }
        return 0
    }

    /// 起始时间可能是秒或毫秒时间戳。
    private func dtOf(_ node: [String: Any]?, _ event: [String: Any]) -> Int64 {
        for source in [node, event] {
            guard let source else { continue }
            for key in ["dt", "Dt", "timestamp", "Timestamp"] {
                let value = int64Value(source[key])
                if value > 0 { return value }
            }
        }
        return 0
    }

    private func startDate(_ value: Int64) -> Date {
        guard value > 0 else { return Date() }
        let seconds = value > 1_000_000_000_000 ? Double(value) / 1000 : Double(value)
        return Date(timeIntervalSince1970: seconds)
    }

    private func intValue(_ value: Any?) -> Int {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) ?? 0 }
        return 0
    }

    private func int64Value(_ value: Any?) -> Int64 {
        if let value = value as? Int64 { return value }
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) ?? 0 }
        return 0
    }
}
