#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
四角检测离线仿真台（严格等价 iOS 端）
------------------------------------
在 Windows 本机用 NumPy 等价复刻 iOS 端 DocumentDetector.detectByTexture 的判据，
对真实样张验证「纹理包围门控 + 中心带均值剖面 + 由内向外跳变」能否正确框出纸张，
并可进一步串联透视矫正与 offline_enhance_sim.enhance，端到端预览「裁切 + 增强」效果。

用途：把「四角检测调参 → 装包 → 拍照 → 发图」的往返，压缩成本地仿真看图。
注意：只复刻确定性的像素判据，不复刻 Vision 文档分割/矩形检测（真机能力）。

【关键】必须与 Swift 严格等价的两点，否则会出现「离线通过、真机切偏」：
  1. Swift detectByTexture 先把原图降采样到 maxSide=400 再算密度场，其中高频判据
     |lum - boxBlur(lum, radius=2)| > 9 的半径 2 是**固定像素半径**。尺度不同，
     高频像素占比就完全不同。因此本仿真台一律先 downsample 到 400 再检测。
  2. 边界定位用轴对齐矩形（中心带均值剖面 + 由中心向外跳变），不用四条斜线最小二乘。
     低纹理 mask 的边角噪声会让斜线拟合产生 8~9° 伪斜线，透视矫正后文字倾斜并切进
     桌纹（r19 真机样张「完全切偏」的根因）。

算法（与 Swift 端一致）：
  1. 降采样到 maxSide=400（BILINEAR 近似 CGContext medium 插值）
  2. 高频像素 hp = |lum - boxBlur(lum,2)| > 9
  3. 纹理密度 dens = boxBlur(boxBlur(hp, min(h,w)/28), min(h,w)/40)
  4. 门控：外围密度 > 0.18 且 > 中心密度 * 1.4（有桌纹包围才启用）
  5. 中心带（±12%）均值剖面 col/row
  6. 由中心向四方向找首个「连续 6 个采样均值 > 0.16」的跳变位置
  7. 方向性余量：上下外扩 0.02（保内容）、左右内收 0.01（去桌纹带），得轴对齐基准
  8. 亮度台阶精修（pick_peak）：在粗边界邻域 ±6% 内取亮度一阶差分极值作为真实纸边。
     大窗模糊会把边界向内拉 0.03~0.04，导致顶部切字（r21 真机「切多了」）；纸张边缘
     的暗阴影让亮度台阶成为更锐利的边界判据。左内收 0.005、右内收 0.008。
  9. 底边端点弦（refine_bottom）：在左右角邻域各取低纹理 mask 底边界的中位数连成直线，
     仅贴合角部、不把中段鼓包外推到端点（旧 Theil-Sen 外推会框入桌面三角区），
     弦线内收 2px 避开纸下阴影；失败则退回轴对齐水平底边。
参数由 r18~r21 真机样张标定（严格 400px 尺度），全样本门控与 plausible 回归见 testdata。

【两处必须严格等价的陷阱，历史已踩坑】
  - 判据在 400px 尺度，固定像素半径 2 决定尺度敏感性，仿真不得用原图尺寸。
  - rectify_by_aspect 必须按 ar>1 横版 / ar<=1 竖版正确分配长边；此前写反导致
    横版纸张被拉成竖版，端到端预览失真，误判「离线通过」而真机切偏。

用法:
    python docs/detect_sim.py                       # 跑 testdata 下全部样本，输出门控与四边形
    python docs/detect_sim.py --e2e                 # 额外输出「裁切+增强」端到端预览
    python docs/detect_sim.py path/to/photo.jpg     # 跑指定图片
