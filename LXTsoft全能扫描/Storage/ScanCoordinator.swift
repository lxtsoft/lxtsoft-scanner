import Foundation
import SwiftUI
import UIKit

/// 后台处理协调器：统一进度、取消、错误与页面重建
final class ScanCoordinator: ObservableObject {
    @Published var isBusy = false
    @Published var progress: Double? = nil
    @Published var statusText: String = ""
    @Published var errorMessage: String? = nil
    @Published var alertMessage: AlertMessage? = nil

    private var cancelFlag = false
    private let library = LocalLibrary.shared

    func begin(_ status: String) {
        cancelFlag = false
        isBusy = true
        progress = 0
        statusText = status
        errorMessage = nil
    }

    func update(progress: Double, status: String? = nil) {
        self.progress = progress
        if let status = status { statusText = status }
    }

    func cancel() {
        cancelFlag = true
        statusText = "正在取消…"
    }

    var isCancelled: Bool { cancelFlag }

    func finish(error: String? = nil) {
        isBusy = false
        progress = nil
        statusText = ""
        if let error = error {
            errorMessage = error
            alertMessage = AlertMessage(message: error)
        }
    }

    /// 导入图片：保存原图、自动边缘检测、生成增强图
    func importPages(images: [UIImage], documentID: UUID,
                     replacePageID: UUID? = nil,
                     settings: EnhancementSettings = .default,
                     autoDetect: Bool = true,
                     autoRotate: Bool = false,
                     alreadyRectified: Bool = false) -> [ScanPage] {
        var result: [ScanPage] = []
        let total = max(images.count, 1)
        for (index, raw) in images.enumerated() {
            if cancelFlag { break }
            let original = ImageProcessing.normalized(raw)
            var rotation = 0
            if !alreadyRectified && autoRotate, let initialQuad = DocumentDetector.detectQuadrilateral(in: original) {
                rotation = inferRotation(image: original, quad: initialQuad)
            }
            let oriented = ImageProcessing.orientedBase(original, rotationDegrees: rotation)
            let quad: Quadrilateral? = alreadyRectified
                ? nil
                : (autoDetect ? (DocumentDetector.detectQuadrilateral(in: oriented) ?? .full) : .full)
            let pageID = replacePageID ?? UUID()
            do {
                let originalName = try library.saveOriginal(original, documentID: documentID, pageID: pageID)
                let enhanced = alreadyRectified
                    ? ImageProcessing.enhance(oriented, settings: settings)
                    : ImageProcessing.rebuildPage(original: original, quad: quad,
                                                   rotationDegrees: rotation, settings: settings)
                let enhancedName = try library.saveEnhanced(enhanced, documentID: documentID, pageID: pageID)
                result.append(ScanPage(id: pageID,
                                       originalFileName: originalName,
                                       enhancedFileName: enhancedName,
                                       quad: quad,
                                       rotationDegrees: rotation,
                                       settings: settings))
            } catch {
                DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            }
            let p = Double(index + 1) / Double(total)
            DispatchQueue.main.async { self.update(progress: p, status: "正在处理第 \(index + 1)/\(images.count) 页") }
        }
        return result
    }

    /// 依据文档四边形长宽比与画面长宽比推断是否需要旋转 90°
    private func inferRotation(image: UIImage, quad: Quadrilateral) -> Int {
        let w = image.size.width, h = image.size.height
        let tl = quad.tl.cgPoint, tr = quad.tr.cgPoint, br = quad.br.cgPoint, bl = quad.bl.cgPoint
        let top = Double(hypot(tr.x - tl.x, tr.y - tl.y) * w)
        let bottom = Double(hypot(br.x - bl.x, br.y - bl.y) * w)
        let left = Double(hypot(bl.x - tl.x, bl.y - tl.y) * h)
        let right = Double(hypot(br.x - tr.x, br.y - tr.y) * h)
        let docW = (top + bottom) / 2
        let docH = (left + right) / 2
        if docH > docW * 1.15 && w > h { return 90 }
        if docW > docH * 1.15 && h > w { return 270 }
        return 0
    }

    /// 从原图重建某一页的增强结果，返回新的增强文件名与预览图
    func rebuild(page: ScanPage, documentID: UUID,
                 settings: EnhancementSettings,
                 quad: Quadrilateral?,
                 rotationDegrees: Int) -> (String, UIImage)? {
        guard let original = library.loadImage(library.originalURL(documentID: documentID, page: page)) else {
            return nil
        }
        let enhanced = ImageProcessing.rebuildPage(original: original, quad: quad,
                                                   rotationDegrees: rotationDegrees,
                                                   settings: settings)
        do {
            let name = try library.saveEnhanced(enhanced, documentID: documentID, pageID: page.id)
            return (name, enhanced)
        } catch {
            DispatchQueue.main.async { self.errorMessage = error.localizedDescription }
            return nil
        }
    }
}
