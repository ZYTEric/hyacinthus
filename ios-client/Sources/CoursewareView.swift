import SwiftUI

struct CacheItem: Identifiable, Hashable {
    var id: String { presentation.id }
    var presentation: Presentation
    var savedAt: Date

    static func == (left: CacheItem, right: CacheItem) -> Bool {
        left.id == right.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct CoursewareView: View {
    @State private var items: [CacheItem] = []
    @State private var active: CacheItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("已缓存课件")
                            .font(.system(size: 22, weight: .bold))
                        Spacer()
                        Button("刷新") { Task { await reload() } }
                            .font(.system(size: 14, weight: .medium))
                    }
                    .padding(.top, 8)

                    Text("缓存保留 12 小时，最多 5 份，可离线查看与导出 PDF。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.onSurfaceVariant)

                    ForEach(items) { item in
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.presentation.title)
                                    .font(.system(size: 16, weight: .semibold))
                                Text("\(item.presentation.slides.count) 页 · \(dateText(item.savedAt))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                                HStack(spacing: 10) {
                                    Button("离线查看") { active = item }
                                        .buttonStyle(FilledButtonStyle())
                                    Button("删除") {
                                        Task {
                                            await PresentationCache.shared.remove(item.presentation.id)
                                            await reload()
                                        }
                                    }
                                    .buttonStyle(TonalButtonStyle())
                                }
                            }
                        }
                    }

                    if items.isEmpty {
                        Card {
                            Text("还没有缓存课件。进入课堂后会自动保存当前课件。")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .navigationDestination(item: $active) { item in
                LessonView(lesson: Lesson(id: item.presentation.id, title: item.presentation.title),
                           entry: LessonEntry(lessonId: "", lessonToken: "", bearer: "",
                                              activePresentationId: item.presentation.id,
                                              presentation: item.presentation),
                           offline: true)
            }
            .onAppear { Task { await reload() } }
        }
    }

    private func reload() async {
        let rows = await PresentationCache.shared.all()
        let mapped = rows.map { CacheItem(presentation: $0.presentation, savedAt: $0.savedAt) }
        await MainActor.run { items = mapped }
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
