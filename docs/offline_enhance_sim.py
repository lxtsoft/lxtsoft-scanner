#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
离线图像增强仿真测试台
----------------------
用途：在 Windows 本机用 NumPy 等价复刻 iOS 端 ImageProcessing.enhance 的算法，
对用户提供的真实样张直接产出「原图 / App 真机输出 / 新算法仿真」对比图与量化指标，
从而在提交代码、推 CI、装真机之前就验证增强算法是否真的产生可见改善。

这不是 UI 自动化测试：它只验证确定性的像素算法，不验证 VisionKit 相机、
透视矫正、方向识别与 SwiftUI 界面（那些必须在真机上验收）。但它能把
「调参 → 装包 → 拍照 → 发图」的往返，压缩成「调参 → 本地仿真看图 → 确认后再出包」。

算法（与 Swift 端 ImageProcessing.enhance 一致）：局部背景除法归一化
（ratio = base / 局部背景，纸面恒白、墨迹按相对深度压黑）+ 非纸面纹理抑制
（密集周期性高频判为桌纹/摩尔纹并压白）+ 降噪与反锐化掩模。
深色桌面因局部背景本身低而保持白，避免全局拉伸的压黑过冲。
判据经 r18 真机样张验证：拍照样张 mean 244.5 / std 26.4 / 暗占比 0.016 / 亮占比 0.974，
与扫描全能王参考（248.1 / 34.1 / 0.022 / 0.971）对齐。

用法:
    python docs/offline_enhance_sim.py                     # 跑 docs/testdata 下全部样本
    python docs/offline_enhance_sim.py path/to/photo.jpg   # 跑指定图片

输出:
    docs/testdata/sim_<name>.png        单张增强结果
    docs/testdata/sim_compare.png       三栏总对比图
    stdout                             量化指标（亮度均值/标准差/暗占比/亮占比）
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

    def integ(x, axis):
        if axis == 0:
            z = np.zeros((x.shape[0] + 1, x.shape[1]), dtype=np.float32)
            z[1:] = np.cumsum(x, axis=0)
            out = z[2 * r + 1:] - z[:-(2 * r + 1)]
        else:
            z = np.zeros((x.shape[0], x.shape[1] + 1), dtype=np.float32)
            z[:, 1:] = np.cumsum(x, axis=1)
            out = z[:, 2 * r + 1:] - z[:, :-(2 * r + 1)]
        return out / float(2 * r + 1)

    tmp = integ(p, 1)
    return integ(tmp, 0).astype(np.float32)


def percentile(hist, count, fraction, floor_v, ceil_v):
    target = int(count * fraction)
    acc = 0
    for t in range(256):
        acc += hist[t]
        if acc >= target:
            return float(min(ceil_v, max(floor_v, t)))
    return float(ceil_v)


def enhance(rgb, contrast=1.06, sharpness=0.35, denoise=0.10,
            brightness=0.0, background_cleanup=True, shadow_removal=True,
            mode="grayscale"):
    """等价复刻 ImageProcessing.enhance；rgb 为 float32 [0,255] (h,w,3)"""
    img = rgb.astype(np.float32)
    h, w = img.shape[:2]
    r, g, b = img[..., 0], img[..., 1], img[..., 2]
    lum = 0.299 * r + 0.587 * g + 0.114 * b
    count = h * w

    # 1. 亮部白平衡
    wb = np.ones(3, dtype=np.float32)
    m = lum > 170
    if m.sum() > count * 0.02:
        avg = np.array([r[m].mean(), g[m].mean(), b[m].mean()], dtype=np.float32)
        target = avg.mean()
        wb = np.clip(target / np.maximum(avg, 40), 0.78, 1.30)
    rr, gg, bb = r * wb[0], g * wb[1], b * wb[2]
    base = 0.299 * rr + 0.587 * gg + 0.114 * bb

    # 3. 局部背景（低频光照场）
    bg_radius = max(12, min(h, w) // 16)
    neutral_bg = box_blur(base, bg_radius)

    # 4. 文档归一化：纸面恒白、墨迹按相对深度压黑
    gain, white, soft = 2.4, 250.0, 10.0 / 255.0
    off = brightness * 120.0
    cg = 1.0 + (max(contrast, 0.5) - 1.0) * 0.35
    if background_cleanup:
        ratio = base / np.maximum(neutral_bg, 1.0)
        depth = np.clip((1.0 - ratio) * gain * cg, 0, 1)
        depth = np.clip((depth - soft) / (1.0 - soft), 0, 1)
        readable = np.clip(white * (1.0 - depth) + off, 0, 255)
    else:
        extra = 0.95 if shadow_removal else 0.60
        k = 1.0 + (max(contrast, 0.5) - 1.0) * 0.8 + extra
        readable = np.clip(neutral_bg + (base - neutral_bg) * k + off, 0, 255)

    # 4b. 非纸面纹理抑制
    if background_cleanup:
        local = box_blur(base, 2)
        hp = (np.abs(base - local) > 9).astype(np.float32)
        dens = box_blur(hp, max(4, min(h, w) // 28))
        dens = box_blur(dens, 2)
        mask = np.clip((dens - 0.24) / 0.20, 0, 1)
        readable = readable * (1 - mask) + white * mask

    # 6. 降噪
    if denoise > 0.001:
        sm = box_blur(readable, 1)
        d = denoise * 0.25
        readable = readable * (1 - d) + sm * d

    # 7. 反锐化掩模
    if sharpness > 0.001:
        bl = box_blur(readable, 1)
        readable = np.clip(readable + sharpness * 0.85 * (readable - bl), 0, 255)

    # 8. 黑白二值化（仅 .blackAndWhite）
    if mode == "blackAndWhite":
        rad = max(4, min(w, h) // 110)
        lo = box_blur(readable, rad)
        th = np.clip(lo * 0.93 + 4, 55, 220)
        delta = readable - th
        readable = np.where(delta < -9, 0, np.where(delta > 9, 255, (delta + 9) / 18 * 255))

    # 9. 写回：彩色以明暗增量叠加保留纸色；灰度/黑白直接输出归一化文档
    if mode == "color":
        delta = readable - base
        out_rgb = np.stack([rr + delta, gg + delta, bb + delta], axis=-1)
    else:
        out_rgb = np.stack([readable, readable, readable], axis=-1)
    return np.clip(out_rgb, 0, 255).astype(np.uint8)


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
        out = enhance(base)
        Image.fromarray(out).save(os.path.join(DATA, "sim_%s.png" % name))
        ma, mb = metrics(base), metrics(out)
        print("%-12s 原图: 均值%.1f 对比度%.1f 暗占比%.3f | 新增强: 均值%.1f 对比度%.1f 暗占比%.3f 亮占比%.3f"
              % (name, ma["mean"], ma["std"], ma["dark"],
                 mb["mean"], mb["std"], mb["dark"], mb["bright"]))
        cols = [("原图(真实照片)", Image.fromarray(base)),
                ("新算法仿真输出", Image.fromarray(out))]
        if app:
            cols.insert(1, ("App真机输出", Image.open(app).convert("RGB")))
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
