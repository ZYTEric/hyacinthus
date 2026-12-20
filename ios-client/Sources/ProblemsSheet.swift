import SwiftUI

struct ProblemsSheet: View {
    let problems: [Problem]
    let deadlines: [String: Date]
    /// 老师已收题/结束的题目，仍然可以补答。
    let closed: Set<String>
    let entry: LessonEntry
    let account: Account

    @Environment(\.dismiss) private var dismiss
    @State private var selections: [String: Set<String>] = [:]
    @State private var texts: [String: String] = [:]
    @State private var results: [String: String] = [:]
    @State private var submitting: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if problems.isEmpty {
                        Text("当前没有待答题目")
                            .foregroundStyle(Theme.onSurfaceVariant)
                            .padding(.top, 40)
                    }
                    ForEach(problems) { problem in
                        card(problem)
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("待答题目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func card(_ problem: Problem) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(problem.typeLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Theme.primaryContainer)
                        .foregroundStyle(Theme.onPrimaryContainer)
                        .clipShape(Capsule())
                    Spacer()
                    countdown(problem)
                }

                if problem.body.isEmpty {
                    Text("题干见课件")
                        .font(.system(size: 15, weight: .medium))
                    if !problem.cover.isEmpty {
                        SlideImageView(url: problem.cover)
                            .frame(height: 170)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                } else {
                    Text(problem.body)
                        .font(.system(size: 16, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if !problem.cover.isEmpty && problem.options.isEmpty {
                        SlideImageView(url: problem.cover)
                            .frame(height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                if problem.type >= 4 {
                    TextField("填写答案", text: bindingText(problem.id), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                } else {
                    if problem.options.isEmpty && problem.type < 4 {
                        Text("选项在图片中，请按图片选择对应字母")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }
                    ForEach(displayOptions(problem)) { option in
                        optionRow(problem, option)
                    }
                }

                HStack {
                    Button(submitting == problem.id ? "提交中…" : "提交") {
                        submit(problem)
                    }
                    .buttonStyle(FilledButtonStyle())
                    .disabled(submitting != nil)

                    if let result = results[problem.id] {
                        Text(result)
                            .font(.system(size: 13))
                            .foregroundStyle(result.contains("成功") ? .green : Theme.onSurfaceVariant)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func countdown(_ problem: Problem) -> some View {
        if closed.contains(problem.id) {
            Text("已收题 · 可补答")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.red)
        } else if let deadline = deadlines[problem.id] {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remain = Int(deadline.timeIntervalSince(context.date).rounded())
                Text(remain >= 0 ? "剩余 \(remain)s" : "已超时 · 可补答")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(remain >= 0 ? Color.orange : Color.red)
            }
        } else {
            Text("等待发布")
                .font(.system(size: 12))
                .foregroundStyle(Theme.onSurfaceVariant)
        }
    }

    /// 接口给出选项槽位时按真实数量展示；完全没有槽位（选项印在图片里）才兜底 A-D。
    private func displayOptions(_ problem: Problem) -> [ProblemOption] {
        if !problem.options.isEmpty { return problem.options }
        if problem.type >= 4 { return [] }
        return ["A", "B", "C", "D"].map { ProblemOption(label: $0, text: $0) }
    }

    private func optionRow(_ problem: Problem, _ option: ProblemOption) -> some View {
        let selected = selections[problem.id]?.contains(option.label) ?? false
        return Button {
            var set = selections[problem.id] ?? []
            if problem.type == 2 {
                if set.contains(option.label) { set.remove(option.label) } else { set.insert(option.label) }
            } else {
                set = [option.label]
            }
            selections[problem.id] = set
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(option.label)
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(selected ? Theme.primary : Theme.primaryContainer.opacity(0.6))
                    .foregroundStyle(selected ? .white : Theme.onPrimaryContainer)
                    .clipShape(Circle())
                Text(option.text.isEmpty ? option.label : option.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.onSurface)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.primaryContainer : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func bindingText(_ id: String) -> Binding<String> {
        Binding(
            get: { texts[id] ?? "" },
            set: { texts[id] = $0 }
        )
    }

    private func submit(_ problem: Problem) {
        submitting = problem.id
        let labels = Array(selections[problem.id] ?? []).sorted()
        let text = texts[problem.id] ?? ""
        Task {
            do {
                let result = try await YktAPI.shared.answer(
                    entry: entry, account: account, problem: problem,
                    labels: labels, text: text)
                await MainActor.run {
                    submitting = nil
                    results[problem.id] = result.message
                }
            } catch {
                await MainActor.run {
                    submitting = nil
                    results[problem.id] = error.localizedDescription
                }
            }
        }
    }
}
