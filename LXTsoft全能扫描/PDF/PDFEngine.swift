import Foundation
import PDFKit
import UIKit

/// PDF 页面规格：支持排序、旋转、删除
struct PDFPageSpec: Codable, Equatable {
    var sourceIndex: Int
    var rotation: Int = 0
}

enum PDFCompressionQuality: String, CaseIterable, Identifiable {
    case high = "高画质（体积较大）"
    case medium = "均衡"
    case small = "小体积（画质下降）"

    var id: String { rawValue }

    var jpegQuality: CGFloat {
        switch self {
        case .high: return 0.88
        case .medium: return 0.68
        case .small: return 0.45
        }
    }

    var renderScale: CGFloat {
        switch self {
        case .high: return 1.5
        case .medium: return 1.2
        case .small: return 1.0
        }
    }
}

enum PDFEngine {
    static func pageCount(of url: URL) -> Int {
        return PDFDocument(url: url)?.pageCount ?? 0
    }

    /// 按打印排版生成 PDF
    static func createPDF(images: [UIImage], settings: PrintSettings) throws -> Data {
        return try PrintLayout.makePDF(images: images, settings: settings)
    }

    static func createPDF(imageURLs: [URL], settings: PrintSettings) throws -> Data {
        return try PrintLayout.makePDF(imageURLs: imageURLs, settings: settings)
    }

    /// 合并多个 PDF
    static func merge(urls: [URL]) throws -> Data {
        let output = PDFDocument()
        for url in urls {
            guard let source = PDFDocument(url: url) else {
                throw ProcessingError.pdfLoadFailed(url.lastPathComponent)
            }
            for index in 0..<source.pageCount {
                if let page = source.page(at: index) {
                    output.insert(page, at: output.pageCount)
                }
            }
        }
        guard output.pageCount > 0 else { throw ProcessingError.pdfCreationFailed }
        return output.dataRepresentation() ?? Data()
    }

    /// 按页面规格重建 PDF（用于排序、旋转、删除、拆分提取）
    static func rebuild(sourceURL: URL, specs: [PDFPageSpec]) throws -> Data {
        guard let source = PDFDocument(url: sourceURL) else {
            throw ProcessingError.pdfLoadFailed(sourceURL.lastPathComponent)
        }
        let output = PDFDocument()
        for spec in specs where spec.sourceIndex >= 0 && spec.sourceIndex < source.pageCount {
            guard let page = source.page(at: spec.sourceIndex) else { continue }
            let normalized = ((spec.rotation % 360) + 360) % 360
            page.rotation = normalized
            output.insert(page, at: output.pageCount)
        }
        guard output.pageCount > 0 else { throw ProcessingError.unsupportedPageOperation }
        return output.dataRepresentation() ?? Data()
    }

    /// 拆分：提取指定页（0 基索引）
    static func extractPages(from url: URL, indices: [Int]) throws -> Data {
        let specs = indices.map { PDFPageSpec(sourceIndex: $0, rotation: 0) }
        return try rebuild(sourceURL: url, specs: specs)
    }

    /// 压缩：逐页重绘并按质量档位 JPEG 编码，保留页面尺寸
    static func compress(url: URL, quality: PDFCompressionQuality,
                         progress: ((Double) -> Void)? = nil,
                         isCancelled: (() -> Bool)? = nil) throws -> Data {
        guard let source = PDFDocument(url: url) else {
            throw ProcessingError.pdfLoadFailed(url.lastPathComponent)
        }
        let output = PDFDocument()
        let total = max(source.pageCount, 1)

        for index in 0..<source.pageCount {
            if isCancelled?() == true { throw ProcessingError.cancelled }
            guard let page = source.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale = quality.renderScale
            let pixelSize = CGSize(width: max(bounds.width * scale, 1),
                                   height: max(bounds.height * scale, 1))
            let imageFormat = UIGraphicsImageRendererFormat.default()
            imageFormat.scale = 1.0
            let imageRenderer = UIGraphicsImageRenderer(size: pixelSize, format: imageFormat)
            let rendered = imageRenderer.image { ctx in
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(CGRect(origin: .zero, size: pixelSize))
                ctx.cgContext.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: ctx.cgContext)
            }
            guard let jpeg = rendered.jpegData(compressionQuality: quality.jpegQuality),
                  let compressedImage = UIImage(data: jpeg) else { continue }

            let pageRenderer = UIGraphicsPDFRenderer(bounds: bounds)
            let singlePageData = pageRenderer.pdfData { ctx in
                ctx.beginPage(withBounds: bounds, pageInfo: [:])
                compressedImage.draw(in: bounds)
            }
            if let singleDoc = PDFDocument(data: singlePageData), let newPage = singleDoc.page(at: 0) {
                output.insert(newPage, at: output.pageCount)
            }
            progress?(Double(index + 1) / Double(total))
        }
        guard output.pageCount > 0 else { throw ProcessingError.pdfCreationFailed }
        return output.dataRepresentation() ?? Data()
    }
}
