import Foundation
import UIKit

/// 打印排版：按纸张尺寸、边距与适配模式生成 PDF 数据
enum PrintLayout {
    static let pointsPerMillimeter: CGFloat = 72.0 / 25.4

    static func pageBounds(_ settings: PrintSettings) -> CGRect {
        CGRect(origin: .zero, size: settings.paper.points)
    }

    /// 计算图片在纸张内的绘制区域；fit 绝不裁掉内容，fill 可能超出边距裁切
    static func targetRect(for imageSize: CGSize, settings: PrintSettings) -> CGRect {
        let page = settings.paper.points
        let margin = settings.marginMillimeters * pointsPerMillimeter
        let available = CGRect(x: margin, y: margin,
                               width: max(page.width - margin * 2, 10),
                               height: max(page.height - margin * 2, 10))
        guard imageSize.width > 0, imageSize.height > 0 else { return available }

        let widthRatio = available.width / imageSize.width
        let heightRatio = available.height / imageSize.height
        let ratio: CGFloat
        switch settings.fitMode {
        case .fit:
            ratio = min(widthRatio, heightRatio)
        case .fill:
            ratio = max(widthRatio, heightRatio)
        }
        let w = imageSize.width * ratio
        let h = imageSize.height * ratio
        return CGRect(x: available.midX - w / 2, y: available.midY - h / 2, width: w, height: h)
    }

    /// 从图片数组生成多页 PDF
    static func makePDF(images: [UIImage], settings: PrintSettings) throws -> Data {
        guard !images.isEmpty else { throw ProcessingError.noImages }
        let bounds = pageBounds(settings)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        return renderer.pdfData { ctx in
            for image in images {
                ctx.beginPage()
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(bounds)
                let rect = targetRect(for: image.size, settings: settings)
                image.draw(in: rect)
            }
        }
    }

    /// 从磁盘路径生成 PDF（逐页加载以控制内存峰值）
    static func makePDF(imageURLs: [URL], settings: PrintSettings) throws -> Data {
        guard !imageURLs.isEmpty else { throw ProcessingError.noImages }
        let bounds = pageBounds(settings)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        return renderer.pdfData { ctx in
            for url in imageURLs {
                guard let image = UIImage(contentsOfFile: url.path) else { continue }
                ctx.beginPage()
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(bounds)
                image.draw(in: targetRect(for: image.size, settings: settings))
            }
        }
    }

    /// 导出为单张图片（用于一键打印增强的图片导出）
    static func renderPageImage(_ image: UIImage, settings: PrintSettings) -> UIImage {
        let bounds = pageBounds(settings)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { ctx in
            ctx.cgContext.setFillColor(UIColor.white.cgColor)
            ctx.cgContext.fill(bounds)
            image.draw(in: targetRect(for: image.size, settings: settings))
        }
    }
}
