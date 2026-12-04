#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成大码 ID0 + 小码 ID1 一体的 A4 拼贴打印件。

与 make_tag_print.py 的区别：采用 5x5 网格（每页 150 mm），中心页 R3C3
直接印上小码，不用再把小码单独打印、裁切、贴到大码中心。5x5 的接缝
落在 75 mm 模块边界上，比 4x4 更适合拼接。

输出：
  out/dual_pad_A4_tiles_5x5.pdf   25 页拼贴 + 1 页说明
  out/dual_pad_750mm_full.pdf     750x750 mm 整幅（写真店）
  out/preview_dual_pad.png        装配预览
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import make_tag_print as base  # noqa: E402
from reportlab.lib.pagesizes import A4  # noqa: E402
from reportlab.lib.units import mm  # noqa: E402
from reportlab.pdfgen import canvas  # noqa: E402

N = 5
TILE = base.BIG_TOTAL / N          # 150 mm
MX = (210.0 - TILE) / 2.0          # 30 mm
MY = (297.0 - TILE) / 2.0          # 73.5 mm
CENTER = N // 2                    # 2
PAGE_TOTAL = N * N                 # 25


def draw_dual_tile(c, row, col):
    c.setPageSize(A4)
    c.saveState()
    p = c.beginPath()
    p.rect(MX * mm, MY * mm, TILE * mm, TILE * mm)
    c.clipPath(p, stroke=0, fill=0)

    # 大码：全局坐标 (75,75) 是黑框左下角
    ox = MX - col * TILE + base.BIG_QUIET
    oy = MY - (N - 1 - row) * TILE + base.BIG_QUIET
    base.draw_marker(c, ox, oy, base.BIG_FRAME, base.BIG_GRID)

    # 中心页：小码直接印在大码中心，白底 + 小码
    if row == CENTER and col == CENTER:
        pad = base.SMALL_TOTAL
        px = (210.0 - pad) / 2.0
        py = (297.0 - pad) / 2.0
        c.setFillColorRGB(1, 1, 1)
        c.rect(px * mm, py * mm, pad * mm, pad * mm, stroke=0, fill=1)
        base.draw_marker(c, px + base.SMALL_QUIET, py + base.SMALL_QUIET,
                         base.SMALL_FRAME, base.SMALL_GRID)
    c.restoreState()

    base.draw_ticks(c, MX, MY, TILE, TILE)
    base.draw_ruler(c)

    n = row * N + col + 1
    center_note = " · 中心页含小码 ID1" if (row == CENTER and col == CENTER) else ""
    base.text(c, 105, 22,
              f"R{row + 1}C{col + 1} · 第 {n}/{PAGE_TOTAL} 页 · "
              f"大码 600 mm + 小码 80 mm{center_note} · 沿四角角标裁切",
              6.2, "center")

    top = f"↑ 上接 R{row}C{col + 1}" if row > 0 else "↑ 外边界"
    bottom = f"↓ 下接 R{row + 2}C{col + 1}" if row < N - 1 else "↓ 外边界"
    left = f"← 左接 R{row + 1}C{col}" if col > 0 else "← 外边界"
    right = f"右接 R{row + 1}C{col + 2} →" if col < N - 1 else "外边界 →"
    base.text(c, 105, 228, top, 5.6, "center", (0.55, 0.55, 0.55))
    base.text(c, 105, 69, bottom, 5.6, "center", (0.55, 0.55, 0.55))
    c.saveState()
    c.translate((MX - 3.5) * mm, 148.5 * mm)
    c.rotate(90)
    base.text(c, 0, 0, left, 5.6, "center", (0.55, 0.55, 0.55))
    c.restoreState()
    c.saveState()
    c.translate((MX + TILE + 3.5) * mm, 148.5 * mm)
    c.rotate(90)
    base.text(c, 0, 0, right, 5.6, "center", (0.55, 0.55, 0.55))
    c.restoreState()
    c.showPage()


