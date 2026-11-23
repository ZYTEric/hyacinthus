import SwiftUI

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
    @State private var showOverview = false
    @State private var showProblems = false
    @State private var showShare = false
    @State private var pdfURL: URL?
    @State private var exporting = false

    init(lesson: Lesson, entry: LessonEntry, offline: Bool) {
        self.lesson = lesson
        self.offline = offline
        _entry = State(initialValue: entry)
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            VStack(spacing: 0) {
                header
                slide
                controls(columns: landscape ? 9 : 5)
            }
            .background(Color(red: 0.106, green: 0.114, blue: 0.129))
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear(perform: setup)
        .onDisappear { socket?.close() }
        .sheet(isPresented: $showOverview) {
            if let presentation {
                OverviewView(presentation: presentation, page: $page)
            }
        }
        .sheet(isPresented: $showProblems) {
            if let account = app.active {
                ProblemsSheet(problems: problems, deadlines: deadlines,
                              entry: entry, account: account)
            }
        }
        .sheet(isPresented: $showShare) {
            if let pdfURL {
                ShareSheet(items: [pdfURL])
            }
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
        .background(Color.black.opacity(0.28))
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
    }

    private func controls(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns),
                  spacing: 6) {
            action("上一页", enabled: page > 0) { turn(-1) }
            Text(pageText)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, minHeight: 40)
            action("下一页", enabled: canGoNext) { turn(1) }
            action("答题\(problems.isEmpty ? "" : " \(problems.count)")",
                   enabled: !problems.isEmpty) { showProblems = true }
            action("全览", enabled: presentation != nil) { showOverview = true }
            action(exporting ? "导出中…" : "导出 PDF", enabled: presentation != nil && !exporting) {
                exportPDF()
            }
            action("重连", enabled: !offline) { reconnect() }
            action("关闭") { close() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.35))
    }

    private var pageText: String {
        guard let presentation else { return "--" }
        return "\(page + 1)/\(presentation.slides.count)"
    }

    private var canGoNext: Bool {
        guard let presentation else { return false }
        return page + 1 < presentation.slides.count
    }

    private func action(_ title: String, enabled: Bool = true,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Color(red: 0.18, green: 0.42, blue: 0.86))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private func setup() {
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
            if let pres = presId(event), !pres.isEmpty {
                load(pres, target: pageOf(event))
            } else if presentation == nil {
                status = "已连接课堂，等待老师放映课件…"
            }
        case "slidenav", "slide", "slideupdated", "presentationon", "slideshow":
            slideEvent(event)
        case "showpresentation":
            parseTimeline(event)
            if let pres = presId(event), !pres.isEmpty {
                load(pres, target: pageOf(event))
            }
        case "presentationupdated", "presentationcreated":
            if let pres = presId(event), !pres.isEmpty {
                load(pres, target: -1, force: true)
            }
        case "unlockproblem", "problem":
            handleProblem(event)
        case "probleminfo":
            updateDeadline(event)
        case "extendtime":
            extend(event)
        case "showfinished", "presentationoff", "presentationstop":
            status = "老师已结束课件放映"
        case "lessonfinished":
            status = "课堂已结束"
        default:
            break
        }
    }

    private func slideEvent(_ event: [String: Any]) {
        let pres = presId(event)
        let target = pageOf(event)
        let active = presentation?.id ?? entry.activePresentationId
        if let pres, !pres.isEmpty, pres != active {
            load(pres, target: target)
        } else if target > 0 {
            let next = target - 1
            if let count = presentation?.slides.count, next < count, next >= 0 {
                page = next
            }
        }
    }

    private func parseTimeline(_ event: [String: Any]) {
        var pres = presId(event) ?? ""
        var target = -1
        guard let timeline = event["timeline"] as? [[String: Any]] else {
            if !pres.isEmpty { load(pres, target: target) }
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
                    addProblem(problem, limit: intValue(item["limit"]),
                               dt: int64Value(item["dt"]))
                }
            }
        }
        if !pres.isEmpty { load(pres, target: target) }
        if !problems.isEmpty && !showProblems { showProblems = true }
    }

    private func handleProblem(_ event: [String: Any]) {
        let node = (event["problem"] ?? event["Problem"] ?? event["problemData"]) as? [String: Any]
        guard let node,
              let problem = YktAPI.shared.parseProblem(node, cover: coverForProblem(node)) else { return }
        addProblem(problem, limit: intValue(event["limit"]), dt: int64Value(event["dt"]))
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
        let start = dt > 0 ? Date(timeIntervalSince1970: TimeInterval(dt)) : Date()
        let deadline = start.addingTimeInterval(TimeInterval(limit))
        deadlines[problem.id] = deadline
        let remain = deadline.timeIntervalSinceNow
        if remain <= 0 { status = "有题目已超时，仍可补答" }
    }

    private func problemById(_ id: String) -> Problem? {
        if let existing = problems.first(where: { $0.id == id }) { return existing }
        return presentation?.slides.compactMap(\.problem).first(where: { $0.id == id })
    }

    private func updateDeadline(_ event: [String: Any]) {
        let id = event["prob"] as? String ?? event["problemid"] as? String ?? ""
        let limit = intValue(event["limit"])
        guard !id.isEmpty, limit > 0 else { return }
        let dt = int64Value(event["dt"])
        let start = dt > 0 ? Date(timeIntervalSince1970: TimeInterval(dt)) : Date()
        deadlines[id] = start.addingTimeInterval(TimeInterval(limit))
    }

    private func extend(_ event: [String: Any]) {
        let id = event["prob"] as? String ?? event["problemid"] as? String ?? ""
        let extra = intValue(event["limit"]) > 0 ? intValue(event["limit"])
            : (intValue(event["time"]) > 0 ? intValue(event["time"]) : intValue(event["extend"]))
        guard !id.isEmpty, extra > 0 else { return }
        let base = deadlines[id] ?? Date()
        deadlines[id] = base.addingTimeInterval(TimeInterval(extra))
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
        Task {
            do {
                let loaded = try await YktAPI.shared.presentation(id: id, entry: current, account: account)
                await MainActor.run {
                    apply(loaded, target: target)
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
                            await MainActor.run { apply(retried, target: target) }
                            await PresentationCache.shared.save(retried)
                            return
                        }
                    } catch {
                        await MainActor.run { status = error.localizedDescription }
                        return
                    }
                }
                await MainActor.run { status = error.localizedDescription }
            }
        }
    }

    private func apply(_ presentation: Presentation, target: Int) {
        self.presentation = presentation
        entry.activePresentationId = presentation.id
        entry.presentation = presentation
        if target > 0 {
            page = min(max(0, target - 1), max(0, presentation.slides.count - 1))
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
