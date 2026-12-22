import Foundation
import CoreImage
import Vision
import UIKit

/// 基于 Vision + 亮度分割的纸张边界检测
/// 优先级：文档分割 → 矩形检测 → 亮区直线拟合；失败返回 nil
enum DocumentDetector {
    static func detectQuadrilateral(in image: UIImage) -> Quadrilateral? {
        guard let cgImage = image.cgImage else { return nil }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        // 0. 纹理包围检测优先：当「外围高纹理桌面 + 内部低纹理纸张」特征明确时，
        //    Vision 文档分割在这类场景常失败或返回整幅画面，故先采用纹理判据。
        //    门控保证已矫正的干净白底页面不会进入此分支（见 detectByTexture）。
        if let quad = detectByTexture(in: image), plausible(quad) {
            return quad
        }

        // 1. 文档分割：对真实纸张、倾斜拍摄效果最佳
        let segmentation = VNDetectDocumentSegmentationRequest()
        if (try? handler.perform([segmentation])) != nil,
           let observations = segmentation.results as? [VNRectangleObservation] {
            for obs in observations {
                let quad = quadrilateral(from: obs).inset(-0.008)
                if plausible(quad) { return quad }
            }
        }

        // 2. 矩形检测回退：对单色背景上的纸张、打印件更稳健
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 5
        rectangles.minimumConfidence = 0.10
        rectangles.minimumSize = 0.12
        rectangles.minimumAspectRatio = 0.20
        rectangles.maximumAspectRatio = 5.0
        if (try? handler.perform([rectangles])) != nil,
           let observations = rectangles.results as? [VNRectangleObservation] {
            let candidates = observations.compactMap { obs -> (Quadrilateral, Float)? in
                let quad = quadrilateral(from: obs).inset(-0.008)
                return plausible(quad) ? (quad, obs.confidence) : nil
            }
            if let best = candidates.max(by: { lhs, rhs in
                lhs.0.area * Double(lhs.1) < rhs.0.area * Double(rhs.1)
            }) {
                return best.0
            }
        }

        // 3. 亮度分割兜底：深色桌面/背景上的浅色纸张
        return detectByLuminance(in: image)
    }

    // MARK: - 纹理密度四角检测

