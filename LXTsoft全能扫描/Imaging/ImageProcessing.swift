import UIKit
import CoreImage
import Foundation

/// 图像处理管线：方向归一化、透视矫正、智能文档增强
/// 所有处理均从原图重新计算，保证非破坏性与可撤销
enum ImageProcessing {

    // MARK: - 方向

    /// 将 EXIF 方向烘焙到像素，避免 Core Image 坐标系偏差
    static func normalized(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    static func rotate(_ image: UIImage, degrees: Int) -> UIImage {
        let angle = ((degrees % 360) + 360) % 360
        guard angle != 0 else { return image }
        let newSize: CGSize = (angle == 90 || angle == 270)
            ? CGSize(width: image.size.height, height: image.size.width)
            : CGSize(width: image.size.width, height: image.size.height)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            cg.rotate(by: CGFloat(angle) * .pi / 180)
            cg.translateBy(x: -image.size.width / 2, y: -image.size.height / 2)
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    static func orientedBase(_ image: UIImage, rotationDegrees: Int) -> UIImage {
        rotate(normalized(image), degrees: rotationDegrees)
    }

    // MARK: - 透视矫正（Core Image 内建矫正，坐标系由文档分割结果明确定义）

    static func perspectiveCorrect(_ image: UIImage, quad: Quadrilateral?) -> UIImage {
        guard let quad = quad, quad.isValid, quad != .full, let cgImage = image.cgImage else {
            return image
        }
        let source = CIImage(cgImage: cgImage)
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        // 检测结果为 UIKit 坐标（原点左上），Core Image 原点在左下，故翻转 y
        func point(_ p: CodablePoint) -> CIVector {
            CIVector(x: CGFloat(p.x) * w, y: (1.0 - CGFloat(p.y)) * h)
        }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return image }
        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(point(quad.tl), forKey: "inputTopLeft")
        filter.setValue(point(quad.tr), forKey: "inputTopRight")
        filter.setValue(point(quad.br), forKey: "inputBottomRight")
        filter.setValue(point(quad.bl), forKey: "inputBottomLeft")
        guard let output = filter.outputImage else { return image }
        guard let outCG = CIContext().createCGImage(output, from: output.extent) else { return image }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: .up)
    }

    // MARK: - 智能文档增强

