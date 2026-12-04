# 变更记录

> 口径：每批优化完成后在此追加一节，注明**现场部署注意**；版本号用日期（`YYYY.MM.DD`），
> 避免与飞控固件/电台固件版本混淆。详细方案见 `docs/` 对应文档。

## 2026.12.03

### 地面站（PlanMap）

- 交互 P0/P1 批次：图传失败分类与诊断、触摸档危险动作长按、安全中止常显、告警文案模板。
- 快捷键补齐：`Ctrl+1/2` 切 A/B、`Ctrl+R` 录像、`Ctrl+M` 消息中心、`Ctrl+K` 命令面板。
- 视频叠层 chip 悬停统一、预设弹层键盘导航与触摸 44px 行高、预设 MRU 置顶。
- 设置页：分类搜索、自动保存提示、低光模式、告警阈值（下降率/低空高度/Home 距离）。
- 曲线序列组支持“恢复默认”；地图右键菜单（指点/测距/加航点）。
- 顶栏新增“就绪”聚合 chip（数传/图传/视觉/预检必需项）。
- 全屏安全条新增第二行四态聚合（电/GPS/链路/视觉，只读 + 色点/文字双编码）；
  GPS 标签与配色收敛到 `Theme.gpsFixLabel/gpsFixColor`（顶栏徽章同源）。
- 布局密度三档（紧凑/标准/舒适）：只作用于右栏三行区间距与航点表行高
  （`Theme.densityGap`，触摸档 44px 不缩放），设置页「通用 → 外观」持久化。
- 地图右键补齐：设为 Home（`MAV_CMD_DO_SET_HOME`，仅未解锁 + GPS 有效，
  走控制确认链路）、复制坐标（WGS84 6 位小数写剪贴板）。
- 航点多选批量编辑：表内 Ctrl/Shift 多选，批量改高/删除、航线反向/闭合；
  一次批量 = 一步撤销，≥2 点时单点属性区让位；`tst_flightcontrol` 新增 setHome 用例。
- 曲线序列色板 `Theme.seriesPalette`（6 色随主题）；默认曲线改用 series0–5。
- 设置页场景预设（巡检/测绘/演示）：只写既有设置键（底图/A-B 图传/曲线窗/主题字号）。
- “本次飞行”分段：解锁→上锁为会话边界，消息中心、录像列表、曲线页可只看本架次；
  录像条目新增 `modifiedMs`（epoch 毫秒）。
- 会话恢复卡：启动检测到未上传草稿时提示恢复/忽略（不自动恢复，切机拒绝）。
- 录像删除可撤销：文件移入 `.trash/`（7 天保留，惰性清理），设置页一键移回。
- 一键诊断包：关于页/命令面板导出脱敏 JSON（状态 + 最近消息；不含地址/坐标/图像）。
- 空态/错误语气补齐：命令面板、航线文件、参数过滤、消息中心、设置搜索无结果
  统一为“说明 + 下一步”（设置搜索无匹配即时提示）。
- PlanMap 侧 B 路 `/watch` 心跳：仅播放 B 角色预设时每 2s 打点（Pi
  `UAV_B_ON_DEMAND=1` 时生效；默认关闭，无行为变化）。
- 冒烟修复：`main.qml` 压平行语法错误；`ConnectionCenter`/`OnboardingWizard`
  Popup 隐式高度绑定环；`sideCardGrid.cardW` 改由窗口宽度推导；预设弹层
  `Keys` 迁到内容列（Popup 不是 Item）。
- 参数写入软校验：类型取值域（UINT8/INT8/…）+ 电压/电流/角度/百分比名称规则，
  越界只染色提示不阻断（飞控仍是权威）；参数页显示最近 3 条写入/恢复回执。
- 关键读数变化闪：电池跨档、GPS 星数 ±4、RTT/延迟 ×3 且超阈值时背景单次
  120ms 淡出（减少动效档只落静态色，不循环）。
- 声音提示（默认仅致命）：设置页三档（关闭/仅致命/全部）+ 试听；同一告警
  30s 内最多响一次；系统提示音走 Win32 `MessageBeep`，不引入 QtMultimedia。
- 曲线缩放/平移：滚轮以光标为锚点放大（×1–20）、放大后左键拖动平移、
  双击复位；绘制/事件线/悬停参考线共用同一可见窗口映射；未放大时左键
  放行给外层滚动。
- 三主题对比度走查清单落在台账 §5.1（新增语义色必须补算三主题对比度）。
- 契约测试同步：`tst_mapqml` 新增对应断言。

### 树莓派（pi/vision_service.py）

- 推流默认值收口：`UAV_A_BITRATE=1000000`、`UAV_A_FPS=25`、`UAV_B_FPS=15`、
  `UAV_JPEG_QUALITY=70`、`UAV_OBSERVE_JPEG_FPS=5`。
- 动态检测档：无 tag 20 Hz / 有 tag 30 Hz，>75 °C 降档且末端禁止降档。
- 路 B 按需发送 `/watch`（`UAV_B_ON_DEMAND=0` 默认保持现状）；`/profile` 资源档端点。
- 空中重启保护（armed 标记 + `Restart=on-failure`）、发送线程 5 s 重试、
  编码器 30 s 重试与降级、控制通道 IP/token 鉴权、RC 接管检测、日志 monotonic 时基。
- 新增 `tests/test_vision_service.py`（15 项）与 `tools/pi-time-sync.sh`。
- `vision.service` 增加 `network-online` 与 `EnvironmentFile=-/etc/default/vision`；
  `requirements.txt` 增加 `pymavlink`。

### 结构重构（行为不变）

- `VehicleState::handleMessage` 487→29 行分派 + 19 个 handler。
- `RtspClient`/`SrtReceiver`/`VideoController`/`MissionFile`/`FramelessHelper`/
  `TileDownloader`/`RcInput` 拆分；新增 `mavlinkmsgutils.h` 去重。
- 链路页卡片外壳与统计行组件化：新增 `components/StatCard.qml`/`StatRow.qml`
  （qmldir/qrc 已登记），`LinkPanel.qml` 740→505 行；视觉与读数绑定不变。
- 全量测试 350 passed / 0 failed；release 构建通过。

### 部署注意（Pi）

1. 先同步仓库到 Pi，再执行 `sudo cp pi/vision.service /etc/systemd/system/ && sudo systemctl daemon-reload`。
2. 首次生成参数模板：`bash tools/pi-deploy.sh --install-defaults`（已存在则不覆盖现场标定）。
3. 安装日志轮转：`bash tools/pi-deploy.sh --install-logrotate`。
4. 回滚：`UAV_A_FPS=51`、`UAV_A_BITRATE=1500000`、`UAV_B_FPS=25`、`UAV_JPEG_QUALITY=75`，
   然后重启服务。
