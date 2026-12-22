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
    ///
    /// 重要：本函数先把原图降采样到 maxSide=400 再计算密度场，其中高频判据的
    /// 半径 2 是固定像素半径，因此**所有判据必须在 400px 尺度下标定与验证**。
    /// 离线仿真台 docs/detect_sim.py 已同步此缩放，否则会出现「离线通过、真机切偏」。
    ///
    /// 边界定位采用「中心带均值剖面 + 由中心向外跳变」的轴对齐矩形，而非四条斜线
    /// 最小二乘拟合：低纹理 mask 的边角噪声会让拟合产生 8~9° 的伪斜线，透视矫正后
    /// 文字倾斜并切进桌纹（r19 真机样张复现的「完全切偏」）。轴对齐判据天然免疫。
    /// 参数在 r18/r19 真机样张上标定：thr=0.16、band=±0.12、run=6、expand=0.02。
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

        // 中心带均值剖面：col[x] 为 x 列在中心 24% 行带上的平均密度，row[y] 同理。
        // 中心带避开桌面纹理与纸张边缘，文字行的高频被均值抹平。
        let y0 = Int(Double(h) * 0.38), y1 = Int(Double(h) * 0.62)
        let x0 = Int(Double(w) * 0.38), x1 = Int(Double(w) * 0.62)
        guard y1 > y0, x1 > x0 else { return nil }
        var col = [Float](repeating: 0, count: w)
        var row = [Float](repeating: 0, count: h)
        for x in 0..<w {
            var s: Float = 0
            for y in y0..<y1 { s += dens[y * w + x] }
            col[x] = s / Float(y1 - y0)
        }
        for y in 0..<h {
            var s: Float = 0
            for x in x0..<x1 { s += dens[y * w + x] }
            row[y] = s / Float(x1 - x0)
        }

        // 由中心向四方向找首个「连续 run 个采样均超过 thr」的位置 = 纸面→桌纹跳变
        let thr: Float = 0.16
        let run = 6
        func outward(_ prof: [Float], centerIdx: Int, n: Int) -> (Int?, Int?) {
            guard n > run * 2 else { return (nil, nil) }
            var left: Int? = nil, right: Int? = nil
            var k = centerIdx
            while k < n - run {
                var s: Float = 0
                for j in 0..<run { s += prof[k + j] }
                if s / Float(run) > thr { right = k; break }
                k += 1
            }
            k = centerIdx
            while k > run {
                var s: Float = 0
                for j in 0..<run { s += prof[k - run + j] }
                if s / Float(run) > thr { left = k; break }
                k -= 1
            }
            return (left, right)
        }
        let (lOpt, rOpt) = outward(col, centerIdx: w / 2, n: w)
        let (tOpt, bOpt) = outward(row, centerIdx: h / 2, n: h)
        guard let li = lOpt, let ri = rOpt, let ti = tOpt, let bi = bOpt else { return nil }

        // 方向性余量：上下边界受纸内文字行高频影响偏内，需外扩 0.02 保留内容；
        // 左右边界准确，外扩反而会带入桌纹带，故内收 0.01。残留桌纹由增强阶段纹理抑制压白。
        let expandV = 0.02
        let shrinkH = 0.01
        let l = max(0.0, Double(li) / Double(w) + shrinkH)
        let r = min(1.0, Double(ri) / Double(w) - shrinkH)
        let t = max(0.0, Double(ti) / Double(h) - expandV)
        let b = min(1.0, Double(bi) / Double(h) + expandV)
        let base = Quadrilateral(
            tl: CodablePoint(x: l, y: t),
            tr: CodablePoint(x: r, y: t),
            br: CodablePoint(x: r, y: b),
            bl: CodablePoint(x: l, y: b)
        )
        return refineBottom(dens: dens, width: w, height: h, base: base,
                            l: l, r: r, t: t, b: b)
    }

    /// 仅下边界允许有限斜率，贴合透视纸张底边；上边保持水平、左右保持垂直。
    ///
    /// 纯轴对齐框会把「底边倾斜」纸张右下角之外的桌面三角区框进来（r20 真机
    /// 导入样张右下角的黑色人字纹桌纹），用户观感即「完全切偏」。这里用纸面低纹理
    /// mask 的下边界点做 Theil-Sen 稳健斜率，做斜率限幅与端点偏移约束，任何一步
    /// 不满足就退回轴对齐，避免 r19 四边最小二乘拟合产生伪斜线切偏的问题。
    /// 与 docs/detect_sim.py 的 refine_bottom 严格等价（同一 400px 尺度与常量）。
    private static func refineBottom(dens: [Float], width w: Int, height h: Int,
                                    base: Quadrilateral, l: Double, r: Double,
                                    t: Double, b: Double) -> Quadrilateral {
        let maxSlope = 0.25
        let maxBotDelta = 0.09
        // 采集中段各列的下边界点：低纹理纸面 mask 中，靠近基准下边界的最大行
        var px = [Double](), py = [Double]()
        let xs = Int(Double(w) * 0.22), xe = Int(Double(w) * 0.78)
        let loY = Double(h) * (b - 0.16), hiY = Double(h) * (b + 0.12)
        for x in xs..<xe {
            var best = -1
            // 与 numpy 的 (c > loY) & (c < hiY) 严格一致（c 为整数行索引）
            let yStart = max(0, Int(loY.rounded(.down)) + 1)
            let yEnd = min(h - 1, Int(hiY.rounded(.up)) - 1)
            if yStart > yEnd { continue }
            for y in yStart...yEnd where dens[y * w + x] < 0.16 { best = y }
            if best >= 0 {
                px.append(Double(x) / Double(w))
                py.append(Double(best) / Double(h))
            }
        }
        let n = px.count
        guard n >= 10 else { return base }
        // Theil-Sen 中位数斜率
        var slopes = [Double]()
        let step = max(1, n / 24)
        var i = 0
        while i < n - step {
            var j = i + step
            while j < n {
                let dx = px[j] - px[i]
                if abs(dx) > 1e-4 { slopes.append((py[j] - py[i]) / dx) }
                j += step
            }
            i += step
        }
        guard slopes.count >= 10 else { return base }
        let slope = min(maxSlope, max(-maxSlope, median(slopes)))
        var inters = [Double]()
        for k in 0..<n { inters.append(py[k] - slope * px[k]) }
        let inter = median(inters)
        var yl = slope * l + inter
        var yr = slope * r + inter
        // 端点偏移约束：与轴对齐基准相差过大则放弃精修
        guard abs(yl - b) <= maxBotDelta, abs(yr - b) <= maxBotDelta else { return base }
        yl = min(1.0, max(t + 0.15, yl))
        yr = min(1.0, max(t + 0.15, yr))
        let q = Quadrilateral(
            tl: CodablePoint(x: l, y: t),
            tr: CodablePoint(x: r, y: t),
            br: CodablePoint(x: r, y: yr),
            bl: CodablePoint(x: l, y: yl)
        )
        return plausible(q) ? q : base
    }

    /// 中位数（偶数长度取中间两值平均，与 numpy.median 一致）
    private static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        let c = s.count
        return c % 2 == 1 ? s[c / 2] : (s[c / 2 - 1] + s[c / 2]) / 2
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
