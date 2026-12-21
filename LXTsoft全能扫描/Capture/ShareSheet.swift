import SwiftUI
import UIKit

/// 系统分享面板：用于导出 PDF、图片或调用存储到「文件」
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
