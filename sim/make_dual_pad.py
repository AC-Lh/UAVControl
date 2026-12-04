#!/usr/bin/env python3
"""生成机槽双尺度标记模型（方案 v1.1 第 4 节，仿真侧）。

布局：2.5 m 台面纹理内，大码（ID 0，本体 1.6 m）居中；小码（ID 1，
本体 0.20 m）放在大码下侧白边带内（距台面中心 0.9 m），不遮挡大码——
直接叠在中心会污染大码的数据位，导致高空也检测不到。

运行：python3 make_dual_pad.py   （需要写 /usr/local/share/ardupilot_gazebo）
之后用 gz service 动态替换实体，见 sim/README 或会话记录。
"""
import os
import shutil

import cv2
import numpy as np

SRC = "/usr/local/share/ardupilot_gazebo/models/landing_pad"
DST = "/usr/local/share/ardupilot_gazebo/models/landing_pad_dual"
TEXTURE = "tag_dual.png"

PAD_PX = 1000          # 台面 2.5 m 对应 1000 px
PAD_M = 2.5
BIG_M = 1.6            # 大码本体边长
SMALL_M = 0.12         # 小码本体边长；贴槽中心——低空视野半宽只有 ~0.25 m，
                       # 偏心的小码在 <1.2 m 必然出画（1.0 m 偏移实测失败）
SMALL_OFFSET_M = 0.0   # 小码中心与台面中心重合；遮挡大码面积仅
                       # (0.12/1.6)^2≈0.6%，靠 36h11 的汉明纠错大码仍可解码


def m2px(m):
    return int(round(m / PAD_M * PAD_PX))


def main():
    os.makedirs(os.path.join(DST, "materials", "textures"), exist_ok=True)

    # model.config 原样复制；model.sdf 换纹理路径
    shutil.copy(os.path.join(SRC, "model.config"),
                os.path.join(DST, "model.config"))
    with open(os.path.join(SRC, "model.sdf"), encoding="utf-8") as f:
        sdf = f.read()
    sdf = sdf.replace("model://landing_pad/materials/textures/tag.png",
                      "model://landing_pad_dual/materials/textures/" + TEXTURE)
    with open(os.path.join(DST, "model.sdf"), "w", encoding="utf-8") as f:
        f.write(sdf)

    d = cv2.aruco.Dictionary_get(cv2.aruco.DICT_APRILTAG_36h11)
    img = np.full((PAD_PX, PAD_PX), 255, np.uint8)

    # drawMarker 的 size = 黑框外沿像素（白边不计入尺寸），所以直接用
    # "米 → 像素"换算；同时取 8 的倍数保证模块宽度整除（107 px 实测检不出）
    big_px = max(8, int(round(m2px(BIG_M) / 8.0)) * 8)
    big = cv2.aruco.drawMarker(d, 0, big_px, 1)
    o = (PAD_PX - big_px) // 2
    img[o:o + big_px, o:o + big_px] = np.minimum(
        img[o:o + big_px, o:o + big_px], big)

    small_px = max(8, int(round(m2px(SMALL_M) / 8.0)) * 8)
    small = cv2.aruco.drawMarker(d, 1, small_px, 1)
    cy = PAD_PX // 2 + m2px(SMALL_OFFSET_M)
    cx = PAD_PX // 2
    # 小码必须自带白色 quiet zone：直接压在中心会被大码黑区污染，
    # 实测 0.12 m 小码紧贴大码数据区时完全检不出。先垫 1.6 倍白底。
    pad = int(round(small_px * 1.6))
    py0, px0 = cy - pad // 2, cx - pad // 2
    img[py0:py0 + pad, px0:px0 + pad] = 255
    y0, x0 = cy - small_px // 2, cx - small_px // 2
    img[y0:y0 + small_px, x0:x0 + small_px] = np.minimum(
        img[y0:y0 + small_px, x0:x0 + small_px], small)

    path = os.path.join(DST, "materials", "textures", TEXTURE)
    cv2.imwrite(path, img)

    # 自检：整图能同时检出两个 ID
    p = cv2.aruco.DetectorParameters_create()
    _, ids, _ = cv2.aruco.detectMarkers(img, d, parameters=p)
    print("texture", path, img.shape)
    print("detected ids", None if ids is None else sorted(ids.flatten().tolist()))


if __name__ == "__main__":
    main()