    /// 以「外围高纹理（桌纹/摩尔纹）→ 内部低纹理（纸面）」为判据定位纸张四边。
    /// 判据与参数由 docs/_design_detect3.py + _verify_e2e.py 在 r18 真机样张上验证：
    /// 导入样张 quad ≈ (0.110,0.201)(0.812,0.233)(0.829,0.794)(0.085,0.892)，
    /// 裁切 + 增强后 mean 245.3 / 亮占比 0.976，与扫描全能王参考 248.1 / 0.971 对齐。
    private static func detectByTexture(in image: UIImage) -> Quadrilateral? {
        guard let cg = image.cgImage else { return nil }
        let maxSide = 400.0
        let factor = min(1.0, maxSide / Double(max(cg.width, cg.height)))
        let w = max(32, Int(round(Double(cg.width) * factor)))
        let h = max(32, Int(round(Double(cg.height) * factor)))
        let count = w * h
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        defer { bytes.deallocate() }
        guard let ctx = CGContext(data: bytes, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        ctx.interpolationQuality = CGInterpolationQuality.medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var lum = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            lum[i] = 0.299 * Float(bytes[o]) + 0.587 * Float(bytes[o + 1]) + 0.114 * Float(bytes[o + 2])
        }

        // 高频像素占比 → 两级大窗平滑（同时填掉纸内文字行造成的小孔）
        let local = boxBlurField(lum, width: w, height: h, radius: 2)
        var hp = [Float](repeating: 0, count: count)
        for i in 0..<count {
            hp[i] = abs(lum[i] - local[i]) > 9 ? 1.0 : 0.0
        }
        var dens = boxBlurField(hp, width: w, height: h, radius: max(4, min(w, h) / 28))
        dens = boxBlurField(dens, width: w, height: h, radius: max(4, min(w, h) / 40))

        // 启用门控：外围纹理显著高于中心，说明存在包围纸张的桌面纹理
        var edgeSum: Float = 0, edgeN: Float = 0, centerSum: Float = 0, centerN: Float = 0
        for y in 0..<h {
            for x in 0..<w {
                let v = dens[y * w + x]
                let isEdge = y < h / 8 || y >= h - h / 8 || x < w / 8 || x >= w - w / 8
                let isCenter = y >= h / 4 && y < h - h / 4 && x >= w / 4 && x < w - w / 4
                if isEdge { edgeSum += v; edgeN += 1 }
                if isCenter { centerSum += v; centerN += 1 }
            }
        }
        guard edgeN > 0, centerN > 0 else { return nil }
        let edge = edgeSum / edgeN
        let center = centerSum / centerN
        guard edge > 0.18, edge > center * 1.4 else { return nil }

        // 低纹理 mask（阈值 0.26 由样张标定）
        let threshold: Float = 0.26
        var low = [Bool](repeating: false, count: count)
        for i in 0..<count { low[i] = dens[i] < threshold }

        // 扫描线：每行低纹理像素的 5%/95% 分位作为左右边界；每列同理作为上下边界
        var leftY = [Float](), leftX = [Float]()
        var rightY = [Float](), rightX = [Float]()
        for y in 0..<h {
            let bounds = quantileBounds(low: low, fixed: y, width: w, height: h, horizontal: true)
            if let b = bounds, b.hi - b.lo >= Float(w) / 4 {
                leftY.append(Float(y)); leftX.append(b.lo)
                rightY.append(Float(y)); rightX.append(b.hi)
            }
        }
        var topX = [Float](), topY = [Float]()
        var botX = [Float](), botY = [Float]()
        for x in 0..<w {
            let bounds = quantileBounds(low: low, fixed: x, width: w, height: h, horizontal: false)
            if let b = bounds, b.hi - b.lo >= Float(h) / 4 {
                topX.append(Float(x)); topY.append(b.lo)
                botX.append(Float(x)); botY.append(b.hi)
            }
        }

        // 稳健直线拟合（按残差剔除离群点），竖线 x=a*y+b，横线 y=a*x+b
        guard let leftLine = robustFitLine(xs: leftY, ys: leftX),
              let rightLine = robustFitLine(xs: rightY, ys: rightX),
              let topLine = robustFitLine(xs: topX, ys: topY),
              let bottomLine = robustFitLine(xs: botX, ys: botY) else { return nil }

        func intersection(_ vertical: (a: Float, b: Float), _ horizontal: (a: Float, b: Float)) -> CodablePoint {
            let denom = 1 - vertical.a * horizontal.a
            var py: Float
            if abs(denom) < 0.001 {
                py = Float(h) / 2
            } else {
                let numerator = horizontal.a * vertical.b + horizontal.b
                py = numerator / denom
            }
            let px = vertical.a * py + vertical.b
            let nx = Double(min(max(px / Float(w), 0), 1))
            let ny = Double(min(max(py / Float(h), 0), 1))
            return CodablePoint(x: nx, y: ny)
        }
        return Quadrilateral(
            tl: intersection(leftLine, topLine),
            tr: intersection(rightLine, topLine),
            br: intersection(rightLine, bottomLine),
            bl: intersection(leftLine, bottomLine)
        )
    }

    /// 取固定行/列上低纹理像素的 5% 与 95% 分位位置
    private static func quantileBounds(low: [Bool], fixed: Int,
                                       width: Int, height: Int,
                                       horizontal: Bool) -> (lo: Float, hi: Float)? {
        let n = horizontal ? width : height
        var xs: [Int] = []
        xs.reserveCapacity(n)
        for k in 0..<n {
            let idx = horizontal ? fixed * width + k : k * width + fixed
            if low[idx] { xs.append(k) }
        }
        guard xs.count >= n / 5 else { return nil }
        let lo = xs[xs.count / 20]
        let hi = xs[xs.count - xs.count / 20 - 1]
        return (Float(lo), Float(hi))
    }

