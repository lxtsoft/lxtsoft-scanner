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

    /// 局部背景归一化 + 墨迹对比度放大。
    /// 与全局百分位拉伸不同，本算法保证「局部背景只抬不压」：以大半径均值估计纸面光照场，
    /// 把纸面锚到接近白色（仅抬升、上限受限），再以局部均值为中心放大墨迹与纸面的差，
    /// 因此深色桌面/阴影不会被压黑，浅色字迹被加深，且不会两极分化过冲。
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

        // 1. 亮部白平衡统计（去黄/去色偏）
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, brightN: Float = 0
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]), g = Float(bytes[o + 1]), b = Float(bytes[o + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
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

        // 2. 白平衡后的灰度基准 base
        var base = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]) * wb[0]
            let g = Float(bytes[o + 1]) * wb[1]
            let b = Float(bytes[o + 2]) * wb[2]
            base[i] = 0.299 * r + 0.587 * g + 0.114 * b
        }

        // 3. 局部背景（低频光照场）：差值基准，不参与压暗
        let bgRadius = max(10, min(w, h) / 22)
        let neutralBg = boxBlur(base, width: w, height: h, radius: bgRadius)

        // 4. 由局部背景直方图估计纸面白点，计算「只抬不压」的背景抬升量
        var bgHist = [Int](repeating: 0, count: 256)
        for i in 0..<count { bgHist[min(255, max(0, Int(neutralBg[i])))] += 1 }
        let paper = percentile(bgHist, count: count, fraction: 0.72,
                               floorValue: 120, ceilValue: 250)
        let lift: Float = settings.backgroundCleanup ? min(52, max(0, 240 - paper)) : 0

        // 5. 以「抬升后的局部背景」为中心放大墨迹对比度；背景本身只抬不压
        let extra: Float = settings.shadowRemoval ? 0.95 : 0.60
        let k = 1.0 + Float(max(settings.contrast, 0.5) - 1.0) * 0.8 + extra
        let brightnessOffset = Float(settings.brightness) * 120.0
        var readable = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let targetBg = min(250, max(0, neutralBg[i] + lift))
            readable[i] = min(255, max(0, targetBg + (base[i] - neutralBg[i]) * k + brightnessOffset))
        }

        // 6. 轻度降噪
        if settings.denoise > 0.001 {
            let smooth = boxBlur(readable, width: w, height: h, radius: 1)
            let d = Float(settings.denoise) * 0.25
            for i in 0..<count {
                readable[i] = readable[i] * (1 - d) + smooth[i] * d
            }
        }

        // 7. 反锐化掩模：强化文字与线条边缘
        if settings.sharpness > 0.001 {
            let blurred = boxBlur(readable, width: w, height: h, radius: 1)
            let ks = Float(settings.sharpness) * 0.85
            for i in 0..<count {
                readable[i] = min(255, max(0, readable[i] + ks * (readable[i] - blurred[i])))
            }
        }

        // 8. 黑白模式：局部自适应阈值二值化（保留细笔画与抗锯齿）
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

        // 9. 写回像素：彩色模式以明暗增量叠加，保留去黄后的纸色
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]) * wb[0]
            let g = Float(bytes[o + 1]) * wb[1]
            let b = Float(bytes[o + 2]) * wb[2]
            switch settings.mode {
            case .color:
                let delta = readable[i] - base[i]
                bytes[o] = UInt8(min(255, max(0, r + delta)))
                bytes[o + 1] = UInt8(min(255, max(0, g + delta)))
                bytes[o + 2] = UInt8(min(255, max(0, b + delta)))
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
