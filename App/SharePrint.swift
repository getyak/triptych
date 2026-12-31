import DesignSystem
import LinkPresentation
import Photos
import SwiftUI
import UIKit

/// Only the share sheet's preview is matted. The receiving app always gets
/// the verified Live Photo, including when sharing from the receipt.
struct SharePrint: View {
    private let photo: PHLivePhoto
    private let cover: CGImage
    private let title: String

    private struct Request: Hashable {
        let photo: ObjectIdentifier
        let cover: ObjectIdentifier
        let title: String
    }

    @State private var prepared: (request: Request, thumbnail: CGImage?)?

    init(photo: PHLivePhoto, cover: CGImage, title: String) {
        self.photo = photo
        self.cover = cover
        self.title = title
    }

    var body: some View {
        let request = Request(photo: ObjectIdentifier(photo), cover: ObjectIdentifier(cover), title: title)
        ZStack {
            if let prepared, prepared.request == request {
                ActivitySheet(photo: photo, thumbnail: prepared.thumbnail, title: title)
                    .id(request)
            } else {
                Darkroom.canvas.ignoresSafeArea()
                ProgressView("准备分享").tint(Darkroom.amber).foregroundStyle(Darkroom.paper)
            }
        }
        .task(id: request) {
            guard prepared?.request != request else { return }
            let thumbnail = await Self.thumbnail(for: cover)
            guard !Task.isCancelled else { return }
            // A missing thumbnail must never block sharing.
            prepared = (request, thumbnail)
        }
    }

    /// The system center-crops portrait artwork to a square. Fit all three
    /// panels within 288 pixels, leaving 16 pixels clear above and below.
    @concurrent
    private static func thumbnail(for cover: CGImage) async -> CGImage? {
        let side = 320
        guard !Task.isCancelled, cover.width > 0, cover.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
        context.setFillColor(red: 11 / 255, green: 11 / 255, blue: 12 / 255, alpha: 1)
        context.fill(canvas)
        let scale = (canvas.width - 32) / CGFloat(max(cover.width, cover.height))
        let width = CGFloat(cover.width) * scale, height = CGFloat(cover.height) * scale
        context.interpolationQuality = .high
        context.draw(cover, in: CGRect(x: canvas.midX - width / 2, y: canvas.midY - height / 2,
                                       width: width, height: height))
        return context.makeImage()
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let photo: PHLivePhoto
    let thumbnail: CGImage?
    let title: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let item = PrintItem(photo: photo, thumbnail: thumbnail, title: title)
        return UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private final class PrintItem: NSObject, UIActivityItemSource {
    let photo: PHLivePhoto
    let metadata: LPLinkMetadata

    @MainActor init(photo: PHLivePhoto, thumbnail: CGImage?, title: String) {
        self.photo = photo
        metadata = LPLinkMetadata()
        super.init()
        metadata.title = "\(title) · 实况照片"
        if let thumbnail {
            let provider = NSItemProvider(object: UIImage(cgImage: thumbnail))
            metadata.imageProvider = provider
            metadata.iconProvider = provider
        }
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { photo }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { photo }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? { metadata }
}