    /// 最小二乘直线拟合，按残差迭代剔除最大的 25% 离群点（等价离线仿真的 robust_fit）
    private static func robustFitLine(xs: [Float], ys: [Float]) -> (a: Float, b: Float)? {
        let n = xs.count
        guard n >= 8, ys.count == n else { return nil }
        var minX = Float.greatestFiniteMagnitude, maxX = -Float.greatestFiniteMagnitude
        for v in xs { minX = min(minX, v); maxX = max(maxX, v) }
        guard maxX - minX > 20 else { return nil }
        var useX = xs, useY = ys
        guard let first = leastSquares(xs: useX, ys: useY) else { return nil }
        var a = first.a, b = first.b
        for _ in 0..<4 {
            var residuals = [Float]()
            residuals.reserveCapacity(useX.count)
            for i in 0..<useX.count { residuals.append(abs(useY[i] - (a * useX[i] + b))) }
            let sorted = residuals.sorted()
            let cut = sorted[min(sorted.count - 1, Int(Float(sorted.count) * 0.75))]
            var nx: [Float] = [], ny: [Float] = []
            for i in 0..<useX.count where residuals[i] <= cut {
                nx.append(useX[i]); ny.append(useY[i])
            }
            if nx.count < 8 { break }
            useX = nx; useY = ny
            guard let fit = leastSquares(xs: useX, ys: useY) else { break }
            a = fit.a; b = fit.b
        }
        return (a, b)
    }

    /// 纯最小二乘（范围检查由 robustFitLine 在入口一次性完成）
    private static func leastSquares(xs: [Float], ys: [Float]) -> (a: Float, b: Float)? {
        let n = xs.count
        guard n >= 2 else { return nil }
        var sx: Float = 0, sy: Float = 0, sxx: Float = 0, sxy: Float = 0
        for i in 0..<n {
            sx += xs[i]; sy += ys[i]; sxx += xs[i] * xs[i]; sxy += xs[i] * ys[i]
        }
        let denom = Float(n) * sxx - sx * sx
        guard abs(denom) > 0.001 else { return nil }
        let a = (Float(n) * sxy - sx * sy) / denom
        let b = (sy - a * sx) / Float(n)
        return (a, b)
    }

