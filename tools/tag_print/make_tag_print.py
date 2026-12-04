#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 AprilTag 36h11 的 A4 拼贴打印件（1:1 矢量）。

大码 ID0：黑框 600 mm + 白边 75 mm，总 750 mm；4x4 = 16 页 A4。
小码 ID1：黑框 80 mm + 白边 24 mm，总 128 mm；单页 A4。

打印时务必选择 100% / 实际大小，关闭“适合页面”。每页顶部有 100 mm
校验尺，打印后先量它，再量黑框四边，实测值回填 UAV_TAG_*_SIZE。
"""
import os

import cv2
import numpy as np
from PIL import Image, ImageDraw
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen import canvas

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)

# ---- 尺寸（mm） ----
BIG_FRAME = 600.0
BIG_QUIET = 75.0          # 36h11 的 1 个模块 = 600/8
BIG_TOTAL = BIG_FRAME + 2 * BIG_QUIET   # 750
TILE = BIG_TOTAL / 4.0    # 187.5，4x4 正好 750
SMALL_FRAME = 80.0
SMALL_QUIET = 24.0        # 1.6 倍白底：80 * 1.6 = 128
SMALL_TOTAL = SMALL_FRAME + 2 * SMALL_QUIET

A4_W, A4_H = 210.0, 297.0
MX = (A4_W - TILE) / 2.0
MY = (A4_H - TILE) / 2.0

DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)


def register_cn_font():
    candidates = [
        (r"C:\Windows\Fonts\msyh.ttc", 0),
        (r"C:\Windows\Fonts\simhei.ttf", None),
        (r"C:\Windows\Fonts\simsun.ttc", 0),
    ]
    for path, idx in candidates:
        if not os.path.exists(path):
            continue
        try:
            if idx is None:
                pdfmetrics.registerFont(TTFont("CN", path))
            else:
                pdfmetrics.registerFont(TTFont("CN", path, subfontIndex=idx))
            return "CN"
        except Exception:
            continue
    raise RuntimeError("找不到可用中文字体（msyh/simhei/simsun）")


CN = register_cn_font()


def marker_grid(tag_id):
    """返回 8x8 布尔网格，True=黑。用 cv2 生成后按模块中心采样。"""
    n = 8
    ppc = 16
    img = cv2.aruco.generateImageMarker(DICT, tag_id, n * ppc, 1)
    grid = img.reshape(n, ppc, n, ppc).mean(axis=(1, 3)) < 128
    rec = np.where(grid, 0, 255).astype(np.uint8)
    rec = np.repeat(np.repeat(rec, ppc, axis=0), ppc, axis=1)
    assert np.array_equal(rec, img), f"ID{tag_id} 模块网格重建不一致"
    return grid


BIG_GRID = marker_grid(0)
SMALL_GRID = marker_grid(1)


def set_color(c, rgb):
    c.setFillColorRGB(*rgb)
    c.setStrokeColorRGB(*rgb)


def text(c, x, y, s, size=7, align="left", color=(0.30, 0.30, 0.30)):
    c.setFont(CN, size)
    c.setFillColorRGB(*color)
    if align == "center":
        c.drawCentredString(x * mm, y * mm, s)
    elif align == "right":
        c.drawRightString(x * mm, y * mm, s)
    else:
        c.drawString(x * mm, y * mm, s)


def draw_marker(c, x, y, frame, grid):
    """x/y 为黑框左下角（mm），y 轴向上。"""
    n = grid.shape[0]
    cell = frame / n
    c.setFillColorRGB(0, 0, 0)
    for r in range(n):
        for col in range(n):
            if grid[r, col]:
                c.rect((x + col * cell) * mm,
                       (y + frame - (r + 1) * cell) * mm,
                       cell * mm, cell * mm, stroke=0, fill=1)


def draw_ticks(c, x, y, w, h, tick=8.0):
    c.saveState()
    c.setStrokeColorRGB(0.55, 0.55, 0.55)
    c.setLineWidth(0.25)
    for cx, cy, dx, dy in ((x, y, -1, -1), (x + w, y, 1, -1),
                           (x, y + h, -1, 1), (x + w, y + h, 1, 1)):
        c.line(cx * mm, cy * mm, (cx + dx * tick) * mm, cy * mm)
        c.line(cx * mm, cy * mm, cx * mm, (cy + dy * tick) * mm)
    c.restoreState()


def draw_ruler(c, y=262.0):
    x0, length = 55.0, 100.0
    c.saveState()
    c.setStrokeColorRGB(0.35, 0.35, 0.35)
    c.setLineWidth(0.25)
    c.line(x0 * mm, y * mm, (x0 + length) * mm, y * mm)
    for i in range(0, 101, 10):
        h = 5.0 if i % 50 == 0 else 3.0
        c.line((x0 + i) * mm, y * mm, (x0 + i) * mm, (y + h) * mm)
    c.restoreState()
    text(c, 105, y - 6,
         "100 mm 校验尺：实测应为 100.0 mm；偏差 >0.2 mm 请调整打印缩放",
         6.2, "center")


def draw_big_tile(c, row, col):
    c.setPageSize(A4)
    c.saveState()
    p = c.beginPath()
    p.rect(MX * mm, MY * mm, TILE * mm, TILE * mm)
    c.clipPath(p, stroke=0, fill=0)
    ox = MX - col * TILE + BIG_QUIET
    oy = MY - (3 - row) * TILE + BIG_QUIET
    draw_marker(c, ox, oy, BIG_FRAME, BIG_GRID)
    c.restoreState()

    draw_ticks(c, MX, MY, TILE, TILE)
    draw_ruler(c)

    n = row * 4 + col + 1
    text(c, 105, 22,
         f"R{row + 1}C{col + 1} · 第 {n}/16 页 · 大码 ID0 黑框 600 mm · 沿四角角标裁切",
         6.5, "center")
    top = f"↑ 上接 R{row}C{col + 1}" if row > 0 else "↑ 外边界"
    bottom = f"↓ 下接 R{row + 2}C{col + 1}" if row < 3 else "↓ 外边界"
    left = f"← 左接 R{row + 1}C{col}" if col > 0 else "← 外边界"
    right = f"右接 R{row + 1}C{col + 2} →" if col < 3 else "外边界 →"
    text(c, 105, 247, top, 5.6, "center", (0.55, 0.55, 0.55))
    text(c, 105, 50, bottom, 5.6, "center", (0.55, 0.55, 0.55))
    c.saveState()
    c.translate((MX - 3.5) * mm, 148.5 * mm)
    c.rotate(90)
    text(c, 0, 0, left, 5.6, "center", (0.55, 0.55, 0.55))
    c.restoreState()
    c.saveState()
    c.translate((MX + TILE + 3.5) * mm, 148.5 * mm)
    c.rotate(90)
    text(c, 0, 0, right, 5.6, "center", (0.55, 0.55, 0.55))
    c.restoreState()
    c.showPage()


def draw_small_page(c):
    c.setPageSize(A4)
    x = (A4_W - SMALL_TOTAL) / 2.0
    y = (A4_H - SMALL_TOTAL) / 2.0
    draw_marker(c, x + SMALL_QUIET, y + SMALL_QUIET, SMALL_FRAME, SMALL_GRID)
    draw_ticks(c, x, y, SMALL_TOTAL, SMALL_TOTAL)
    draw_ruler(c)
    text(c, 105, 22,
         "第 17/18 页 · 小码 ID1 黑框 80 mm · 白边 24 mm · 沿四角角标裁切",
         6.5, "center")
    text(c, 105, y - 9,
         "贴在大码正中心：按 128 mm 方块的对角线交点对位",
         6.2, "center", (0.55, 0.55, 0.55))
    c.showPage()


def draw_cover(c):
    c.setPageSize(A4)
    text(c, 105, 276, "AprilTag A4 拼贴打印件（1:1 矢量）", 15, "center",
         (0.12, 0.12, 0.12))
    text(c, 105, 267, "ID0 大码 600 mm（16 页拼贴） + ID1 小码 80 mm（单页）",
         8.5, "center", (0.35, 0.35, 0.35))

    lines = [
        ("尺寸", "大码：黑框 600 mm、白边 75 mm、总 750×750 mm；4×4=16 页，每页 187.5 mm。"),
        ("", "小码：黑框 80 mm、白边 24 mm、总 128×128 mm；第 17 页单页打印。"),
        ("打印", "A4 / 缩放 100%（实际大小）/ 关闭“适合页面”/ 黑白高质量 / 哑光纸 120 g 以上 / 不省墨。"),
        ("校验", "每页顶部 100 mm 尺实测应为 100.0 mm；偏差 >0.2 mm 先调打印缩放，再量黑框四边。"),
        ("拼接", "顺序 R1C1→R1C4→R2C1→…→R4C4；沿四角角标裁切，贴 5 mm PVC/雪弗板，接缝错位 <0.5 mm。"),
        ("小码", "最后把小码 128 mm 方块贴到大码正中心，对角线交点对位。"),
        ("回填", "卡尺实测黑框边长（不含白边）后，写入 UAV_TAG_BIG_SIZE / UAV_TAG_SMALL_SIZE。"),
        ("注意", "纸面必须平整、无翘边、无亮膜；喷墨打印若黑框变胖，按实测值修正，不要用标称值。"),
        ("页码", "第 1–16 页大码，第 17 页小码，第 18 页本说明（不参与拼接）。"),
    ]
    y = 246
    for key, val in lines:
        if key:
            text(c, 22, y, key, 8, "left", (0.10, 0.10, 0.10))
        text(c, 40, y, val, 7.4, "left", (0.30, 0.30, 0.30))
        y -= 8.2

    # 4x4 拼接顺序图
    text(c, 105, 148, "拼接顺序（俯视，R=行 C=列）", 8, "center",
         (0.10, 0.10, 0.10))
    cell = 17.0
    x0, y0 = 105 - 2 * cell, 132
    c.setStrokeColorRGB(0.55, 0.55, 0.55)
    c.setLineWidth(0.25)
    for r in range(4):
        for col in range(4):
            x1 = x0 + col * cell
            y1 = y0 - r * cell
            c.rect(x1 * mm, (y1 - cell) * mm, cell * mm, cell * mm,
                   stroke=1, fill=0)
            text(c, x1 + cell / 2, y1 - cell / 2 - 2.2,
                 str(r * 4 + col + 1), 7.5, "center", (0.10, 0.10, 0.10))
    text(c, 105, 55,
         "说明页 · 不参与拼接", 7, "center", (0.55, 0.55, 0.55))
    c.showPage()


def build_pdf(path):
    c = canvas.Canvas(path, pagesize=A4)
    c.setTitle("AprilTag 36h11 ID0 600mm + ID1 80mm A4 tiled print")
    c.setAuthor("UAVControl tools/tag_print")
    for row in range(4):
        for col in range(4):
            draw_big_tile(c, row, col)
    draw_small_page(c)
    draw_cover(c)
    c.save()


def build_full_big(path):
    size = BIG_TOTAL
    c = canvas.Canvas(path, pagesize=(size * mm, size * mm))
    c.setTitle("AprilTag 36h11 ID0 600mm black frame, 750mm total")
    draw_marker(c, BIG_QUIET, BIG_QUIET, BIG_FRAME, BIG_GRID)
    c.showPage()
    c.save()


def build_small_single(path):
    c = canvas.Canvas(path, pagesize=A4)
    c.setTitle("AprilTag 36h11 ID1 80mm black frame, A4")
    x = (A4_W - SMALL_TOTAL) / 2.0
    y = (A4_H - SMALL_TOTAL) / 2.0
    draw_marker(c, x + SMALL_QUIET, y + SMALL_QUIET, SMALL_FRAME, SMALL_GRID)
    draw_ticks(c, x, y, SMALL_TOTAL, SMALL_TOTAL)
    draw_ruler(c)
    text(c, 105, 22,
         "ID1 小码 黑框 80 mm · 白边 24 mm · 沿四角角标裁切", 6.5, "center")
    c.showPage()
    c.save()


def pil_marker(img, ox, oy, frame, grid, ppm):
    draw = ImageDraw.Draw(img)
    n = grid.shape[0]
    cell = frame / n
    for r in range(n):
        for col in range(n):
            if grid[r, col]:
                x0 = (ox + col * cell) * ppm
                y0 = (oy + r * cell) * ppm
                draw.rectangle([x0, y0, x0 + cell * ppm - 1, y0 + cell * ppm - 1],
                               fill=0)


def build_previews():
    ppm = 2
    big = Image.new("L", (int(BIG_TOTAL * ppm), int(BIG_TOTAL * ppm)), 255)
    pil_marker(big, BIG_QUIET, BIG_QUIET, BIG_FRAME, BIG_GRID, ppm)
    big_path = os.path.join(OUT, "preview_big_ID0.png")
    big.save(big_path)

    small = Image.new("L", (int(SMALL_TOTAL * ppm), int(SMALL_TOTAL * ppm)), 255)
    pil_marker(small, SMALL_QUIET, SMALL_QUIET, SMALL_FRAME, SMALL_GRID, ppm)
    small_path = os.path.join(OUT, "preview_small_ID1.png")
    small.save(small_path)

    pad = Image.new("L", (int(BIG_TOTAL * ppm), int(BIG_TOTAL * ppm)), 255)
    pil_marker(pad, BIG_QUIET, BIG_QUIET, BIG_FRAME, BIG_GRID, ppm)
    s = (BIG_TOTAL - SMALL_TOTAL) / 2.0
    d = ImageDraw.Draw(pad)
    d.rectangle([s * ppm, s * ppm, (s + SMALL_TOTAL) * ppm,
                 (s + SMALL_TOTAL) * ppm], fill=255)
    pil_marker(pad, (BIG_TOTAL - SMALL_FRAME) / 2.0,
               (BIG_TOTAL - SMALL_FRAME) / 2.0, SMALL_FRAME, SMALL_GRID, ppm)
    pad_path = os.path.join(OUT, "preview_assembled_pad.png")
    pad.save(pad_path)
    return big_path, small_path, pad_path


def detect_ids(path):
    img = cv2.imread(path, cv2.IMREAD_GRAYSCALE)
    detector = cv2.aruco.ArucoDetector(DICT, cv2.aruco.DetectorParameters())
    _, ids, _ = detector.detectMarkers(img)
    return [] if ids is None else sorted(ids.flatten().tolist())


def main():
    pdf = os.path.join(OUT, "tag_print_A4_tiles.pdf")
    build_pdf(pdf)
    build_full_big(os.path.join(OUT, "big_ID0_600mm_full.pdf"))
    build_small_single(os.path.join(OUT, "small_ID1_80mm_A4.pdf"))
    big, small, pad = build_previews()

    print("输出目录:", OUT)
    print("A4 拼贴 PDF:", pdf, "(16 大码 + 1 小码 + 1 说明 = 18 页)")
    print("大码检测:", detect_ids(big))
    print("小码检测:", detect_ids(small))
    print("装配预览检测（大码中心贴小码后）:", detect_ids(pad))
    print("注意：小码居中贴到大码后，两者同时足够大时 OpenCV 可能只检出小码；")
    print("      这是嵌套标记的检测器行为，不代表打印错误。飞行中远距只用大码、")
    print("      近距只用小码，务必在 5 m / 3 m / 1 m 实拍复核切换点。")
    print("尺寸: 大码黑框 %.1f mm / 白边 %.1f mm / 总 %.1f mm"
          % (BIG_FRAME, BIG_QUIET, BIG_TOTAL))
    print("      小码黑框 %.1f mm / 白边 %.1f mm / 总 %.1f mm"
          % (SMALL_FRAME, SMALL_QUIET, SMALL_TOTAL))


if __name__ == "__main__":
    main()
