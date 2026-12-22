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
    /// 边界定位先用「中心带均值剖面 + 由中心向外跳变」得到粗轴对齐矩形（不用四条斜线
    /// 最小二乘：低纹理 mask 的边角噪声会产生 8~9° 伪斜线，r19 真机「完全切偏」）。
    /// 再用亮度台阶精修四边（大窗模糊会把粗边界向内拉 0.03~0.04，r21 真机顶部「切多了」），
    /// 最后用底边端点弦贴合弯折纸边（r21 真机左下角/右下角残留桌纹）。
    /// 参数在 r18~r21 真机样张上标定：thr=0.16、band=±0.12、run=6、expand=0.02。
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

        // 亮度台阶精修（r22）：粗密度的双大窗平滑会把边界向内拉 0.03~0.04，导致顶部
        // 切掉半行字（r21 真机导入样张「切多了」）。纸张边缘有一圈暗阴影，亮度一阶
        // 差分在真实边缘处形成尖峰，改用它定位四边。
        let picks = refineEdgesByLuminance(lum: lum, w: w, h: h, y0: y0, y1: y1,
                                           x0: x0, x1: x1, l: l, t: t, r: r, b: b)
        let l2 = picks.l, r2 = picks.r, t2 = picks.t, bPx = picks.bPx
        if let q = refineBottom(dens: dens, width: w, height: h,
                                l: l2, t: t2, r: r2, bPx: bPx) {
            return plausible(q) ? q : base
        }
        let q = Quadrilateral(
            tl: CodablePoint(x: l2, y: t2),
            tr: CodablePoint(x: r2, y: t2),
            br: CodablePoint(x: r2, y: Double(bPx) / Double(h)),
            bl: CodablePoint(x: l2, y: Double(bPx) / Double(h))
        )
        return plausible(q) ? q : base
    }

    /// 亮度台阶精修：在粗边界邻域（±6%）内取亮度一阶差分极值作为真实纸边。
    /// sign>0 取正向台阶（亮进暗出：上边/左边），sign<0 取负向台阶（下边/右边）。
    /// 梯度低于 MIN_GRAD 时退回粗边界，避免无台阶场景被噪声带走。
    /// 与 docs/detect_sim.py 的 pick_peak 严格等价（中央差分×0.5，与 numpy.gradient 一致）。
    private static func pickGradientPeak(_ prof: [Float], center: Int, sign: Float) -> Int? {
        let n = prof.count
        guard n >= 5 else { return nil }
        let minGrad: Float = 2.5
        let half = max(12, Int(Double(n) * 0.06))
        let lo = max(2, center - half)
        let hi = min(n - 3, center + half)
        guard hi > lo else { return nil }
        var bestIdx = lo
        var bestVal = -Float.greatestFiniteMagnitude
        for i in lo..<hi {
            let g = (prof[i + 1] - prof[i - 1]) * 0.5
            let v = sign > 0 ? g : -g
            if v > bestVal { bestVal = v; bestIdx = i }
        }
        return bestVal > minGrad ? bestIdx : nil
    }

    /// 用亮度行/列剖面在四边粗边界附近寻找真实台阶，并保留小幅护栏内收：
    /// 上/左取亮度正向台阶（桌面暗影 → 纸面），下/右取负向台阶（纸面 → 桌面暗影）。
    /// 左边内收 0.005、右边内收 0.008，避免把桌面暗影带裁进成图。
    private static func refineEdgesByLuminance(lum: [Float], w: Int, h: Int,
                                               y0: Int, y1: Int, x0: Int, x1: Int,
                                               l: Double, t: Double, r: Double,
                                               b: Double) -> (l: Double, r: Double, t: Double, bPx: Int) {
        let leftInset = 0.005
        let rightInset = 0.008
        var rowLum = [Float](repeating: 0, count: h)
        for y in 0..<h {
            var s: Float = 0
            for x in x0..<x1 { s += lum[y * w + x] }
            rowLum[y] = s / Float(x1 - x0)
        }
        var colLum = [Float](repeating: 0, count: w)
        for x in 0..<w {
            var s: Float = 0
            for y in y0..<y1 { s += lum[y * w + x] }
            colLum[x] = s / Float(y1 - y0)
        }
        let lPx = pickGradientPeak(colLum, center: Int((l * Double(w)).rounded()), sign: 1)
        let rPx = pickGradientPeak(colLum, center: Int((r * Double(w)).rounded()), sign: -1)
        let tPx = pickGradientPeak(rowLum, center: Int((t * Double(h)).rounded()), sign: 1)
        let bPxOpt = pickGradientPeak(rowLum, center: Int((b * Double(h)).rounded()), sign: -1)
        let l2 = lPx.map { min(1.0, max(0.0, Double($0) / Double(w) + leftInset)) } ?? l
        let r2 = rPx.map { min(1.0, max(0.0, Double($0) / Double(w) - rightInset)) } ?? r
        let t2 = tPx.map { min(1.0, max(0.0, Double($0) / Double(h))) } ?? t
        let bPx = bPxOpt ?? Int((b * Double(h)).rounded())
        return (l2, r2, t2, bPx)
    }

    /// 底边端点弦：在左右角邻域各取低纹理 mask 底边界的中位数，连成直线。
    ///
    /// 旧做法用全宽 Theil-Sen 直线外推到左右端点（r20→r21 沿用的 refineBottom），
    /// 遇到纸边弯曲（r21 真机导入样张底边中段下垂、左下角更明显）时，外推会把
    /// 桌面三角区框入（左下角黑斑）或切掉纸角。改用两端点邻域中位数，只贴合角部、
    /// 不放大中段鼓包；弦线内收 2px 避开纸下阴影带。与 docs/detect_sim.py 的
    /// refine_bottom 严格等价。
    private static func refineBottom(dens: [Float], width w: Int, height h: Int,
                                    l: Double, t: Double, r: Double,
                                    bPx: Int) -> Quadrilateral? {
        let pad: Double = 2.0
        let loW = max(2, Int(Double(h) * 0.10))
        let hiW = max(2, Int(Double(h) * 0.08))
        let loY = max(0, bPx - loW)
        let hiY = min(h - 1, bPx + hiW)
        guard hiY >= loY else { return nil }

        func medBottom(_ xa: Int, _ xb: Int) -> Double? {
            guard xb > xa else { return nil }
            var vals = [Double]()
            for x in xa..<xb {
                var best = -1
                for y in loY...hiY where dens[y * w + x] < 0.16 { best = y }
                if best >= 0 { vals.append(Double(best)) }
            }
            return vals.isEmpty ? nil : median(vals)
        }
        let lx = Int(l * Double(w)), rx = Int(r * Double(w))
        guard let ylRaw = medBottom(lx + 2, lx + 28),
              let yrRaw = medBottom(rx - 28, rx - 2) else { return nil }
        var yl = (ylRaw - pad) / Double(h)
        var yr = (yrRaw - pad) / Double(h)
        yl = min(1.0, max(t + 0.15, yl))
        yr = min(1.0, max(t + 0.15, yr))
        let q = Quadrilateral(
            tl: CodablePoint(x: l, y: t),
            tr: CodablePoint(x: r, y: t),
            br: CodablePoint(x: r, y: yr),
            bl: CodablePoint(x: l, y: yl)
        )
        return plausible(q) ? q : nil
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
