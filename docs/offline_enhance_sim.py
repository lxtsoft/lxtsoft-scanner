#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
离线图像增强仿真测试台
----------------------
用途：在 Windows 本机用 NumPy 等价复刻 iOS 端 ImageProcessing.enhance 的算法，
对用户提供的真实样张直接产出「原图 / 旧版真机输出 / 新算法仿真」对比图与量化指标，
从而在提交代码、推 CI、装真机之前就验证增强算法是否真的产生可见改善。

这不是 UI 自动化测试：它只验证确定性的像素算法，不验证 VisionKit 相机、
透视矫正与 SwiftUI 界面（那些必须在真机上验收）。但它能把「调参 → 装包 → 拍照 → 发图」
的往返，压缩成「调参 → 本地仿真看图 → 确认后再出包」。

用法:
    python docs/offline_enhance_sim.py                     # 跑 docs/testdata 下全部样本
    python docs/offline_enhance_sim.py path/to/photo.jpg   # 跑指定图片

输出:
    docs/testdata/sim_<name>.png        单张增强结果
    docs/testdata/sim_compare.png       三栏总对比图
    stdout                             量化指标（亮度均值/标准差/暗像素占比）
"""
import os
import sys
import glob
import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "testdata")


# ---- 与 Swift boxBlur 等价的可分离滑动窗口均值（edge 复制边界）----
def box_blur(a, radius):
    r = int(radius)
    if r <= 0:
        return a.copy()
    h, w = a.shape
    p = np.pad(a, ((r, r), (r, r)), mode="edge").astype(np.float32)
    c = np.cumsum(p, axis=0)
    # 竖向窗口均值 (h+2r, w+2r) -> 取中心 h 行
    def win(cs, axis, n):
        z = np.zeros_like(cs)
        z[:r + 1] = cs[:r + 1]
        return cs
    # 用积分图方式更简洁
    def integ(x, axis):
        z = np.zeros((x.shape[0] + 1, x.shape[1]), dtype=np.float32) if axis == 0 else \
            np.zeros((x.shape[0], x.shape[1] + 1), dtype=np.float32)
        if axis == 0:
            z[1:] = np.cumsum(x, axis=0)
            out = z[2 * r + 1:] - z[:-(2 * r + 1)]
        else:
            z[:, 1:] = np.cumsum(x, axis=1)
            out = z[:, 2 * r + 1:] - z[:, :-(2 * r + 1)]
        return out / float(2 * r + 1)
    tmp = integ(p, 1)          # (h+2r, w)
    out = integ(tmp, 0)        # (h, w)
    return out.astype(np.float32)


def percentile(hist, count, fraction, floor_v, ceil_v):
    target = int(count * fraction)
    acc = 0
    for t in range(256):
        acc += hist[t]
        if acc >= target:
            return float(min(ceil_v, max(floor_v, t)))
    return float(ceil_v)


def enhance(rgb, contrast=1.06, sharpness=0.35, denoise=0.10,
            brightness=0.0, stretch_strength=1.0, mode="color"):
    """等价复刻 ImageProcessing.enhance；rgb 为 float32 [0,255] (h,w,3)"""
    img = rgb.astype(np.float32)
    h, w = img.shape[:2]
    r, g, b = img[..., 0], img[..., 1], img[..., 2]
    lum = 0.299 * r + 0.587 * g + 0.114 * b
    li = np.clip(lum, 0, 255).astype(np.int32).ravel()
    hist = np.bincount(li, minlength=256)
    count = h * w

    # 1. 亮部白平衡
    wb = np.ones(3, dtype=np.float32)
    m = lum > 170
    if m.sum() > count * 0.02:
        avg = np.array([r[m].mean(), g[m].mean(), b[m].mean()], dtype=np.float32)
        target = avg.mean()
        wb = np.clip(target / np.maximum(avg, 40), 0.78, 1.30)

    # 2. 亮部主导的白点 / 全局低位黑点
    # 深色背景占大面积时，全局百分位会被背景主导，导致纸面被压暗；
    # 故白点只统计亮部像素（纸张），避免背景污染。
    bright = li > 140
    bcount = int(bright.sum())
    if bcount > count * 0.05:
        bhist = np.bincount(li[bright] - 0, minlength=256)
        white = percentile(bhist, bcount, 0.55, 200, 252)
        black = percentile(hist, count, 0.02, 6, 55)
    else:
        white = percentile(hist, count, 0.88, 190, 252)
        black = percentile(hist, count, 0.03, 6, 90)
    span = max(60.0, white - black)

    # 3. 对比度拉伸
    rr, gg, bb = r * wb[0], g * wb[1], b * wb[2]
    lum_wb = 0.299 * rr + 0.587 * gg + 0.114 * bb
    tgt = np.clip((lum_wb - black) / span * 255.0, 0, 255)
    mixed = lum_wb + (tgt - lum_wb) * stretch_strength
    mixed = np.clip(mixed, 0, 255)
    stretched = mixed
    gain = np.clip(mixed / np.maximum(lum_wb, 1.0), 0.75, 1.55)
    out_rgb = np.stack([rr * gain, gg * gain, bb * gain], axis=-1)
    out_rgb = np.clip(out_rgb, 0, 255)

    # 4. 局部对比度
    radius = max(3, min(w, h) // 80)
    local = box_blur(stretched, radius)
    detail_gain = 1.06 + (max(contrast, 0.5) - 1.0) * 0.6
    off = brightness * 120.0
    readable = np.clip(local + (stretched - local) * detail_gain + off, 0, 255)

    # 5. 降噪
    if denoise > 0.001:
        sm = box_blur(readable, 1)
        d = denoise * 0.25
        readable = readable * (1 - d) + sm * d

    # 6. 反锐化掩模
    if sharpness > 0.001:
        bl = box_blur(readable, 1)
        k = sharpness * 0.85
        readable = np.clip(readable + k * (readable - bl), 0, 255)

    # 7. 黑白二值化
    if mode == "blackAndWhite":
        rad = max(4, min(w, h) // 110)
        lo = box_blur(readable, rad)
        th = np.clip(lo * 0.93 + 4, 55, 220)
        delta = readable - th
        readable = np.where(delta < -9, 0, np.where(delta > 9, 255, (delta + 9) / 18 * 255))

    # 8. 写回
    if mode == "color":
        delta = readable - stretched
        out_rgb = np.clip(out_rgb + delta[..., None], 0, 255)
    else:
        out_rgb = np.stack([readable, readable, readable], axis=-1)
    return out_rgb.astype(np.uint8), stretched, readable


def metrics(a):
    g = (0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2])
    return dict(mean=float(g.mean()), std=float(g.std()),
                dark=float((g < 120).mean()), bright=float((g > 200).mean()))


def label(im, text):
    canvas = Image.new("RGB", (im.width, im.height + 34), (250, 250, 250))
    canvas.paste(im, (0, 34))
    ImageDraw.Draw(canvas).text((8, 9), text, fill=(20, 20, 20))
    return canvas


def main():
    os.makedirs(DATA, exist_ok=True)
    if len(sys.argv) > 1:
        pairs = [(p, None) for p in sys.argv[1:]]
    else:
        pairs = []
        for raw in sorted(glob.glob(os.path.join(DATA, "raw_*.png"))):
            app = raw.replace("raw_", "app_")
            pairs.append((raw, app if os.path.exists(app) else None))

    rows = []
    print("==", "离线增强仿真", "==")
    for raw, app in pairs:
        name = os.path.splitext(os.path.basename(raw))[0]
        base = np.asarray(Image.open(raw).convert("RGB"))
        # 统一缩放到处理边长上限，模拟 Swift maxSide=2400
        scale = min(1.0, 2400.0 / max(base.shape[:2]))
        if scale < 1.0:
            base = np.asarray(Image.fromarray(base).resize(
                (int(base.shape[1] * scale), int(base.shape[0] * scale))))
        out, _, _ = enhance(base)
        Image.fromarray(out).save(os.path.join(DATA, "sim_%s.png" % name))
        ma, mb = metrics(base), metrics(out)
        print("%-12s 原图: 均值%.1f 对比度%.1f 暗占比%.3f | 新增强: 均值%.1f 对比度%.1f 暗占比%.3f 亮占比%.3f"
              % (name, ma["mean"], ma["std"], ma["dark"],
                 mb["mean"], mb["std"], mb["dark"], mb["bright"]))
        cols = [("原图(真实照片)", Image.fromarray(base)),
                ("新算法仿真输出", Image.fromarray(out))]
        if app:
            cols.insert(1, ("旧版真机输出", Image.open(app).convert("RGB")))
        tw = 360
        th = int(tw * base.shape[0] / base.shape[1])
        strip = Image.new("RGB", (tw * len(cols) + 10 * (len(cols) + 1), th + 44), (235, 235, 235))
        for i, (t, im) in enumerate(cols):
            strip.paste(label(im.resize((tw, th)), t), (10 + i * (tw + 10), 5))
        rows.append(strip)

    if rows:
        W = max(r.width for r in rows)
        H = sum(r.height + 10 for r in rows) + 10
        sheet = Image.new("RGB", (W, H), (255, 255, 255))
        y = 10
        for r in rows:
            sheet.paste(r, (0, y)); y += r.height + 10
        sheet.save(os.path.join(DATA, "sim_compare.png"))
        print("对比图:", os.path.join(DATA, "sim_compare.png"))


if __name__ == "__main__":
    main()
