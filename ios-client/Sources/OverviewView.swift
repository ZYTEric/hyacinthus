import SwiftUI

struct OverviewView: View {
    let presentation: Presentation
    @Binding var page: Int
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(Array(presentation.slides.enumerated()), id: \.offset) { index, slide in
                        Button {
                            page = index
                            dismiss()
                        } label: {
                            VStack(spacing: 6) {
                                SlideImageView(url: slide.cover)
                                    .frame(height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text("第 \(index + 1) 页")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.onSurfaceVariant)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
            .background(Theme.background)
            .navigationTitle("课件全览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