"""
import os
import sys
import glob
import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from offline_enhance_sim import box_blur, enhance, metrics  # noqa: E402

DATA = os.path.join(HERE, "testdata")
MAX_SIDE = 400.0          # 与 Swift detectByTexture 的 maxSide 一致
THR = 0.16                # 由内向外跳变阈值
BAND = 0.12               # 中心带半宽（±12%）
RUN = 6                   # 连续采样数
EXPAND_V = 0.02           # 上下方向外扩（保留纸张边缘内容）
SHRINK_H = 0.01           # 左右方向内收（去除桌纹带）


def load(path):
    return np.asarray(Image.open(path).convert("RGB")).astype(np.float32)


def gray(a):
    return 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]


def swift_downsample(path):
    """等价 Swift：CGContext 把原图绘制到 maxSide=400 的 RGBA 位图（medium 插值）。"""
    im = Image.open(path).convert("RGB")
    f = min(1.0, MAX_SIDE / max(im.size))
    w = max(32, int(round(im.width * f)))
    h = max(32, int(round(im.height * f)))
    return np.asarray(im.resize((w, h), Image.BILINEAR)).astype(np.float32)


def texture_density(g):
    """等价 Swift 的高频像素占比 + 两级大窗平滑（g 必须是 400px 尺度）。"""
    h, w = g.shape
    hp = (np.abs(g - box_blur(g, 2)) > 9).astype(np.float32)
    d = box_blur(hp, max(4, min(h, w) // 28))
    return box_blur(d, max(4, min(h, w) // 40))


def gate(dens):
    h, w = dens.shape
    edge = np.concatenate([dens[:h // 8].ravel(), dens[7 * h // 8:].ravel(),
                           dens[:, :w // 8].ravel(), dens[:, 7 * w // 8:].ravel()]).mean()
    center = dens[h // 4:3 * h // 4, w // 4:3 * w // 4].mean()
    return bool(edge > 0.18 and edge > center * 1.4), float(edge), float(center)


def outward(prof, center_idx, n):
    """由中心向两侧找首个「连续 RUN 个采样均值 > THR」的位置。"""
    if n <= RUN * 2:
        return None, None
    left = right = None
    k = center_idx
    while k < n - RUN:
        if prof[k:k + RUN].mean() > THR:
            right = k
            break
        k += 1
    k = center_idx
    while k > RUN:
        if prof[k - RUN:k].mean() > THR:
            left = k
            break
        k -= 1
    return left, right


MAX_SLOPE = 0.25        # 下边界斜率上限（归一化坐标，约 14°）
MAX_BOT_DELTA = 0.09    # 下边界端点相对轴对齐基准的最大偏移


def ts_line(px, py):
    """Theil-Sen 中位数斜率 + 中位截距；与 Swift 端 fitBottomSlope 严格等价。"""
    n = len(px)
    if n < 10:
        return None
    sl = []
    step = max(1, n // 24)
    for i in range(0, n - step, step):
        for j in range(i + step, n, step):
            dx = px[j] - px[i]
            if abs(dx) > 1e-4:
                sl.append((py[j] - py[i]) / dx)
    if len(sl) < 10:
        return None
    slope = max(-MAX_SLOPE, min(MAX_SLOPE, float(np.median(sl))))
    inter = float(np.median(np.array(py) - slope * np.array(px)))
    return slope, inter


LEFT_INSET = 0.005        # 左边护栏内收（避开桌面阴影带）
RIGHT_INSET = 0.008       # 右边护栏内收
MIN_GRAD = 2.5            # 亮度台阶最小梯度（低于则退回粗边界）
CHORD_PAD = 2.0           # 底边弦线内收像素（避开纸下阴影）


def pick_peak(grad, center, dim, sign):
    """在中心邻域 ±6% 内取亮度梯度极值作为真实纸边（sign>0 亮进，<0 亮出）。"""
    half = max(12, int(dim * 0.06))
    lo = max(2, center - half)
    hi = min(len(grad) - 3, center + half)
    if hi <= lo:
        return None
    seg = grad[lo:hi]
    idx = int(np.argmax(seg)) if sign > 0 else int(np.argmin(seg))
    val = float(seg[idx])
    if (sign > 0 and val <= MIN_GRAD) or (sign < 0 and -val <= MIN_GRAD):
        return None
    return lo + idx


def refine_bottom(dens, l, t, r, b_px):
    """底边端点弦：在左右角邻域各取低纹理 mask 底边界的中位数，连成直线。

    旧做法用全宽 Theil-Sen 直线外推到左右端点，遇到纸边弯曲（r21 真机导入样张
    底边中段下垂）会外推出桌面三角区或切掉纸角。改用两端点邻域中位数，天然只
    贴合角部、不放大中段鼓包；直线略有内收（CHORD_PAD）以避开纸下阴影带。
    """
    h, w = dens.shape
    low = dens < 0.16
    lo_w = max(2, int(h * 0.10))
    hi_w = max(2, int(h * 0.08))
    lo_y = max(0, b_px - lo_w)
    hi_y = min(h - 1, b_px + hi_w)

    def med_bot(xa, xb):
        vals = []
        for x in range(xa, xb):
            c = np.where(low[lo_y:hi_y + 1, x])[0]
            if len(c):
                vals.append(float(lo_y + c.max()))
        return float(np.median(vals)) if vals else None

    yl = med_bot(int(l * w) + 2, int(l * w) + 28)
    yr = med_bot(int(r * w) - 28, int(r * w) - 2)
    if yl is None or yr is None:
        return None
    yl -= CHORD_PAD
    yr -= CHORD_PAD
    yl = min(1.0, max(t + 0.15, yl / h))
    yr = min(1.0, max(t + 0.15, yr / h))
    q = [(l, t), (r, t), (r, yr), (l, yl)]
    return q if plausible(q) else None


def detect(g):
    """等价复刻 detectByTexture，返回归一化四边形 [tl,tr,br,bl] 或 None。
    g 必须是已降采样到 400px 尺度的灰度图。"""
    h, w = g.shape
    dens = texture_density(g)
    on, _, _ = gate(dens)
    if not on:
        return None, dens
    y0, y1 = int(h * (0.5 - BAND)), int(h * (0.5 + BAND))
    x0, x1 = int(w * (0.5 - BAND)), int(w * (0.5 + BAND))
    if y1 <= y0 or x1 <= x0:
        return None, dens
    col = dens[y0:y1, :].mean(axis=0)
    row = dens[:, x0:x1].mean(axis=1)
    li, ri = outward(col, w // 2, w)
    ti, bi = outward(row, h // 2, h)
    if any(v is None for v in (li, ri, ti, bi)):
        return None, dens
    l = max(0.0, li / w + SHRINK_H)
    r = min(1.0, ri / w - SHRINK_H)
    t = max(0.0, ti / h - EXPAND_V)
    b = min(1.0, bi / h + EXPAND_V)
    base = [(l, t), (r, t), (r, b), (l, b)]

    # 亮度台阶精修：粗密度的双大窗模糊会把边界向内拉 0.03~0.04（r21 真机导入样张
    # 顶部切掉半行字）。纸张边缘伴随一圈暗阴影，亮度一阶差分在真实边缘处出现尖峰，
    # 用它替代模糊密度的 0.16 穿越点，并保留小幅护栏内收。
    row_l = g[:, x0:x1].mean(axis=1)
    col_l = g[y0:y1, :].mean(axis=0)
    gr = np.gradient(row_l)
    gc = np.gradient(col_l)
    tPx = pick_peak(gr, int(round(t * h)), h, +1)
    bPx = pick_peak(gr, int(round(b * h)), h, -1)
    lPx = pick_peak(gc, int(round(l * w)), w, +1)
    rPx = pick_peak(gc, int(round(r * w)), w, -1)
    l2 = max(0.0, min(1.0, lPx / w + LEFT_INSET)) if lPx is not None else l
    r2 = max(0.0, min(1.0, rPx / w - RIGHT_INSET)) if rPx is not None else r
    t2 = max(0.0, min(1.0, tPx / h)) if tPx is not None else t
    bPx2 = bPx if bPx is not None else int(round(b * h))
    q = refine_bottom(dens, l2, t2, r2, bPx2)
    if q is not None:
        return q, dens
    if bPx is not None:
        base = [(l2, t2), (r2, t2), (r2, bPx / h), (l2, bPx / h)]
        if plausible(base):
            return base, dens
    return base, dens


def quad_area(q):
    return abs(sum(q[i][0] * q[(i + 1) % 4][1] - q[(i + 1) % 4][0] * q[i][1]
                   for i in range(4))) / 2


def plausible(q):
    """等价 Swift DocumentDetector.plausible。"""
    if q is None:
        return False
    a = quad_area(q)
    if not (0.15 < a < 0.96):
        return False
    wT = np.hypot(q[1][0] - q[0][0], q[1][1] - q[0][1])
    wB = np.hypot(q[2][0] - q[3][0], q[2][1] - q[3][1])
    hL = np.hypot(q[3][0] - q[0][0], q[3][1] - q[0][1])
    hR = np.hypot(q[2][0] - q[1][0], q[2][1] - q[1][1])
    w, h = (wT + wB) / 2, (hL + hR) / 2
    return 0.22 < w / max(h, 0.001) < 4.5


def draw_quad(path, q, out):
    im = Image.open(path).convert("RGB")
    if q:
        d = ImageDraw.Draw(im)
        poly = [(int(p[0] * im.width), int(p[1] * im.height)) for p in q]
        d.line(poly + [poly[0]], fill=(255, 0, 0), width=4)
    im.save(out)


# ---- 端到端：单应性透视矫正（模拟 CIPerspectiveCorrection）----
def homography(src, dst):
    A, b = [], []
    for (x, y), (u, v) in zip(src, dst):
        A.append([x, y, 1, 0, 0, 0, -u * x, -u * y]); b.append(u)
        A.append([0, 0, 0, x, y, 1, -v * x, -v * y]); b.append(v)
    h = np.linalg.solve(np.array(A, float), np.array(b, float))
    return np.r_[h, 1].reshape(3, 3)


def rectify(img, q, out_w=900, out_h=1200):
    h, w = img.shape[:2]
    src = np.array([[p[0] * w, p[1] * h] for p in q], float)
    dst = np.array([[0, 0], [out_w, 0], [out_w, out_h], [0, out_h]], float)
    Hi = np.linalg.inv(homography(src, dst))
    ys, xs = np.mgrid[0:out_h, 0:out_w].astype(np.float32)
    p = np.stack([xs.ravel(), ys.ravel(), np.ones_like(xs).ravel()], 0)
    t = Hi @ p
    sx = (t[0] / t[2]).reshape(out_h, out_w)
    sy = (t[1] / t[2]).reshape(out_h, out_w)
    x0, y0 = np.floor(sx).astype(int), np.floor(sy).astype(int)
    fx, fy = sx - x0, sy - y0
    H, W = img.shape[:2]

    def get(xx, yy, c):
        return img[np.clip(yy, 0, H - 1), np.clip(xx, 0, W - 1), c]

    out = np.zeros((out_h, out_w, 3), np.float32)
    for c in range(3):
        a, b, cc, d = get(x0, y0, c), get(x0 + 1, y0, c), get(x0, y0 + 1, c), get(x0 + 1, y0 + 1, c)
        out[..., c] = a * (1 - fx) * (1 - fy) + b * fx * (1 - fy) + cc * (1 - fx) * fy + d * fx * fy
    return np.clip(out, 0, 255).astype(np.uint8)


def rectify_by_aspect(img, q, target=1200):
    """按四边形宽高比输出，避免固定 3:4 拉伸。

    ar = 纸张像素宽/高。ar>1 表示横版，长边应为宽；ar<=1 表示竖版，长边应为高。
    （历史 bug：ar>1 时曾把长边赋给高，导致横版纸张被拉成竖版，端到端预览失真。）
    """
    h, w = img.shape[:2]
    rw = (q[1][0] - q[0][0]) * w
    rh = (q[3][1] - q[0][1]) * h
    ar = rw / max(rh, 1)
    if ar > 1:
        ow, oh = target, max(16, int(target / ar))
    else:
        ow, oh = max(16, int(target * ar)), target
    return rectify(img, q, ow, oh)


def main():
    e2e = "--e2e" in sys.argv
    paths = [p for p in sys.argv[1:] if not p.startswith("--")]
    if not paths:
        skip = ("compare", "quad", "_low", "detect", "e2e", "design", "final",
                "deliver", "q0.", "_check", "orient_90", "sim_", "v400", "v4_", "v5_",
                "dens", "zoom", "app", "_rect")
        paths = [p for p in sorted(glob.glob(os.path.join(DATA, "*.png")))
                 if not any(k in os.path.basename(p) for k in skip)]
    print("== 四角检测仿真（严格 400px 等价 Swift）==")
    print("%-28s %-8s %-7s %-7s %s" % ("样本", "门控", "边缘", "中心", "四边形"))
    for p in paths:
        n = os.path.basename(p)
        a = swift_downsample(p)
        g = gray(a)
        dens = texture_density(g)
        on, e, c = gate(dens)
        q, _ = detect(g)
        status = "OK area=%.3f" % quad_area(q) if q and plausible(q) else ("拒绝" if q else "-")
        print("%-28s %-8s %-7.3f %-7.3f %s" % (n[:28], "触发" if on else "-", e, c, status))
        if q:
            draw_quad(p, q, os.path.join(DATA, "detsim_quad_" + n))
            if e2e and plausible(q):
                qq = [(min(1, max(0, v[0])), min(1, max(0, v[1]))) for v in q]
                rect = rectify_by_aspect(a, qq)
                out = enhance(rect.astype(np.float32))
                Image.fromarray(out).save(os.path.join(DATA, "detsim_e2e_" + n))
                m = metrics(out.astype(np.float32))
                print("   端到端裁切+增强: 均值%.1f 对比度%.1f 暗占比%.3f 亮占比%.3f"
                      % (m["mean"], m["std"], m["dark"], m["bright"]))


if __name__ == "__main__":
    main()
