#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
四角检测离线仿真台
------------------
在 Windows 本机用 NumPy 等价复刻 iOS 端 DocumentDetector.detectByTexture 的判据，
对真实样张验证「纹理包围门控 + 扫描线稳健拟合」能否正确框出纸张，并可进一步
串联透视矫正与 offline_enhance_sim.enhance，端到端预览「裁切 + 增强」效果。

用途：把「四角检测调参 → 装包 → 拍照 → 发图」的往返，压缩成本地仿真看图。
注意：只复刻确定性的像素判据，不复刻 Vision 文档分割/矩形检测（真机能力）。

算法（与 Swift 端一致）：
  1. 高频像素 hp = |lum - boxBlur(lum,2)| > 9
  2. 纹理密度 dens = boxBlur(boxBlur(hp, min(h,w)/28), min(h,w)/40)
  3. 门控：外围密度 > 0.18 且 > 中心密度 * 1.4（有桌纹包围才启用）
  4. low = dens < 0.26，逐行/列取 5%/95% 分位边界
  5. 四条边最小二乘 + 迭代剔除 25% 离群点（robust fit），求交点得四边形
参数由 r18 真机样张标定，全样本门控与 plausible 回归见 docs/testdata。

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


def load(path):
    return np.asarray(Image.open(path).convert("RGB")).astype(np.float32)


def gray(a):
    return 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]


def texture_density(g):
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


def quantile_bounds(row):
    xs = np.flatnonzero(row)
    n = row.size
    if xs.size < n // 5:
        return None
    return float(xs[xs.size // 20]), float(xs[xs.size - xs.size // 20 - 1])


def robust_fit(xs, ys, trim=0.25):
    xs = np.asarray(xs, float)
    ys = np.asarray(ys, float)
    if len(xs) < 8 or xs.max() - xs.min() < 20:
        return None
    a, b = np.polyfit(xs, ys, 1)
    for _ in range(4):
        r = np.abs(ys - (a * xs + b))
        keep = r <= np.percentile(r, 100 * (1 - trim))
        if keep.sum() < 8:
            break
        a, b = np.polyfit(xs[keep], ys[keep], 1)
    return (float(a), float(b))


def detect(g, threshold=0.26):
    """等价复刻 detectByTexture，返回归一化四边形 [tl,tr,br,bl] 或 None"""
    h, w = g.shape
    dens = texture_density(g)
    on, _, _ = gate(dens)
    if not on:
        return None, dens
    low = dens < threshold

    leftY, leftX, rightY, rightX = [], [], [], []
    for y in range(h):
        b = quantile_bounds(low[y])
        if b and b[1] - b[0] >= w / 4:
            leftY.append(float(y)); leftX.append(b[0])
            rightY.append(float(y)); rightX.append(b[1])
    topX, topY, botX, botY = [], [], [], []
    for x in range(w):
        b = quantile_bounds(low[:, x])
        if b and b[1] - b[0] >= h / 4:
            topX.append(float(x)); topY.append(b[0])
            botX.append(float(x)); botY.append(b[1])
    lines = [robust_fit(leftY, leftX), robust_fit(rightY, rightX),
             robust_fit(topX, topY), robust_fit(botX, botY)]
    if any(l is None for l in lines):
        return None, dens
    (la, lb), (ra, rb), (ta, tb), (ba, bb) = lines

    def inter(v, hh):
        den = 1 - v[0] * hh[0]
        y = (hh[0] * v[1] + hh[1]) / den if abs(den) > 1e-3 else h / 2
        x = v[0] * y + v[1]
        return (x / w, y / h)

    return [inter((la, lb), (ta, tb)), inter((ra, rb), (ta, tb)),
            inter((ra, rb), (ba, bb)), inter((la, lb), (ba, bb))], dens


def quad_area(q):
    return abs(sum(q[i][0] * q[(i + 1) % 4][1] - q[(i + 1) % 4][0] * q[i][1]
                   for i in range(4))) / 2


def plausible(q):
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


def main():
    e2e = "--e2e" in sys.argv
    paths = [p for p in sys.argv[1:] if not p.startswith("--")]
    if not paths:
        skip = ("compare", "quad", "_low", "detect", "e2e", "design", "final",
                "deliver", "q0.", "_check", "orient_90", "sim_")
        paths = [p for p in sorted(glob.glob(os.path.join(DATA, "*.png")))
                 if not any(k in os.path.basename(p) for k in skip)]
    print("== 四角检测仿真 ==")
    print("%-28s %-8s %-7s %-7s %s" % ("样本", "门控", "边缘", "中心", "四边形"))
    for p in paths:
        n = os.path.basename(p)
        a = load(p)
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
                rect = rectify(a, qq)
                out = enhance(rect.astype(np.float32))
                Image.fromarray(out).save(os.path.join(DATA, "detsim_e2e_" + n))
                m = metrics(out.astype(np.float32))
                print("   端到端裁切+增强: 均值%.1f 对比度%.1f 暗占比%.3f 亮占比%.3f"
                      % (m["mean"], m["std"], m["dark"], m["bright"]))


if __name__ == "__main__":
    main()
