# 视觉识别：标定与诊断脚本快照

从 `192.168.1.20` 备份的视觉识别配套资产，用于重装或换卡后恢复识别精度。

- 快照时间：2026-12-08
- 性质：**只做备份，不参与部署**。识别主代码在 `pi/vision_service.py` 与 `pi/vision_cameras.py`。
- 路径对应：本目录内容恢复后应位于设备 `~/vision/`

## 文件清单

| 本仓库路径 | 设备原始路径 | 说明 | SHA-256 前缀 |
|---|---|---|---|
| `calib.yaml` | `~/vision/calib.yaml` | **当前生效标定**（2304 基准 + 畸变） | `6534e0fa` |
| `calib_720p.yaml` | `~/vision/calib_720p.yaml` | 720p 标定 | `3a4b4fde` |
| `scripts/02b_calibrate.py` | `~/vision/scripts/` | 当前标定主脚本 | `a002480e` |
| `scripts/02c_calibrate_refine.py` | 同上 | 标定精化 | `e641788a` |
| `scripts/01b_calib_auto.py` | 同上 | 自动标定 | `39d1d6bc` |
| `scripts/calib_preview_capture.py` | 同上 | 标定预览采集 | `ae4af781` |
| `scripts/live_detect*.py`（5 个） | 同上 | 实时检测与耗时诊断 | — |
| `scripts/live_ab_compare.py` | 同上 | A/B 画面对比 | `a200992d` |
| `scripts/test_tag_detect.py` | 同上 | 单帧检测自检 | `dda46df2` |
| `results/live_detect.log` | `~/vision/results/` | 检测诊断结果 | — |

## 标定原图（不入 git）

`calib_imgs/` 共 69 MB，压缩后仍 69 MB，超出仓库与飞书单文件限制，因此**只保留在树莓派**：

```text
设备路径：/home/zf/vision/calib_imgs-20261208.tar.gz
大小    ：69 MB
SHA-256 ：695159c301189ff1dff08f551d8e6f2b1076d1a68b6ea54164eb12fec22fcc33
```

恢复：

```bash
cd ~/vision && tar xzf calib_imgs-20261208.tar.gz
```

需要异地备份时，拷这个文件即可；不要解压进仓库。

## 恢复方式

```bash
mkdir -p ~/vision/scripts ~/vision/results
cp deploy/pi/vision/calib.yaml deploy/pi/vision/calib_720p.yaml ~/vision/
cp deploy/pi/vision/scripts/*.py ~/vision/scripts/
cp deploy/pi/vision/results/* ~/vision/results/
sudo systemctl restart vision
```

## 注意

- 标定文件与 `/etc/default/vision` 里的码板尺寸必须匹配：换了码板边长就要重新标定，否则距离会系统性偏大或偏小。
- `calib.yaml` 是 2304 基准，程序会再乘 `640/2304` 和 `1.421` 裁剪系数；**不要直接写 640 尺寸的内参**。
- 仿真用的标定不要拷到树莓派，反之亦然；仿真标定由 `sim/gen_sim_calib.py` 生成。
- 校验：

```bash
sha256sum ~/vision/calib.yaml ~/vision/calib_720p.yaml
```
