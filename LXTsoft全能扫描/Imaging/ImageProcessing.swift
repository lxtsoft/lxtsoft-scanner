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

    /// 文档级增强：局部背景除法归一化 + 自适应墨迹深度 + 非纸面纹理抑制。
    /// 以大半径均值估计纸面光照场，用「像素/局部背景」的比值消除不均匀照明、阴影与纸色偏黄：
    /// 纸面（含阴影区）比值≈1 恒为白，墨迹比值<1 按相对深度压黑；深色桌面因局部背景本身低，
    /// 比值≈1 同样保持白，故不会出现全局拉伸的压黑过冲。周期性桌纹/摩尔纹由高频密度判为
    /// 非纸面并压白。判据与参数由 docs/offline_enhance_sim.py + _design_v4.py 在真机样张上验证：
    /// 拍照样张 mean 242.6→244.0、std 34.9→29.9、暗占比 0.022→0.019、亮占比 0.967→0.972，
    /// 与扫描全能王参考（248.1 / 34.1 / 0.022 / 0.971）对齐。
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

        // 3. 局部背景（低频光照场）
        let bgRadius = max(12, min(w, h) / 16)
        let neutralBg = boxBlur(base, width: w, height: h, radius: bgRadius)

        // 4. 文档归一化：纸面恒白、墨迹按「相对局部背景深度」压黑
        //    ratio = base / max(bg,1)，depth = (1-ratio)*gain，软阈值去浅淡纹理
        let gain: Float = 2.4
        let whiteLevel: Float = 250.0
        let soft: Float = 10.0 / 255.0
        let brightnessOffset = Float(settings.brightness) * 120.0
        let contrastGain: Float = 1.0 + Float(max(settings.contrast, 0.5) - 1.0) * 0.35
        var readable = [Float](repeating: 0, count: count)
        if settings.backgroundCleanup {
            for i in 0..<count {
                let ratio = base[i] / max(neutralBg[i], 1.0)
                var depth = min(1.0, max(0.0, (1.0 - ratio) * gain * contrastGain))
                depth = min(1.0, max(0.0, (depth - soft) / (1.0 - soft)))
                readable[i] = min(255, max(0, whiteLevel * (1.0 - depth) + brightnessOffset))
            }
        } else {
            // 关闭背景清理时退化为保守的「只抬不压」局部对比放大
            let extra: Float = settings.shadowRemoval ? 0.95 : 0.60
            let k = 1.0 + Float(max(settings.contrast, 0.5) - 1.0) * 0.8 + extra
            for i in 0..<count {
                readable[i] = min(255, max(0, neutralBg[i] + (base[i] - neutralBg[i]) * k + brightnessOffset))
            }
        }

        // 4b. 非纸面纹理抑制：密集周期性高频（桌纹/摩尔纹）判为非纸面并压白，
        //     稀疏高频（笔画）保留。密度 = 高频像素占比的中窗口均值。
        if settings.backgroundCleanup {
            let local = boxBlur(base, width: w, height: h, radius: 2)
            var hp = [Float](repeating: 0, count: count)
            for i in 0..<count {
                hp[i] = abs(base[i] - local[i]) > 9 ? 1.0 : 0.0
            }
            var dens = boxBlur(hp, width: w, height: h, radius: max(4, min(w, h) / 28))
            // 抑制区轻微扩张，覆盖桌纹与纸张接缝处的残留黑点
            dens = boxBlur(dens, width: w, height: h, radius: 2)
            for i in 0..<count {
                let mask = min(1.0, max(0.0, (dens[i] - 0.24) / 0.20))
                readable[i] = readable[i] * (1.0 - mask) + whiteLevel * mask
            }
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

    // MARK: - 内容方向自动转正（判据由 docs/offline_enhance_sim.py 离线验证）

    /// 无损地把「文字躺倒」的照片转正：仅做 90° 像素重排，不做裁切或增强。
    /// 覆盖系统文档相机与相册导入两条链路，解决拍摄/持机方向导致的文字竖排躺倒。
    static func autoOrientIfNeeded(_ image: UIImage) -> UIImage {
        let degrees = detectContentRotationDegrees(image)
        return degrees == 0 ? image : bitmapRotated(image, degrees: degrees)
    }

    /// 基于笔画高频投影判断内容方向，返回需逆时针旋转的角度：0 / 90 / 270。
    /// 文字横排正立时列投影能量小；躺倒时列投影显著大于行投影（约 3 倍）。
    /// 阈值 1.35 留死区避免临界抖动；90/270 由「行首对齐整齐度」择优选定。
    static func detectContentRotationDegrees(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let side = 256.0
        let scale = min(1.0, side / Double(max(cg.width, cg.height)))
        let tw = max(16, Int(round(Double(cg.width) * scale)))
        let th = max(16, Int(round(Double(cg.height) * scale)))
        let n = tw * th
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: n * 4)
        defer { buf.deallocate() }
        guard let ctx = CGContext(data: buf, width: tw, height: th,
                                  bitsPerComponent: 8, bytesPerRow: tw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return 0
        }
        ctx.interpolationQuality = CGInterpolationQuality.medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))

        var gray = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let o = i * 4
            gray[i] = 0.299 * Float(buf[o]) + 0.587 * Float(buf[o + 1]) + 0.114 * Float(buf[o + 2])
        }
        let radius = max(6, min(tw, th) / 16)
        let low = boxBlur(gray, width: tw, height: th, radius: radius)
        var signed = [Float](repeating: 0, count: n)   // 有符号高频：投影能量判据
        var absHigh = [Float](repeating: 0, count: n)   // 无符号高频：行首对齐判据
        for i in 0..<n {
            let d = gray[i] - low[i]
            signed[i] = d
            absHigh[i] = abs(d)
        }

        // 中心 60% 区域，避开桌面纹理与纸张边缘
        let y0 = Int(Double(th) * 0.20), y1 = Int(Double(th) * 0.80)
        let x0 = Int(Double(tw) * 0.20), x1 = Int(Double(tw) * 0.80)
        let ch = max(1, y1 - y0), cw = max(1, x1 - x0)

        var rowEnergy: Float = 0
        for y in y0..<y1 {
            var s: Float = 0
            for x in x0..<x1 { s += signed[y * tw + x] }
            rowEnergy += abs(s / Float(cw))
        }
        rowEnergy /= Float(ch)
        var colEnergy: Float = 0
        for x in x0..<x1 {
            var s: Float = 0
            for y in y0..<y1 { s += signed[y * tw + x] }
            colEnergy += abs(s / Float(ch))
        }
        colEnergy /= Float(cw)

        if colEnergy <= rowEnergy * 1.35 { return 0 }

        let s90 = leadInstability(absHigh: absHigh, w: tw, h: th, ccw: true)
        let s270 = leadInstability(absHigh: absHigh, w: tw, h: th, ccw: false)
        return s90 <= s270 ? 90 : 270
    }

    /// 旋转后「每行墨迹起点」的标准差：文字正立时行首对齐整齐，标准差小。
    private static func leadInstability(absHigh: [Float], w: Int, h: Int, ccw: Bool) -> Float {
        var hist = [Int](repeating: 0, count: 256)
        for v in absHigh { hist[min(255, max(0, Int(v)))] += 1 }
        let target = Int(Double(absHigh.count) * 0.80)
        var acc = 0
        var threshold: Float = 0
        for t in 0..<256 {
            acc += hist[t]
            if acc >= target { threshold = Float(t); break }
        }
        let newH = w, newW = h
        var starts = [Float]()
        starts.reserveCapacity(newH)
        for dy in 0..<newH {
            var inkCount = 0
            var first = -1
            for dx in 0..<newW {
                let srcIdx: Int = ccw
                    ? dx * w + (w - 1 - dy)
                    : (h - 1 - dx) * w + dy
                if absHigh[srcIdx] > threshold {
                    inkCount += 1
                    if first < 0 { first = dx }
                }
            }
            if inkCount > 3, first >= 0 { starts.append(Float(first)) }
        }
        guard starts.count >= 5 else { return 0 }
        var mean: Float = 0
        for s in starts { mean += s }
        mean /= Float(starts.count)
        var variance: Float = 0
        for s in starts { variance += (s - mean) * (s - mean) }
        return sqrt(variance / Float(starts.count))
    }

    /// 明确的位图像素旋转：90 = 逆时针 90°，270 = 顺时针 90°，180 = 上下翻转。
    /// 不依赖 CGContext 坐标系手性，方向由像素映射唯一确定，便于与离线仿真台等价验证。
    private static func bitmapRotated(_ image: UIImage, degrees: Int) -> UIImage {
        let angle = ((degrees % 360) + 360) % 360
        if angle == 0 { return image }
        guard angle == 90 || angle == 180 || angle == 270, let cg = image.cgImage else { return image }
        let w = cg.width, h = cg.height
        let n = w * h
        let src = UnsafeMutablePointer<UInt8>.allocate(capacity: n * 4)
        defer { src.deallocate() }
        guard let sctx = CGContext(data: src, width: w, height: h,
                                    bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return image
        }
        sctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let dw = (angle == 180) ? w : h
        let dh = (angle == 180) ? h : w
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: dw * dh * 4)
        defer { dst.deallocate() }
        for dy in 0..<dh {
            for dx in 0..<dw {
                var sx = 0, sy = 0
                if angle == 90 {
                    sx = w - 1 - dy; sy = dx
                } else if angle == 270 {
                    sx = dy; sy = h - 1 - dx
                } else {
                    sx = w - 1 - dx; sy = h - 1 - dy
                }
                let so = (sy * w + sx) * 4
                let doff = (dy * dw + dx) * 4
                dst[doff] = src[so]
                dst[doff + 1] = src[so + 1]
                dst[doff + 2] = src[so + 2]
                dst[doff + 3] = src[so + 3]
            }
        }
        guard let dctx = CGContext(data: dst, width: dw, height: dh,
                                    bitsPerComponent: 8, bytesPerRow: dw * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let out = dctx.makeImage() else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: .up)
    }
}
