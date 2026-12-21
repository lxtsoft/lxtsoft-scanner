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
            : image.size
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

    /// 白平衡去黄 + 温和光照归一化 + 局部对比度与浅墨加深 + 反锐化掩模
    /// 对浅色手写墨迹与非均匀光照的纸张尤其有效，避免简单提亮把文字洗白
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

        // 1. 亮度与亮部白平衡统计（只统计亮部，避免文字颜色干扰）
        var gray = [Float](repeating: 0, count: count)
        var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, brightN: Float = 0
        for i in 0..<count {
            let o = i * 4
            let r = Float(bytes[o]), g = Float(bytes[o + 1]), b = Float(bytes[o + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            gray[i] = lum
            if lum > 145 {
                sumR += r; sumG += g; sumB += b; brightN += 1
            }
        }
        var wb = [Float](repeating: 1.0, count: 3)
        if brightN > Float(count) * 0.02 {
            let avgR = sumR / brightN, avgG = sumG / brightN, avgB = sumB / brightN
            let target = (avgR + avgG + avgB) / 3.0
            wb[0] = min(1.35, max(0.72, target / max(avgR, 40)))
            wb[1] = min(1.35, max(0.72, target / max(avgG, 40)))
            wb[2] = min(1.35, max(0.72, target / max(avgB, 40)))
        }

        // 2. 背景光照场估计：粗网格亮部均值 + 多轮平滑
        let step = max(1, min(w, h) / 120)
        let bw = (w + step - 1) / step
        let bh = (h + step - 1) / step
        var bgSmall = [Float](repeating: 0, count: bw * bh)
        for by in 0..<bh {
            let y0 = by * step, y1 = min(y0 + step, h)
            for bx in 0..<bw {
                let x0 = bx * step, x1 = min(x0 + step, w)
                var sum: Float = 0, n = 0, mx: Float = 0
                for y in y0..<y1 {
                    let row = y * w
                    for x in x0..<x1 {
                        let v = gray[row + x]
                        if v > 140 { sum += v; n += 1 }
                        if v > mx { mx = v }
                    }
                }
                let brightAvg = n > 0 ? sum / Float(n) : max(mx, 120)
                bgSmall[by * bw + bx] = n > 0 ? (0.25 * mx + 0.75 * brightAvg) : max(mx, 120)
            }
        }
        let blurR = max(2, min(bw, bh) / 20)
        var bgSmooth = boxBlur(bgSmall, width: bw, height: bh, radius: blurR)
        bgSmooth = boxBlur(bgSmooth, width: bw, height: bh, radius: blurR)
        bgSmooth = boxBlur(bgSmooth, width: bw, height: bh, radius: 1)

        // 3. 温和背景归一化 + 白平衡；高光保护避免把已发亮的纸面继续推白
        let normStrength: Float = settings.backgroundCleanup ? 0.85 : (settings.shadowRemoval ? 0.60 : 0.0)
        var normalized = [Float](repeating: 0, count: count)
        for y in 0..<h {
            let gy = min(Float(y) / Float(step) - 0.5, Float(bh - 1))
            let y0i = max(0, Int(floor(gy))), y1i = min(bh - 1, y0i + 1)
            let fy = max(0, min(1, gy - Float(y0i)))
            for x in 0..<w {
                let gx = min(Float(x) / Float(step) - 0.5, Float(bw - 1))
                let x0i = max(0, Int(floor(gx))), x1i = min(bw - 1, x0i + 1)
                let fx = max(0, min(1, gx - Float(x0i)))
                let bg = (bgSmooth[y0i * bw + x0i] * (1 - fx) + bgSmooth[y0i * bw + x1i] * fx) * (1 - fy)
                       + (bgSmooth[y1i * bw + x0i] * (1 - fx) + bgSmooth[y1i * bw + x1i] * fx) * fy
                let rawGain = min(1.55, max(0.85, 222.0 / max(bg, 60)))
                let gain = 1.0 + (rawGain - 1.0) * normStrength
                let idx = y * w + x, o = idx * 4
                var lum: Float = 0
                for c in 0..<3 {
                    let src = Float(bytes[o + c])
                    var v = src * wb[c] * gain
                    let guardFactor = min(1.0, max(0.0, (242.0 - src) / 55.0))
                    v = src + (v - src) * (0.35 + 0.65 * guardFactor)
                    v = min(255, max(0, v))
                    bytes[o + c] = UInt8(v)
                    lum += (c == 0 ? 0.299 : (c == 1 ? 0.587 : 0.114)) * v
                }
                normalized[idx] = lum
            }
        }

        // 4. 局部对比度增强 + 浅墨加深曲线（核心：把淡字从浅色纸面中拉出来）
        let localRadius = max(3, min(w, h) / 80)
        let localMean = boxBlur(normalized, width: w, height: h, radius: localRadius)
        let detailGain = 1.02 + Float(max(settings.contrast, 0.5)) * 0.30
        let curveMix: Float = (settings.backgroundCleanup || settings.shadowRemoval) ? 1.0 : 0.35
        let brightnessOffset = Float(settings.brightness) * 140.0
        var readable = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let v = normalized[i]
            let m = localMean[i]
            var out = m + (v - m) * detailGain
            let curved = inkToneCurve(out)
            out = out * (1 - curveMix) + curved * curveMix + brightnessOffset
            readable[i] = min(255, max(0, out))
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
                let delta = readable[i] - normalized[i]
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

    /// 分段色调曲线：压深中间调与浅墨（130~215），保护 225+ 纸白
    private static func inkToneCurve(_ v: Float) -> Float {
        if v <= 80 { return v * 0.65 }
        if v <= 130 { return 52 + (v - 80) * 34.0 / 50.0 }
        if v <= 165 { return 86 + (v - 130) * 26.0 / 35.0 }
        if v <= 195 { return 112 + (v - 165) * 46.0 / 30.0 }
        if v <= 215 { return 158 + (v - 195) * 40.0 / 20.0 }
        if v <= 232 { return 198 + (v - 215) * 37.0 / 17.0 }
        return 235 + (v - 232) * 15.0 / 23.0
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
