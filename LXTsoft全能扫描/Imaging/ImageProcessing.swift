import UIKit
import CoreImage
import Foundation

/// 图像处理管线：方向归一化、单应性透视矫正、保真增强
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

    // MARK: - 透视矫正（基于 Accelerate/CPU 的确定性单应性逆映射）

    static func perspectiveCorrect(_ image: UIImage, quad: Quadrilateral?) -> UIImage {
        guard let quad = quad, quad.isValid, let cgImage = image.cgImage else { return image }

        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 16, srcH > 16 else { return image }

        let tl = pixelPoint(quad.tl, srcW, srcH)
        let tr = pixelPoint(quad.tr, srcW, srcH)
        let br = pixelPoint(quad.br, srcW, srcH)
        let bl = pixelPoint(quad.bl, srcW, srcH)

        let topLen = distance(tl, tr)
        let bottomLen = distance(bl, br)
        let leftLen = distance(tl, bl)
        let rightLen = distance(tr, br)
        let rawW = (topLen + bottomLen) / 2
        let rawH = (leftLen + rightLen) / 2
        let maxSide = 3200.0
        let scale = min(1.0, maxSide / max(rawW, rawH))
        let outW = max(16, Int(round(rawW * scale)))
        let outH = max(16, Int(round(rawH * scale)))

        guard let h = solveHomography(
            dst: [CGPoint(x: 0, y: 0), CGPoint(x: outW, y: 0),
                  CGPoint(x: outW, y: outH), CGPoint(x: 0, y: outH)],
            src: [tl, tr, br, bl]
        ) else { return image }

        guard let srcRGBA = rgbaBytes(from: cgImage) else { return image }
        let srcBytesPerRow = srcW * 4

        let outBytesPerRow = outW * 4
        let outRaw = UnsafeMutablePointer<UInt8>.allocate(capacity: outBytesPerRow * outH)
        defer { outRaw.deallocate() }
        // 白色背景，避免越界区域出现黑边
        for i in 0..<(outBytesPerRow * outH) { outRaw[i] = 255 }

        for y in 0..<outH {
            let v = Double(y) + 0.5
            for x in 0..<outW {
                let u = Double(x) + 0.5
                let denom = h[6] * u + h[7] * v + 1.0
                guard abs(denom) > 1e-9 else { continue }
                let sx = (h[0] * u + h[1] * v + h[2]) / denom
                let sy = (h[3] * u + h[4] * v + h[5]) / denom
                guard sx >= 0, sy >= 0, sx < Double(srcW - 1), sy < Double(srcH - 1) else { continue }
                bilinearSample(srcRGBA, srcBytesPerRow, srcW, srcH,
                               sx: sx, sy: sy,
                               dest: outRaw + y * outBytesPerRow + x * 4)
            }
        }

        guard let outCS = CGContext(data: outRaw, width: outW, height: outH,
                                    bitsPerComponent: 8, bytesPerRow: outBytesPerRow,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let outCG = outCS.makeImage() else { return image }
        return UIImage(cgImage: outCG)
    }

    private static func pixelPoint(_ p: CodablePoint, _ w: Int, _ h: Int) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * CGFloat(w), y: CGFloat(p.y) * CGFloat(h))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    /// 求解目标矩形 -> 源四边形的 3x3 单应性（归一化第三系数 = 1）
    private static func solveHomography(dst: [CGPoint], src: [CGPoint]) -> [Double]? {
        var matrix = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8)
        var vector = [Double](repeating: 0, count: 8)

        for i in 0..<4 {
            let u = Double(dst[i].x), v = Double(dst[i].y)
            let x = Double(src[i].x), y = Double(src[i].y)
            matrix[2 * i] = [u, v, 1, 0, 0, 0, -u * x, -v * x]
            vector[2 * i] = x
            matrix[2 * i + 1] = [0, 0, 0, u, v, 1, -u * y, -v * y]
            vector[2 * i + 1] = y
        }
        return solveLinearSystem(&matrix, &vector)
    }

    private static func solveLinearSystem(_ a: inout [[Double]], _ b: inout [Double]) -> [Double]? {
        let n = b.count
        for i in 0..<n {
            var pivot = i
            if i + 1 < n {
                for r in (i + 1)..<n where abs(a[r][i]) > abs(a[pivot][i]) {
                    pivot = r
                }
            }
            guard abs(a[pivot][i]) > 1e-12 else { return nil }
            if pivot != i {
                a.swapAt(i, pivot)
                b.swapAt(i, pivot)
            }
            let divisor = a[i][i]
            for c in i..<n { a[i][c] /= divisor }
            b[i] /= divisor
            for r in 0..<n where r != i {
                let factor = a[r][i]
                guard abs(factor) > 1e-15 else { continue }
                for c in i..<n { a[r][c] -= factor * a[i][c] }
                b[r] -= factor * b[i]
            }
        }
        return b
    }

    private static func rgbaBytes(from cgImage: CGImage) -> UnsafeMutablePointer<UInt8>? {
        let w = cgImage.width, h = cgImage.height
        let bytesPerRow = w * 4
        let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: bytesPerRow * h)
        guard let ctx = CGContext(data: ptr, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            ptr.deallocate()
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ptr
    }

    private static func bilinearSample(_ src: UnsafeMutablePointer<UInt8>, _ rowBytes: Int,
                                       _ w: Int, _ h: Int,
                                       sx: Double, sy: Double,
                                       dest: UnsafeMutablePointer<UInt8>) {
        let x0 = Int(sx), y0 = Int(sy)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let fx = sx - Double(x0), fy = sy - Double(y0)
        let p00 = y0 * rowBytes + x0 * 4
        let p10 = y0 * rowBytes + x1 * 4
        let p01 = y1 * rowBytes + x0 * 4
        let p11 = y1 * rowBytes + x1 * 4
        for c in 0..<3 {
            let top = Double(src[p00 + c]) * (1 - fx) + Double(src[p10 + c]) * fx
            let bottom = Double(src[p01 + c]) * (1 - fx) + Double(src[p11 + c]) * fx
            dest[c] = UInt8(min(max(top * (1 - fy) + bottom * fy, 0), 255))
        }
        dest[3] = 255
    }

    // MARK: - 图像增强

    static func enhance(_ image: UIImage, settings: EnhancementSettings) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var ci = CIImage(cgImage: cgImage)
        let context = CIContext(options: [.useSoftwareRenderer: false])

        // 阴影与不均匀照明校正
        if settings.shadowRemoval || settings.backgroundCleanup {
            if let filter = CIFilter(name: "CIHighlightShadowAdjust") {
                filter.setValue(ci, forKey: kCIInputImageKey)
                filter.setValue(settings.shadowRemoval ? 0.75 : 0.0, forKey: "inputShadowAmount")
                filter.setValue(settings.backgroundCleanup ? -0.12 : 0.0, forKey: "inputHighlightAmount")
                if let out = filter.outputImage { ci = out }
            }
        }
        if settings.backgroundCleanup, let doc = CIFilter(name: "CIDocumentEnhancement") {
            doc.setValue(ci, forKey: kCIInputImageKey)
            doc.setValue(0.65, forKey: "inputIntensity")
            if let out = doc.outputImage { ci = out }
        }

        // 降噪
        if settings.denoise > 0.001, let noise = CIFilter(name: "CINoiseReduction") {
            noise.setValue(ci, forKey: kCIInputImageKey)
            noise.setValue(settings.denoise * 0.08, forKey: "inputNoiseLevel")
            noise.setValue(settings.sharpness * 0.25, forKey: "inputSharpness")
            if let out = noise.outputImage { ci = out }
        }

        // 亮度、对比度、色彩模式
        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(ci, forKey: kCIInputImageKey)
            controls.setValue(settings.brightness, forKey: kCIInputBrightnessKey)
            controls.setValue(settings.contrast, forKey: kCIInputContrastKey)
            switch settings.mode {
            case .color:
                controls.setValue(1.0, forKey: kCIInputSaturationKey)
            case .grayscale, .blackAndWhite:
                controls.setValue(0.0, forKey: kCIInputSaturationKey)
            }
            if let out = controls.outputImage { ci = out }
        }

        // 锐化
        if settings.sharpness > 0.001, let sharp = CIFilter(name: "CISharpenLuminance") {
            sharp.setValue(ci, forKey: kCIInputImageKey)
            sharp.setValue(settings.sharpness * 1.4, forKey: kCIInputSharpnessKey)
            if let out = sharp.outputImage { ci = out }
        }

        // 黑白二值化（内核不可用时保留高对比灰度）
        if settings.mode == .blackAndWhite {
            let source = "kernel vec4 binarize(__sample s) { " +
                         "float l = dot(s.rgb, vec3(0.299, 0.587, 0.114)); " +
                         "float v = step(0.55, l); return vec4(v, v, v, 1.0); }"
            if let kernel = CIColorKernel(source: source),
               let out = kernel.apply(extent: ci.extent, arguments: [ci]) {
                ci = out
            }
        }

        guard let outCG = context.createCGImage(ci, from: ci.extent) else { return image }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: .up)
    }

    /// 从原图重建当前增强版本（非破坏性）
    static func rebuildPage(original: UIImage, quad: Quadrilateral?,
                            rotationDegrees: Int, settings: EnhancementSettings) -> UIImage {
        let base = orientedBase(original, rotationDegrees: rotationDegrees)
        let corrected = perspectiveCorrect(base, quad: quad)
        return enhance(corrected, settings: settings)
    }
}
