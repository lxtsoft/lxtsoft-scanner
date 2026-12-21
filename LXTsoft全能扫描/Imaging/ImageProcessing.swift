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

    // MARK: - 透视矫正（Core Image 内建矫正，坐标系由文档分割成图明确定义）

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

    /// 背景光照场归一化（去阴影、去黄底、白底还原）+ 对比度 + 锐化 + 自适应二值化
    static func enhance(_ image: UIImage, settings: EnhancementSettings) -> UIImage {
        guard let cg = image.cgImage else { return image }
        if settings == .passthrough { return image }

        let w0 = cg.width, h0 = cg.height
        guard w0 > 32, h0 > 32 else { return image }

        // 限制处理分辨率，兼顾清晰度、速度与内存
        let maxSide = 2800.0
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

        // 1. 亮度图
        var gray = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            gray[i] = 0.299 * Float(bytes[o]) + 0.587 * Float(bytes[o + 1]) + 0.114 * Float(bytes[o + 2])
        }

        // 2. 背景光照场估计：粗网格亮部统计（避开深色文字）+ 多轮平滑
        let step = max(1, min(w, h) / 140)
        let bw = (w + step - 1) / step
        let bh = (h + step - 1) / step
        var bgSmall = [Float](repeating: 0, count: bw * bh)
        for by in 0..<bh {
            let y0 = by * step
            let y1 = min(y0 + step, h)
            for bx in 0..<bw {
                let x0 = bx * step
                let x1 = min(x0 + step, w)
                var maxV: Float = 0
                var sum: Float = 0
                var n = 0
                for y in y0..<y1 {
                    let row = y * w
                    for x in x0..<x1 {
                        let v = gray[row + x]
                        if v > maxV { maxV = v }
                        sum += v
                        n += 1
                    }
                }
                let avg = n > 0 ? sum / Float(n) : 210
                bgSmall[by * bw + bx] = 0.65 * maxV + 0.35 * avg
            }
        }
        let smoothRadius = max(2, min(bw, bh) / 22)
        var bgSmooth = boxBlur(bgSmall, width: bw, height: bh, radius: smoothRadius)
        bgSmooth = boxBlur(bgSmooth, width: bw, height: bh, radius: smoothRadius)
        bgSmooth = boxBlur(bgSmooth, width: bw, height: bh, radius: max(1, smoothRadius / 2))

        // 3. 逐像素背景除法归一化：将不均匀光照与阴影拉平为干净白底
        let normalizeStrength: Float = settings.backgroundCleanup ? 1.0 : (settings.shadowRemoval ? 0.75 : 0.0)
        let contrastGain = Float(max(settings.contrast, 0.5))
        let brightnessOffset = Float(settings.brightness) * 180.0
        var enhanced = [Float](repeating: 0, count: count)
        var gains = [Float](repeating: 1.0, count: count)

        for y in 0..<h {
            let gy = min(Float(y) / Float(step) - 0.5, Float(bh - 1))
            let y0 = max(0, Int(floor(gy)))
            let y1 = min(bh - 1, y0 + 1)
            let fy = max(0, min(1, gy - Float(y0)))
            for x in 0..<w {
                let gx = min(Float(x) / Float(step) - 0.5, Float(bw - 1))
                let x0 = max(0, Int(floor(gx)))
                let x1 = min(bw - 1, x0 + 1)
                let fx = max(0, min(1, gx - Float(x0)))
                let b00 = bgSmooth[y0 * bw + x0]
                let b10 = bgSmooth[y0 * bw + x1]
                let b01 = bgSmooth[y1 * bw + x0]
                let b11 = bgSmooth[y1 * bw + x1]
                let bg = (b00 * (1 - fx) + b10 * fx) * (1 - fy) + (b01 * (1 - fx) + b11 * fx) * fy
                let safeBG = max(bg, 55)
                let rawGain = min(2.8, max(0.65, 232.0 / safeBG))
                let gain = 1.0 + (rawGain - 1.0) * normalizeStrength
                let idx = y * w + x
                gains[idx] = gain
                let normalized = gray[idx] * gain
                enhanced[idx] = min(255, max(0, (normalized - 128) * contrastGain + 128 + brightnessOffset))
            }
        }

        // 4. 轻度降噪，抑制拍摄噪点与斑纹
        if settings.denoise > 0.001 {
            let smooth = boxBlur(enhanced, width: w, height: h, radius: 1)
            let d = Float(settings.denoise) * 0.35
            for i in 0..<count {
                enhanced[i] = enhanced[i] * (1 - d) + smooth[i] * d
            }
        }

        // 5. 轻度反锐化掩模：增强文字边缘清晰度而不产生明显光晕
        if settings.sharpness > 0.001 {
            let blurred = boxBlur(enhanced, width: w, height: h, radius: 1)
            let k = Float(settings.sharpness) * 0.9
            for i in 0..<count {
                enhanced[i] = min(255, max(0, enhanced[i] + k * (enhanced[i] - blurred[i])))
            }
        }

        // 6. 黑白模式：局部自适应阈值二值化（保留细笔画与抗锯齿）
        var binary: [Float]? = nil
        if settings.mode == .blackAndWhite {
            let radius = max(4, min(w, h) / 110)
            let localMean = boxBlur(enhanced, width: w, height: h, radius: radius)
            var result = [Float](repeating: 255, count: count)
            for i in 0..<count {
                let threshold = min(215, max(55, localMean[i] * 0.90))
                let delta = enhanced[i] - threshold
                result[i] = delta < -8 ? 0 : (delta > 8 ? 255 : (delta + 8) / 16 * 255)
            }
            binary = result
        }

        // 7. 写回像素
        for i in 0..<count {
            let o = i * 4
            switch settings.mode {
            case .color:
                let g = gains[i]
                for c in 0..<3 {
                    let v = Float(bytes[o + c]) * g
                    bytes[o + c] = UInt8(min(255, max(0, (v - 128) * contrastGain + 128 + brightnessOffset)))
                }
            case .grayscale:
                let v = UInt8(min(255, max(0, enhanced[i])))
                bytes[o] = v
                bytes[o + 1] = v
                bytes[o + 2] = v
            case .blackAndWhite:
                let v = UInt8(min(255, max(0, binary?[i] ?? enhanced[i])))
                bytes[o] = v
                bytes[o + 1] = v
                bytes[o + 2] = v
            }
            bytes[o + 3] = 255
        }

        guard let outCG = ctx.makeImage() else { return image }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: .up)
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
