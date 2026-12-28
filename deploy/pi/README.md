# 树莓派运行配置快照

本目录是 `192.168.1.20`（raspberrypi）上**实际生效**的配置备份，用于换卡/重装/故障恢复。

- 快照时间：2026-12-23（在 2026-12-16 快照基础上更新：`srt-relay.service` 升级为可经
  `/etc/default/srt-relay` 配置的版本并新增该环境变量模板，补录两个 systemd drop-in；
  此前 2026-12-08/12-16 已按实机校正 `/etc/default/vision` 的
  `UAV_CTRL_ALLOW`、`UAV_REPROJ_MAX=3.0`、`UAV_A_BITRATE=512000` 等现场值）
- 设备：Raspberry Pi 4B，Debian 13，用户 `zf`
- 性质：**只做备份，不参与自动部署**。`tools/pi-deploy.sh` 不会读取本目录。
- 上线前设备侧备份：`/home/zf/uavcontrol/backup/pre-go-live-20261216/`
  （含本快照同类配置、`pi/` 代码与 `vision_service.log`，用于快速回滚）

## 文件清单

| 本仓库路径 | 设备上的原始路径 | SHA-256 |
|---|---|---|
| `etc/default/vision` | `/etc/default/vision` | `777cdcef043aaa2de3cdc9621f2eb5d7fe1acda395e5809fafdf05994c50f4ec` |
| `etc/default/srt-relay` | `/etc/default/srt-relay` | `be07a9fd4225c34a02414df5acacbeb226638b95f2cc9905161c6795a07e500b` |
| `etc/systemd/system/srt-relay.service` | `/etc/systemd/system/srt-relay.service` | `c754122f6bd2a319e1ef036449f5fb5c9644c1eb5ed05d79cb834a45f31e1d02` |
| `etc/systemd/system/mediamtx.service` | `/etc/systemd/system/mediamtx.service` | `57ce60efd3a2a011745a95ed22e9c34799c0afac39ec04dc754cd56f1402804a` |
| `etc/systemd/system/mavlink-router.service` | `/etc/systemd/system/mavlink-router.service` | `82b163dedb987204848b845d7ce61ebf8ada7d28fb30fc0dc4dc820334dc7553` |
| `etc/systemd/system/vision.service.d/network-online.conf` | `/etc/systemd/system/vision.service.d/network-online.conf` | `80162e43e910e18038627941792bb266cebcf28178d5057eef0b2ad5d6f7cd72` |
| `etc/systemd/system/mavlink-router.service.d/override.conf` | `/etc/systemd/system/mavlink-router.service.d/override.conf` | `2796d4e994088731c1a63adc84baa150a8fb1648bef01b6bef87209ba16fafae` |
| `etc/mavlink-router/main.conf` | `/etc/mavlink-router/main.conf` | `faaaf36a69b849cd7e08a5ad50958fbc5a209766c86f623ae00307423c4ddff8` |
| `home/zf/mediamtx.yml` | `/home/zf/mediamtx.yml` | `d40d5f2acdef6ba9f3286f9280060e800b80e272e3e5b13a9f8b33a989e46376` |

`vision.service` 不在此列，它的权威副本是 `pi/vision.service`，已与设备一致。
`logrotate` 的权威副本是 `tools/logrotate-vision.conf`（安装到 `/etc/logrotate.d/vision`，参考本文件末尾恢复方式）。

## 恢复方式

```bash
# 1. 配置与单元
sudo install -m 644 deploy/pi/etc/default/vision /etc/default/vision
sudo install -m 644 deploy/pi/etc/default/srt-relay /etc/default/srt-relay
sudo install -m 644 deploy/pi/etc/systemd/system/*.service /etc/systemd/system/
sudo install -D -m 644 deploy/pi/etc/systemd/system/vision.service.d/network-online.conf \
  /etc/systemd/system/vision.service.d/network-online.conf
sudo install -D -m 644 deploy/pi/etc/systemd/system/mavlink-router.service.d/override.conf \
  /etc/systemd/system/mavlink-router.service.d/override.conf
sudo install -m 644 deploy/pi/etc/mavlink-router/main.conf /etc/mavlink-router/main.conf
install -m 644 deploy/pi/home/zf/mediamtx.yml /home/zf/mediamtx.yml
sudo install -m 644 tools/logrotate-vision.conf /etc/logrotate.d/vision

# 2. 重载并重启
sudo logrotate -d /etc/logrotate.d/vision   # dry-run 校验
sudo systemctl daemon-reload
sudo systemctl restart vision srt-relay mediamtx mavlink-router
```

## 注意

- 2026-12-24：`gcs-radio` 出口由广播 `192.168.1.255:14550` 改为固定单播 `192.168.1.100:14550`（地面站固定 IP）。
  广播在当前地面站环境实测多次收不到；改固定单播后 router 无需学习对端/唤醒即可持续推送，树莓派重启后自动恢复遥测。
  若地面站 IP 变更，需同步修改该项（见 `docs/链路基线-20261207.md` T-05）。
- `/etc/default/vision` 含现场标定值（码板尺寸、相机偏移、网卡、白名单）。恢复会覆盖现有值，操作前先备份。
- 本目录的 `vision` 是**配置**，不是代码；代码在 `pi/vision_service.py`。
- 单元文件改动后必须 `daemon-reload`，否则仍按内存里的旧单元运行。
- 校验一致性：

```bash
sha256sum /etc/default/vision /etc/default/srt-relay \
          /etc/systemd/system/srt-relay.service \
          /etc/systemd/system/mediamtx.service \
          /etc/systemd/system/mavlink-router.service \
          /etc/systemd/system/vision.service.d/network-online.conf \
          /etc/systemd/system/mavlink-router.service.d/override.conf \
          /etc/mavlink-router/main.conf /home/zf/mediamtx.yml \
          /etc/logrotate.d/vision
```
