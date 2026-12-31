import DesignSystem
import MediaEngine
import SwiftUI
import UIKit

/// Count attachments without loading private data. Do not acknowledge an import
/// until the App Group writer can prove that every pair is durable.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let count = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .reduce(0) { $0 + ($1.attachments?.count ?? 0) }
        let host = UIHostingController(rootView: SharePreview(count: count) { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct SharePreview: View {
    let count: Int
    let close: () -> Void

    var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Triptych").font(Darkroom.title)
                Text(Journey.size.contains(count) ? "收到 \(count) 个附件" : "请选择 3–30 张实况照片")
                Text("工程预览，不会导入或保存这些附件。").font(.footnote)
                Button(action: close) { Text("关闭").darkroomControl() }
            }.padding().foregroundStyle(Darkroom.paper)
        }.preferredColorScheme(.dark)
    }
}
