import Foundation
import UIKit
import SwiftUI

enum PDFExporter {
    static func export(_ presentation: Presentation) async throws -> URL {
        var images: [UIImage] = []
        for slide in presentation.slides {
            images.append(try await SlideCache.shared.image(for: slide.cover))
        }
        let name = presentation.title.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970)).pdf")
        let bounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        try renderer.writePDF(to: url) { context in
            for image in images {
                context.beginPage()
                let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
                let width = image.size.width * scale
                let height = image.size.height * scale
                image.draw(in: CGRect(x: (bounds.width - width) / 2,
                                      y: (bounds.height - height) / 2,
                                      width: width, height: height))
            }
        }
        return url
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
