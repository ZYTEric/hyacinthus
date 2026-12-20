import SwiftUI
import UIKit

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
    @State private var aiBusy: String?
    @State private var aiMessage: String?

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
            .alert("AI 辅助 · 仅供参考", isPresented: Binding(
                get: { aiMessage != nil },
                set: { if !$0 { aiMessage = nil } }
            )) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(aiMessage ?? "")
            }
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
                    Button(aiBusy == problem.id ? "AI 作答中…" : "AI辅助") {
                        askAi(problem)
                    }
                    .buttonStyle(TonalButtonStyle())
                    .disabled(aiBusy != nil || submitting != nil)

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

    /// 用云端 AI 给出推荐答案并回填；结果仅供参考。
    private func askAi(_ problem: Problem) {
        guard CloudClient.shared.consentAgreed(account.uid),
              CloudClient.shared.registered(account.uid) else {
            results[problem.id] = "请先在设置开启云端共享"
            return
        }
        aiBusy = problem.id
        let options = problem.options.map { plainText($0.text, limit: 300) }
        let question = plainText(problem.body, limit: 4000)
        Task {
            do {
                let hasOptionText = options.contains {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                // 纯图片题干，或非文本题的选项只印在图片里时，把整页课件图交给云端 AI。
                let imageQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (problem.type < 4 && !hasOptionText)
                var image = ""
                if imageQuestion, !problem.cover.isEmpty,
                   let picture = try? await SlideCache.shared.image(for: problem.cover) {
                    image = AiImageEncoder.dataURL(picture) ?? ""
                }
                let answer = try await CloudClient.shared.aiAnswer(
                    uid: account.uid,
                    question: question,
                    options: options,
                    type: problem.typeLabel,
                    imageBase64: image,
                    lessonId: entry.lessonId)
                await MainActor.run {
                    aiBusy = nil
                    apply(answer, to: problem)
                }
            } catch {
                await MainActor.run {
                    aiBusy = nil
                    results[problem.id] = error.localizedDescription
                }
            }
        }
    }

    private func apply(_ answer: AiAnswer, to problem: Problem) {
        let choice = answer.choice.trimmingCharacters(in: .whitespaces).uppercased()
        if problem.type >= 4 {
            if !answer.text.isEmpty { texts[problem.id] = answer.text.trimmingCharacters(in: .whitespaces) }
        } else {
            var picked: Set<String> = []
            if !choice.isEmpty { picked.insert(choice) }
            if problem.type == 2 {
                for alt in answer.alternatives {
                    let label = alt.trimmingCharacters(in: .whitespaces).uppercased()
                    if !label.isEmpty { picked.insert(label) }
                }
            }
            selections[problem.id] = picked
        }
        aiMessage = answer.explain.isEmpty ? "AI 没有返回解析。" : answer.explain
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

    /// 富文本题干转纯文本，与 Android LessonView.plainText 对齐。
    private func plainText(_ html: String, limit: Int) -> String {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let clipped = html.count > limit ? String(html.prefix(limit)) : html
        var text = clipped
            .replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "(?i)</p\\s*>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                        ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 整图上传：最长边压到 1280，JPEG 从 75 逐级降质直到不超过 512 KB。
private enum AiImageEncoder {
    static func dataURL(_ source: UIImage) -> String? {
        let maxEdge: CGFloat = 1280
        let longest = max(source.size.width, source.size.height) * source.scale
        var prepared = source
        if longest > maxEdge, longest > 0 {
            let scale = maxEdge / longest
            let size = CGSize(width: max(1, (source.size.width * source.scale * scale).rounded()),
                              height: max(1, (source.size.height * source.scale * scale).rounded()))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            format.opaque = true
            prepared = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        var quality = 75
        var data = prepared.jpegData(compressionQuality: CGFloat(quality) / 100)
        while let current = data, current.count > 512 * 1024, quality > 40 {
            quality -= 10
            data = prepared.jpegData(compressionQuality: CGFloat(quality) / 100)
        }
        guard let final = data else { return nil }
        return "data:image/jpeg;base64," + final.base64EncodedString()
    }
}
