import Foundation
import CoreImage
import Vision
import UIKit

/// 基于 Vision 的纸张边界检测：文档分割优先，矩形检测回退；失败返回 nil
enum DocumentDetector {
    static func detectQuadrilateral(in image: UIImage) -> Quadrilateral? {
        guard let cgImage = image.cgImage else { return nil }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        // 1. 文档分割：对真实纸张、倾斜拍摄效果最佳
        let segmentation = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([segmentation])) != nil,
           let observations = segmentation.results as? [VNRectangleObservation],
           let first = observations.first {
            let quad = quadrilateral(from: first).inset(-0.012)
            if quad.isValid { return quad }
        }

        // 2. 矩形检测回退：对单色背景上的纸张、打印件更稳健
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 3
        rectangles.minimumConfidence = 0.20
        rectangles.minimumSize = 0.18
        rectangles.minAspectRatio = 0.30
        rectangles.maxAspectRatio = 3.5
        rectangles.allowsUpsideDownRectangles = true
        if (try? handler.perform([rectangles])) != nil,
           let observations = rectangles.results as? [VNRectangleObservation],
           let best = observations.max(by: { $0.confidence < $1.confidence }) {
            let quad = quadrilateral(from: best).inset(-0.012)
            if quad.isValid { return quad }
        }
        return nil
    }

    /// Vision 坐标原点在左下；转换为 UIKit 原点在左上的归一化坐标
    private static func quadrilateral(from observation: VNRectangleObservation) -> Quadrilateral {
        func convert(_ p: CGPoint) -> CodablePoint {
            CodablePoint(x: Double(p.x), y: Double(1.0 - p.y))
        }
        return Quadrilateral(tl: convert(observation.topLeft),
                             tr: convert(observation.topRight),
                             br: convert(observation.bottomRight),
                             bl: convert(observation.bottomLeft))
    }
}
