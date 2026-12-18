# 树莓派运行配置快照

本目录是 `192.168.1.20`（raspberrypi）上**实际生效**的配置备份，用于换卡/重装/故障恢复。

- 快照时间：2026-12-16（此前 2026-12-08；已按实机重新采集并校正
  `/etc/default/vision` 的 `UAV_CTRL_ALLOW`、`UAV_REPROJ_MAX=3.0`、`UAV_A_BITRATE=512000` 等现场值）
- 设备：Raspberry Pi 4B，Debian 13，用户 `zf`
- 性质：**只做备份，不参与自动部署**。`tools/pi-deploy.sh` 不会读取本目录。
- 上线前设备侧备份：`/home/zf/uavcontrol/backup/pre-go-live-20261216/`
  （含本快照同类配置、`pi/` 代码与 `vision_service.log`，用于快速回滚）

## 文件清单

| 本仓库路径 | 设备上的原始路径 | SHA-256 |
|---|---|---|
| `etc/default/vision` | `/etc/default/vision` | `777cdcef043aaa2de3cdc9621f2eb5d7fe1acda395e5809fafdf05994c50f4ec` |
| `etc/systemd/system/srt-relay.service` | `/etc/systemd/system/srt-relay.service` | `284ac7e2351470485177e9630c7d00b9f8f11f83693635dcd8745be512b24908` |
| `etc/systemd/system/mediamtx.service` | `/etc/systemd/system/mediamtx.service` | `57ce60efd3a2a011745a95ed22e9c34799c0afac39ec04dc754cd56f1402804a` |
| `etc/systemd/system/mavlink-router.service` | `/etc/systemd/system/mavlink-router.service` | `82b163dedb987204848b845d7ce61ebf8ada7d28fb30fc0dc4dc820334dc7553` |
| `etc/mavlink-router/main.conf` | `/etc/mavlink-router/main.conf` | `22ee2ea3c660caaca96ac152790af1c91dfc3eb4de8e5b9b53e36e2202c1bb13` |
| `home/zf/mediamtx.yml` | `/home/zf/mediamtx.yml` | `4c663835344be785f9816cae8239073ec1616e17231e1aa89c2155a79c4ae054` |

`vision.service` 不在此列，它的权威副本是 `pi/vision.service`，已与设备一致。

## 恢复方式

```bash
# 1. 配置与单元
sudo install -m 644 deploy/pi/etc/default/vision /etc/default/vision
sudo install -m 644 deploy/pi/etc/systemd/system/*.service /etc/systemd/system/
sudo install -m 644 deploy/pi/etc/mavlink-router/main.conf /etc/mavlink-router/main.conf
install -m 644 deploy/pi/home/zf/mediamtx.yml /home/zf/mediamtx.yml

# 2. 重载并重启
sudo systemctl daemon-reload
sudo systemctl restart vision srt-relay mediamtx mavlink-router
```

## 注意

- `/etc/default/vision` 含现场标定值（码板尺寸、相机偏移、网卡、白名单）。恢复会覆盖现有值，操作前先备份。
- 本目录的 `vision` 是**配置**，不是代码；代码在 `pi/vision_service.py`。
- 单元文件改动后必须 `daemon-reload`，否则仍按内存里的旧单元运行。
- 校验一致性：

```bash
sha256sum /etc/default/vision /etc/systemd/system/srt-relay.service \
          /etc/systemd/system/mediamtx.service \
          /etc/systemd/system/mavlink-router.service \
          /etc/mavlink-router/main.conf /home/zf/mediamtx.yml
```