    /// 百分位白点/黑点自适应对比度拉伸：把发灰的纸面还原为白底、把浅墨拉深，
    /// 再叠加局部对比度与反锐化掩模。拉伸由直方图百分位自适应，画面本身干净时接近恒等，不会过冲。
    static func enhance(_ image: UIImage, settings: EnhancementSettings) -> UIImage {
        guard let cg = image.cgImage else { return image }
        if settings == .passthrough { return image }

        let w0 = cg.width, h0 = cg.height
        guard w0 > 32, h0 > 32 else { return image }

        let maxSide = 2400.0
        let factor = min(1.0, maxSide / Double(max(w0, h0)))
        let w = max(16, Int(round(Double(w0) * factor)))
        let h = max(16, Int(round(Double(h0) * factor)))
        let count = w * h
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        defer { bytes.deallocate() }

        guard let ctx = CGContext(data: bytes, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // 1. 灰度直方图 + 亮部直方图 + 亮部白平衡统计
        var hist = [Int](repeating: 0, count: 256)
        var brightHist = [Int](repeating: 0, count: 256)
        var brightCount = 0
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, brightN: Float = 0
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]), g = Float(bytes[o + 1]), b = Float(bytes[o + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let bin = min(255, max(0, Int(lum)))
            hist[bin] += 1
            if lum > 140 {
                brightHist[bin] += 1
                brightCount += 1
            }
            if lum > 170 {
                sumR += r; sumG += g; sumB += b; brightN += 1
            }
        }
        var wb = [Float](repeating: 1.0, count: 3)
        if brightN > Float(count) * 0.02 {
            let avgR = sumR / brightN, avgG = sumG / brightN, avgB = sumB / brightN
            let target = (avgR + avgG + avgB) / 3.0
            wb[0] = min(1.30, max(0.78, target / max(avgR, 40)))
            wb[1] = min(1.30, max(0.78, target / max(avgG, 40)))
            wb[2] = min(1.30, max(0.78, target / max(avgB, 40)))
        }

        // 2. 亮部主导的白点与全局低位黑点
        // 深色背景占大面积时，全局百分位会被背景主导，导致纸面被压暗；
        // 故白点只统计亮部像素（纸张），避免背景污染。
        let whitePoint: Float
        let blackPoint: Float
        if Double(brightCount) > Double(count) * 0.05 {
            whitePoint = percentile(brightHist, count: brightCount, fraction: 0.55,
                                    floorValue: 200, ceilValue: 252)
            blackPoint = percentile(hist, count: count, fraction: 0.02,
                                    floorValue: 6, ceilValue: 55)
        } else {
            whitePoint = percentile(hist, count: count, fraction: 0.88,
                                    floorValue: 190, ceilValue: 252)
            blackPoint = percentile(hist, count: count, fraction: 0.03,
                                    floorValue: 6, ceilValue: 90)
        }
        let span = max(60, whitePoint - blackPoint)

        // 3. 白平衡 + 对比度拉伸；以灰度增益施加到 RGB，保留去黄后的纸色
        var stretched = [Float](repeating: 0, count: count)
        let strength = stretchStrength(settings: settings)
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]) * wb[0]
            let g = Float(bytes[o + 1]) * wb[1]
            let b = Float(bytes[o + 2]) * wb[2]
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            var target = (lum - blackPoint) / span * 255.0
            target = min(255, max(0, target))
            // 混合原灰度与目标灰度，strength 控制增强强度
            let mixed = lum + (target - lum) * strength
            stretched[i] = min(255, max(0, mixed))
            let gain = min(1.55, max(0.75, mixed / max(lum, 1)))
            bytes[o] = UInt8(min(255, max(0, r * gain)))
            bytes[o + 1] = UInt8(min(255, max(0, g * gain)))
            bytes[o + 2] = UInt8(min(255, max(0, b * gain)))
            bytes[o + 3] = 255
        }

        // 4. 局部对比度细节增强
        let localRadius = max(3, min(w, h) / 80)
        let localMean = boxBlur(stretched, width: w, height: h, radius: localRadius)
        let detailGain = 1.06 + Float(max(settings.contrast, 0.5) - 1.0) * 0.6
        let brightnessOffset = Float(settings.brightness) * 120.0
        var readable = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let v = localMean[i] + (stretched[i] - localMean[i]) * detailGain + brightnessOffset
            readable[i] = min(255, max(0, v))
        }

        // 5. 轻度降噪
        if settings.denoise > 0.001 {
            let smooth = boxBlur(readable, width: w, height: h, radius: 1)
            let d = Float(settings.denoise) * 0.25
            for i in 0..<count {
                readable[i] = readable[i] * (1 - d) + smooth[i] * d
            }
        }

        // 6. 反锐化掩模：强化文字与线条边缘
        if settings.sharpness > 0.001 {
            let blurred = boxBlur(readable, width: w, height: h, radius: 1)
            let k = Float(settings.sharpness) * 0.85
            for i in 0..<count {
                readable[i] = min(255, max(0, readable[i] + k * (readable[i] - blurred[i])))
            }
        }

        // 7. 黑白模式：局部自适应阈值二值化（保留细笔画与抗锯齿）
        var binary: [Float]? = nil
        if settings.mode == .blackAndWhite {
            let radius = max(4, min(w, h) / 110)
            let local = boxBlur(readable, width: w, height: h, radius: radius)
            var result = [Float](repeating: 255, count: count)
            for i in 0..<count {
                let threshold = min(220, max(55, local[i] * 0.93 + 4))
                let delta = readable[i] - threshold
                result[i] = delta < -9 ? 0 : (delta > 9 ? 255 : (delta + 9) / 18 * 255)
            }
            binary = result
        }

        // 8. 写回像素：彩色模式以明暗增量方式叠加，保留去黄后的纸色
        for i in 0..<count {
            let o = i * 4
            switch settings.mode {
            case .color:
                let delta = readable[i] - stretched[i]
                for c in 0..<3 {
                    bytes[o + c] = UInt8(min(255, max(0, Float(bytes[o + c]) + delta)))
                }
            case .grayscale:
                let v = UInt8(min(255, max(0, readable[i])))
                bytes[o] = v; bytes[o + 1] = v; bytes[o + 2] = v
            case .blackAndWhite:
                let v = UInt8(min(255, max(0, binary?[i] ?? readable[i])))
                bytes[o] = v; bytes[o + 1] = v; bytes[o + 2] = v
            }
            bytes[o + 3] = 255
        }

        guard let outCG = ctx.makeImage() else { return image }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: .up)
    }

    /// 直方图百分位，并夹在 [floorValue, ceilValue]，防止极端图像过冲
    private static func percentile(_ hist: [Int], count: Int,
                                   fraction: Double,
                                   floorValue: Float, ceilValue: Float) -> Float {
        let target = Int(Double(count) * fraction)
        var acc = 0
        for t in 0..<256 {
            acc += hist[t]
            if acc >= target {
                return min(ceilValue, max(floorValue, Float(t)))
            }
        }
        return ceilValue
    }

    /// 已由系统 VisionKit 完成矫正的页面用较弱拉伸，普通照片用完整拉伸
    private static func stretchStrength(settings: EnhancementSettings) -> Float {
        if settings.shadowRemoval || settings.backgroundCleanup { return 1.0 }
        return 0.72
    }

    /// 可分离滑动窗口均值滤波，O(宽×高)
    private static func boxBlur(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        let r = max(0, radius)
        guard r > 0, width > 0, height > 0, input.count == width * height else { return input }
        let window = Float(2 * r + 1)
        var temp = [Float](repeating: 0, count: input.count)
        var out = [Float](repeating: 0, count: input.count)

        for y in 0..<height {
            let row = y * width
            var sum: Float = 0
            for x in -r...r { sum += input[row + min(max(x, 0), width - 1)] }
            for x in 0..<width {
                temp[row + x] = sum / window
                sum += input[row + min(width - 1, x + r + 1)] - input[row + max(0, x - r)]
            }
        }
        for x in 0..<width {
            var sum: Float = 0
            for y in -r...r { sum += temp[min(max(y, 0), height - 1) * width + x] }
            for y in 0..<height {
                out[y * width + x] = sum / window
                sum += temp[min(height - 1, y + r + 1) * width + x] - temp[max(0, y - r) * width + x]
            }
        }
        return out
    }

    /// 从原图重建当前增强版本（非破坏性）
    static func rebuildPage(original: UIImage, quad: Quadrilateral?,
                            rotationDegrees: Int, settings: EnhancementSettings) -> UIImage {
        let base = orientedBase(original, rotationDegrees: rotationDegrees)
        let corrected = perspectiveCorrect(base, quad: quad)
        return enhance(corrected, settings: settings)
    }
}
