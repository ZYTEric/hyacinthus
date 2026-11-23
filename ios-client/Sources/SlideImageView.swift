import SwiftUI
import UIKit

struct SlideImageView: View {
    let url: String
    var contentMode: ContentMode = .fit

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                    Text("课件图片加载失败")
                        .font(.system(size: 13))
                }
                .foregroundStyle(.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            do {
                image = try await SlideCache.shared.image(for: url)
            } catch {
                failed = true
            }
        }
    }
}