    /// 可分离滑动窗口均值滤波，O(宽×高)
    private static func boxBlurField(_ input: [Float], width: Int, height: Int, radius: Int) -> [Float] {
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

    /// 对已矫正的满幅图像做边缘吸附，把不齐的纸张边裁齐
    static func refineFullFrameEdges(in image: UIImage) -> Quadrilateral? {
        guard let cg = image.cgImage else { return nil }
        let maxSide = 600.0
        let factor = min(1.0, maxSide / Double(max(cg.width, cg.height)))
        let w = max(32, Int(round(Double(cg.width) * factor)))
        let h = max(32, Int(round(Double(cg.height) * factor)))
        let count = w * h
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        defer { bytes.deallocate() }
        guard let ctx = CGContext(data: bytes, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        ctx.interpolationQuality = CGInterpolationQuality.medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var lum = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = i * 4
            lum[i] = 0.299 * Float(bytes[o]) + 0.587 * Float(bytes[o + 1]) + 0.114 * Float(bytes[o + 2])
        }

        let top = bestEdgeOffset(.top, lum: lum, w: w, h: h)
        let bottom = bestEdgeOffset(.bottom, lum: lum, w: w, h: h)
        let left = bestEdgeOffset(.left, lum: lum, w: w, h: h)
        let right = bestEdgeOffset(.right, lum: lum, w: w, h: h)

        if top == 0 && bottom == 0 && left == 0 && right == 0 { return .full }
        let quad = Quadrilateral(
            tl: CodablePoint(x: Double(left), y: Double(top)),
            tr: CodablePoint(x: Double(1 - right), y: Double(top)),
            br: CodablePoint(x: Double(1 - right), y: Double(1 - bottom)),
            bl: CodablePoint(x: Double(left), y: Double(1 - bottom))
        )
        return plausible(quad) ? quad : .full
    }

    private enum Edge { case top, bottom, left, right }

    private static func bestEdgeOffset(_ edge: Edge, lum: [Float], w: Int, h: Int) -> Float {
        var bestDelta: Float = 0
        var bestScore: Float = -1
        for step in -10...10 {
            let delta = Float(step) * 0.0025
            let score: Float
            switch edge {
            case .top:
                let y = clampIndex(Int((0.5 + delta) * Float(h)), low: 3, high: h - 4)
                score = verticalEdgeScore(lum: lum, w: w, h: h, y: y)
            case .bottom:
                let y = clampIndex(Int((1.0 - delta) * Float(h)), low: 3, high: h - 4)
                score = verticalEdgeScore(lum: lum, w: w, h: h, y: y)
            case .left:
                let x = clampIndex(Int((0.5 + delta) * Float(w)), low: 3, high: w - 4)
                score = horizontalEdgeScore(lum: lum, w: w, h: h, x: x)
            case .right:
                let x = clampIndex(Int((1.0 - delta) * Float(w)), low: 3, high: w - 4)
                score = horizontalEdgeScore(lum: lum, w: w, h: h, x: x)
            }
            if score > bestScore {
                bestScore = score
                bestDelta = delta
            }
        }
        if bestDelta > -0.004 && bestDelta < 0.004 { return 0 }
        if bestDelta < -0.028 || bestDelta > 0.028 { return 0 }
        return bestDelta
    }

    private static func clampIndex(_ value: Int, low: Int, high: Int) -> Int {
        if value < low { return low }
        if value > high { return high }
        return value
    }

    private static func verticalEdgeScore(lum: [Float], w: Int, h: Int, y: Int) -> Float {
        var score: Float = 0
        let yUp = y + 2
        let yDown = y - 2
        for k in 0..<24 {
            let frac = Float(k) / 23.0
            let x = Int((0.05 + 0.90 * frac) * Float(w))
            score += Swift.abs(lum[yUp * w + x] - lum[yDown * w + x])
        }
        return score
    }

    private static func horizontalEdgeScore(lum: [Float], w: Int, h: Int, x: Int) -> Float {
        var score: Float = 0
        let xRight = x + 2
        let xLeft = x - 2
        for k in 0..<24 {
            let frac = Float(k) / 23.0
            let y = Int((0.05 + 0.90 * frac) * Float(h))
            score += Swift.abs(lum[y * w + xRight] - lum[y * w + xLeft])
        }
        return score
    }

    /// Otsu 亮区分割 + 四边直线拟合，用于 Vision 检测失败的深色背景场景
    private static func detectByLuminance(in image: UIImage) -> Quadrilateral? {
        guard let cg = image.cgImage else { return nil }
        let maxSide = 400.0
        let factor = min(1.0, maxSide / Double(max(cg.width, cg.height)))
        let w = max(32, Int(round(Double(cg.width) * factor)))
        let h = max(32, Int(round(Double(cg.height) * factor)))
        let count = w * h
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        defer { bytes.deallocate() }
        guard let ctx = CGContext(data: bytes, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        ctx.interpolationQuality = CGInterpolationQuality.medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var lum = [Float](repeating: 0, count: count)
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<count {
            let o = i * 4
            let v = 0.299 * Float(bytes[o]) + 0.587 * Float(bytes[o + 1]) + 0.114 * Float(bytes[o + 2])
            lum[i] = v
            hist[min(255, max(0, Int(v)))] += 1
        }

        var total = 0
        var sumAll: Double = 0
        for t in 0..<256 {
            total += hist[t]
            sumAll += Double(t) * Double(hist[t])
        }
        guard total > 0 else { return nil }
        var wB = 0
        var sumB: Double = 0
        var bestVar: Double = -1
        var threshold = 128
        for t in 0..<256 {
            wB += hist[t]
            if wB == 0 { continue }
            let wF = total - wB
            if wF == 0 { break }
            sumB += Double(t) * Double(hist[t])
            let mB = sumB / Double(wB)
            let mF = (sumAll - sumB) / Double(wF)
            let between = Double(wB) * Double(wF) * (mB - mF) * (mB - mF)
            if between > bestVar { bestVar = between; threshold = t }
        }
        threshold = min(200, max(100, threshold))

        var mask = [Bool](repeating: false, count: count)
        var bright = 0
        for i in 0..<count {
            if lum[i] >= Float(threshold) { mask[i] = true; bright += 1 }
        }
        let ratio = Double(bright) / Double(count)
        guard ratio > 0.15, ratio < 0.92 else { return nil }

        // 每行亮像素的左右边界
        var leftX = [Float](), leftY = [Float]()
        var rightX = [Float](), rightY = [Float]()
        for y in 0..<h {
            var xs: [Int] = []
            for x in 0..<w {
                if mask[y * w + x] { xs.append(x) }
            }
            if xs.count >= w / 8 {
                let lo = xs[xs.count / 20]
                let hi = xs[xs.count - xs.count / 20 - 1]
                leftX.append(Float(lo)); leftY.append(Float(y))
                rightX.append(Float(hi)); rightY.append(Float(y))
            }
        }
        // 每列亮像素的上下边界
        var topX = [Float](), topY = [Float]()
        var botX = [Float](), botY = [Float]()
        for x in 0..<w {
            var ys: [Int] = []
            for y in 0..<h {
                if mask[y * w + x] { ys.append(y) }
            }
            if ys.count >= h / 8 {
                let lo = ys[ys.count / 20]
                let hi = ys[ys.count - ys.count / 20 - 1]
                topX.append(Float(x)); topY.append(Float(lo))
                botX.append(Float(x)); botY.append(Float(hi))
            }
        }
        guard let leftLine = fitLine(xs: leftY, ys: leftX),
              let rightLine = fitLine(xs: rightY, ys: rightX),
              let topLine = fitLine(xs: topX, ys: topY),
              let bottomLine = fitLine(xs: botX, ys: botY) else { return nil }

        // 四条直线交点构成四边形
        func intersect(vertical: (a: Float, b: Float), horizontal: (a: Float, b: Float)) -> CodablePoint {
            let denom = 1 - vertical.a * horizontal.a
            let y = abs(denom) < 0.001 ? 0.5 : (horizontal.a * vertical.b + horizontal.b) / denom
            let x = vertical.a * y + vertical.b
            return CodablePoint(x: Double(min(max(x / Float(w), 0), 1)),
                                y: Double(min(max(y / Float(h), 0), 1)))
        }
        let quad = Quadrilateral(
            tl: intersect(vertical: leftLine, horizontal: topLine),
            tr: intersect(vertical: rightLine, horizontal: topLine),
            br: intersect(vertical: rightLine, horizontal: bottomLine),
            bl: intersect(vertical: leftLine, horizontal: bottomLine)
        )
        let expanded = quad.inset(-0.005)
        return plausible(expanded) ? expanded : nil
    }

    /// 最小二乘拟合 y = a*x + b
    private static func fitLine(xs: [Float], ys: [Float]) -> (a: Float, b: Float)? {
        let n = xs.count
        guard n >= 8, ys.count == n else { return nil }
        var sx: Float = 0, sy: Float = 0, sxx: Float = 0, sxy: Float = 0
        var minX = Float.greatestFiniteMagnitude, maxX = -Float.greatestFiniteMagnitude
        for i in 0..<n {
            sx += xs[i]; sy += ys[i]; sxx += xs[i] * xs[i]; sxy += xs[i] * ys[i]
            minX = min(minX, xs[i]); maxX = max(maxX, xs[i])
        }
        guard maxX - minX > 20 else { return nil }
        let denom = Float(n) * sxx - sx * sx
        guard abs(denom) > 0.001 else { return nil }
        let a = (Float(n) * sxy - sx * sy) / denom
        let b = (sy - a * sx) / Float(n)
        return (a, b)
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

    /// 过滤整幅画面或明显不合理的检测结果
    private static func plausible(_ quad: Quadrilateral) -> Bool {
        guard quad.isValid else { return false }
        let a = quad.area
        if a < 0.15 || a > 0.96 { return false }
        let wTop = hypot(quad.tr.x - quad.tl.x, quad.tr.y - quad.tl.y)
        let wBot = hypot(quad.br.x - quad.bl.x, quad.br.y - quad.bl.y)
        let hLeft = hypot(quad.bl.x - quad.tl.x, quad.bl.y - quad.tl.y)
        let hRight = hypot(quad.br.x - quad.tr.x, quad.br.y - quad.tr.y)
        let w = (wTop + wBot) / 2
        let h = (hLeft + hRight) / 2
        let ratio = w / max(h, 0.001)
        return ratio > 0.22 && ratio < 4.5
    }
}

fileprivate extension Quadrilateral {
    /// 归一化坐标下的四边形面积（鞋带公式）
    var area: Double {
        let p = points
        var s: Double = 0
        for i in 0..<4 {
            let j = (i + 1) % 4
            s += p[i].x * p[j].y - p[j].x * p[i].y
        }
        return abs(s) / 2.0
    }
}