def draw_dual_cover(c):
    c.setPageSize(A4)
    base.text(c, 105, 276, "AprilTag 双码一体 A4 拼贴打印件（1:1 矢量）",
              14, "center", (0.12, 0.12, 0.12))
    base.text(c, 105, 267,
              "大码 ID0 600 mm + 小码 ID1 80 mm，5×5 = 25 页，每页 150 mm",
              8.5, "center", (0.35, 0.35, 0.35))

    lines = [
        ("尺寸", "大码黑框 600 mm、白边 75 mm；小码黑框 80 mm、白边 24 mm；总 750×750 mm。"),
        ("网格", "5×5，每页 150×150 mm；接缝落在 75 mm 模块边界上，裁剪对位更容易。"),
        ("中心页", "R3C3（第 13 页）已印小码 ID1，直接拼，不用再单独贴小码。"),
        ("打印", "A4 / 缩放 100%（实际大小）/ 关闭“适合页面”/ 黑白高质量 / 哑光纸 120 g 以上 / 不省墨。"),
        ("校验", "每页顶部 100 mm 尺实测应为 100.0 mm；偏差 >0.2 mm 先调打印缩放，再量黑框四边。"),
        ("拼接", "顺序 R1C1→R1C5→R2C1→…→R5C5；沿四角角标裁切，贴 5 mm PVC/雪弗板，接缝错位 <0.5 mm。"),
        ("回填", "卡尺实测黑框边长（不含白边）后，写入 UAV_TAG_BIG_SIZE / UAV_TAG_SMALL_SIZE。"),
        ("注意", "纸面必须平整、无翘边、无亮膜；喷墨打印若黑框变胖，按实测值修正，不要用标称值。"),
        ("复核", "150/600 mm 接缝在黑框/数据分界；拼完先在 5 m 复核大码，不稳定就改用整幅输出。"),
        ("页码", f"第 1–{PAGE_TOTAL} 页拼贴，第 {PAGE_TOTAL + 1} 页本说明（不参与拼接）。"),
    ]
    y = 246
    for key, val in lines:
        if key:
            base.text(c, 22, y, key, 8, "left", (0.10, 0.10, 0.10))
        base.text(c, 42, y, val, 7.2, "left", (0.30, 0.30, 0.30))
        y -= 8.2

    base.text(c, 105, 148, "拼接顺序（俯视，R=行 C=列；13 为中心页）",
              8, "center", (0.10, 0.10, 0.10))
    cell = 13.0
    x0, y0 = 105 - 2.5 * cell, 132
    c.setStrokeColorRGB(0.55, 0.55, 0.55)
    c.setLineWidth(0.25)
    for r in range(N):
        for col in range(N):
            x1 = x0 + col * cell
            y1 = y0 - r * cell
            c.rect(x1 * mm, (y1 - cell) * mm, cell * mm, cell * mm,
                   stroke=1, fill=0)
            n = r * N + col + 1
            base.text(c, x1 + cell / 2, y1 - cell / 2 - 2.2,
                      str(n), 7, "center", (0.10, 0.10, 0.10))
    # 中心页加粗标出
    cx = x0 + CENTER * cell
    cy = y0 - CENTER * cell
    c.setStrokeColorRGB(0.10, 0.10, 0.10)
    c.setLineWidth(0.9)
    c.rect(cx * mm, (cy - cell) * mm, cell * mm, cell * mm, stroke=1, fill=0)
    base.text(c, 105, 55, "说明页 · 不参与拼接", 7, "center",
              (0.55, 0.55, 0.55))
    c.showPage()


def build_dual_pdf(path):
    c = canvas.Canvas(path, pagesize=A4)
    c.setTitle("AprilTag dual pad ID0 600mm + ID1 80mm, 5x5 A4 tiles")
    c.setAuthor("UAVControl tools/tag_print")
    for row in range(N):
        for col in range(N):
            draw_dual_tile(c, row, col)
    draw_dual_cover(c)
    c.save()


def build_dual_full(path):
    size = base.BIG_TOTAL
    c = canvas.Canvas(path, pagesize=(size * mm, size * mm))
    c.setTitle("AprilTag dual pad ID0 600mm + ID1 80mm, 750mm total")
    base.draw_marker(c, base.BIG_QUIET, base.BIG_QUIET,
                     base.BIG_FRAME, base.BIG_GRID)
    pad = base.SMALL_TOTAL
    px = (size - pad) / 2.0
    py = (size - pad) / 2.0
    c.setFillColorRGB(1, 1, 1)
    c.rect(px * mm, py * mm, pad * mm, pad * mm, stroke=0, fill=1)
    base.draw_marker(c, px + base.SMALL_QUIET, py + base.SMALL_QUIET,
                     base.SMALL_FRAME, base.SMALL_GRID)
    c.showPage()
    c.save()


def build_dual_preview(path):
    ppm = 2
    total = int(base.BIG_TOTAL * ppm)
    from PIL import Image, ImageDraw
    img = Image.new("L", (total, total), 255)
    base.pil_marker(img, base.BIG_QUIET, base.BIG_QUIET,
                    base.BIG_FRAME, base.BIG_GRID, ppm)
    pad = base.SMALL_TOTAL
    s = (base.BIG_TOTAL - pad) / 2.0
    ImageDraw.Draw(img).rectangle([s * ppm, s * ppm,
                                   (s + pad) * ppm, (s + pad) * ppm],
                                  fill=255)
    so = (base.BIG_TOTAL - base.SMALL_FRAME) / 2.0
    base.pil_marker(img, so, so, base.SMALL_FRAME, base.SMALL_GRID, ppm)
    img.save(path)


def main():
    pdf = os.path.join(base.OUT, "dual_pad_A4_tiles_5x5.pdf")
    build_dual_pdf(pdf)
    build_dual_full(os.path.join(base.OUT, "dual_pad_750mm_full.pdf"))
    preview = os.path.join(base.OUT, "preview_dual_pad.png")
    build_dual_preview(preview)

    print("输出目录:", base.OUT)
    print("一体 A4 拼贴 PDF:", pdf, f"({PAGE_TOTAL} 页拼贴 + 1 页说明 = {PAGE_TOTAL + 1} 页)")
    print("一体整幅 PDF:", os.path.join(base.OUT, "dual_pad_750mm_full.pdf"))
    print("一体预览:", preview)
    print("中心页: R3C3（第 13 页）已含小码 ID1；其余页只有大码。")
    print("尺寸: 大码黑框 %.1f mm / 白边 %.1f mm；小码黑框 %.1f mm / 白边 %.1f mm"
          % (base.BIG_FRAME, base.BIG_QUIET, base.SMALL_FRAME, base.SMALL_QUIET))
    print("注意：两者同时足够大时 OpenCV 可能只检出小码；这是嵌套标记行为，")
    print("      飞行中远距用大码、近距用小码，务必在 5/3/1/0.8/0.6 m 实拍复核。")


if __name__ == "__main__":
    main()
