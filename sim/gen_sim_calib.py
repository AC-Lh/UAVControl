#!/usr/bin/env python3
"""生成仿真用的 calib.yaml，与树莓派实标对齐。

树莓派实标（deploy/pi/vision/calib.yaml，2304x1296 基准）：
  fx=1757.1944 fy=1753.2830 cx=1140.3583 cy=655.5652
  dist=[-0.005002, 0.425496, 0.003223, -0.002613, -0.971827]
生产端固定按 2304 宽标定读取，再做两步缩放：
  K640 = K_calib * (640/2304)
  fx/fy *= 1.421          （1536x864 中心裁剪的等效焦距修正）
因此要让仿真 K640 与真机一致（fx≈693.6、fy≈692.1），
calib 文件里的 fx/fy 就写实标的 1757.19/1753.28。

Gazebo 相机没有镜头畸变，所以仿真 calib 的 dist 必须置零；
把真机 dist 直接抄进来会让生产端去“纠正”一张无畸变图，反而产生偏差。
主点用图像中心 (1152, 648)：Gazebo 图像中心是 (320,180)；
真机主点 (1140.36, 655.57) 偏约 3 px，仿真暂不建模。

用法：
  python3 sim/gen_sim_calib.py                  # 写入 ~/vision/calib.yaml
  python3 sim/gen_sim_calib.py --dry-run        # 只打印，不落盘
  python3 sim/gen_sim_calib.py --hfov 0.8643 --output /tmp/calib.yaml
"""
import argparse
import math
import os

# 与 pi/vision_service.py 保持一致的常量（改那边必须同步这里）
OUT_W, OUT_H = 640, 360
SCALE_K = 640.0 / 2304.0
FX_CORRECT = 1.421

TEMPLATE = """%YAML:1.0
K: !!opencv-matrix
   rows: 3
   cols: 3
   dt: d
   data: [ {fx:.4f}, 0., {cx:.4f}, 0., {fy:.4f}, {cy:.4f}, 0., 0., 1. ]
dist: !!opencv-matrix
   rows: 1
   cols: 5
   dt: d
   data: [ 0., 0., 0., 0., 0. ]
"""


# 树莓派实标（2304x1296 基准）。cx/cy 用仿真图像中心；真机主点偏约 3 px，
# 当前不建模，避免 Gazebo 居中图与 calib 主点不一致引入额外偏差。
REAL_K2304 = {
    "fx": 1757.1943962670111,
    "fy": 1753.2830182104867,
    "cx": 1152.0,
    "cy": 648.0,
}


def build(hfov=None):
    """返回 (calib 内参, 生产端最终生效的 K640)。

    默认直接用树莓派实标 fx/fy；传 hfov 时按目标视场角反推。
    """
    if hfov is None:
        fx_calib = REAL_K2304["fx"]
        fy_calib = REAL_K2304["fy"]
    else:
        fx = (OUT_W / 2.0) / math.tan(hfov / 2.0)
        fx_calib = fx / SCALE_K / FX_CORRECT
        fy_calib = fx_calib

    cx_calib = REAL_K2304["cx"]
    cy_calib = REAL_K2304["cy"]

    # 生产端实际算出来的值，用于和启动日志 [calib] K640 fx=... 对照
    eff = {
        "fx": fx_calib * SCALE_K * FX_CORRECT,
        "fy": fy_calib * SCALE_K * FX_CORRECT,
        "cx": cx_calib * SCALE_K,
        "cy": cy_calib * SCALE_K,
    }
    return {
        "fx": fx_calib, "fy": fy_calib,
        "cx": cx_calib, "cy": cy_calib,
    }, eff


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--hfov", type=float, default=None,
                    help="可选：按水平视场角反推 fx；默认用树莓派实标 "
                         "fx=1757.19/fy=1753.28（K640 fx≈693.6/fy≈692.1）")
    ap.add_argument("--output", default=os.path.expanduser("~/vision/calib.yaml"),
                    help="输出路径，默认 ~/vision/calib.yaml")
    ap.add_argument("--dry-run", action="store_true", help="只打印，不写文件")
    args = ap.parse_args()

    if args.hfov is not None and (args.hfov <= 0 or args.hfov >= math.pi):
        raise SystemExit("--hfov 必须在 (0, pi) 之间")

    calib, eff = build(args.hfov)
    body = TEMPLATE.format(**calib)

    print("[sim-calib] 目标输出 %dx%d，%s"
          % (OUT_W, OUT_H,
             "树莓派实标 K2304" if args.hfov is None
             else "HFOV %.4f rad" % args.hfov))
    print("[sim-calib] calib 文件内参（2304 基准）："
          "fx=%.2f fy=%.2f cx=%.2f cy=%.2f，dist=0（Gazebo 无畸变）"
          % (calib["fx"], calib["fy"], calib["cx"], calib["cy"]))
    print("[sim-calib] 生产端生效值（应与启动日志 K640 一致）："
          "fx=%.1f fy=%.1f cx=%.1f cy=%.1f"
          % (eff["fx"], eff["fy"], eff["cx"], eff["cy"]))

    if args.dry_run:
        print("[sim-calib] dry-run，不写文件")
        return

    out = os.path.expanduser(args.output)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write(body)
    print("[sim-calib] 已写入 %s" % out)
    print("[sim-calib] 校验：启动日志应出现 "
          "[calib] K640 fx=%.1f fy=%.1f" % (eff["fx"], eff["fy"]))


if __name__ == "__main__":
    main()
