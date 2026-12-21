import Foundation
import CoreImage
import Vision
import UIKit

/// 基于 Vision 的纸张边界检测；失败时返回 nil，由调用方使用整幅画面
enum DocumentDetector {
    static func detectQuadrilateral(in image: UIImage) -> Quadrilateral? {
        guard let cgImage = image.cgImage else { return nil }
        let request = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results as? [VNRectangleObservation],
              let rectangle = observations.first else {
            return nil
        }
        // Vision 坐标原点在左下；转换为 UIKit 原点在左上的归一化坐标
        func convert(_ p: CGPoint) -> CodablePoint {
            CodablePoint(x: Double(p.x), y: Double(1.0 - p.y))
        }
        // 略微外扩，避免默认裁掉纸张边缘内容
        let quad = Quadrilateral(tl: convert(rectangle.topLeft),
                                 tr: convert(rectangle.topRight),
                                 br: convert(rectangle.bottomRight),
                                 bl: convert(rectangle.bottomLeft)).inset(-0.008)
        return quad.isValid ? quad : nil
    }
}
