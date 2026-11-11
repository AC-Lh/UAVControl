# PlanMap 可视化功能说明与使用指南

> 适用版本：2026-10-11 可视化完善批之后。
> 读者：操作员（使用视角）与后续维护者（扩展视角）。
> 关联文档：`docs/visualization-roadmap.md`（S1-S4/M1-M5 历史方案）、根 `README.md`（构建与部署）。

---

## 0. 重要声明：运行形态与"浏览器兼容性"

PlanMap 是 **Qt 5.12 / QML 桌面应用**，不是 Web 应用。不存在也不需要
Chrome / Firefox / Edge 浏览器兼容性——该需求项对本项目**不适用**。
等价的兼容性承诺与验证手段是：

| 维度 | 承诺 | 验证 |
|---|---|---|
| 桌面分辨率 | 1024×640 至 2200×1300（2K/4K 比例式窗口上限）可用、无重叠溢出 | 启动自检 + 契约测试 + 手动核对 |
| DPI 缩放 | AA_EnableHighDpiScaling + uiScale 自动分档（1.0/1.2/1.4） | 同上 |
| 触摸屏 | touchMode 自动/`-touch` 强制，可点击元素热区 ≥44px | 契约测试断言 |
| 依赖插件 | QtLabsSettings 等 QML 插件由 windeployqt 自动部署 | deploy.ps1 启动自检 |

如需 Web 端展示（远程监控大屏），属于新项目形态，复用本项目的
数据协议（MAVLink）另行实现，不复用 QML 代码。

---

## 1. 可视化架构（数据维度 → 展示组件矩阵）

所有可视化数据都有唯一 C++ 源头（VehicleState / MavlinkLink / 控制类），
QML 只做呈现，禁止在 UI 层发明派生数据（地面站估算除外，且必须显式标注）。

| 数据维度 | C++ 来源（Q_PROPERTY） | 展示组件 | 所在位置 |
|---|---|---|---|
| 姿态 roll/pitch/yaw | `attitudeValid` 门控 | DronePFD 内建姿态区（旧 AttitudeIndicator 已于 2026-11-06 删除） | 右栏仪表簇 |
| 航向 | `navigationValid` 门控 | CompassGauge（高度由 DronePFD 高度带承载） | 右栏仪表簇 |
| 位置/轨迹 | lat/lon/flightTrail | 地图标记 + 橙色轨迹线 + 蓝色航线 | 地图 |
| 高度/地速/升降/电压/剩余/RSSI 趋势 | UI 层 2Hz 采样缓冲（1800 点 = 15 分钟） | TelemetryChart（Canvas 双轴折线） | 曲线页、看板缩略 |
| 传感器健康四态 | sensorHealth（SYS_STATUS） | PieChart 占比 + 详情列表 | 看板、详情 |
| 电池组（多电池） | batteries（BATTERY_STATUS）+ SYS_STATUS 聚合回退 | BarChart 对比 + BatteryBadge | 看板、状态栏、详情 |
| EKF 融合状态 | ekfStatusFlags（9 位） | HealthMatrix 三态矩阵 | 看板、详情 |
| GPS 质量 | gpsFixType/satellitesVisible/hdop | GpsStatusBadge | 顶部状态栏 |
| 链路质量 | radioRssi/remRssi + packets 计数 | linkChart 折线 + 诊断日志 | 曲线页 |
| 告警 | alarmModel（瞬时）+ alarmHistoryModel（50 条 diff） | 告警条 + 弹窗时间线 + 看板摘要 | 全局、看板 |
| 任务进度 | missionCurrentValid/currentWaypoint/total | 航点高亮 + 进度条 + ETA | 航线页 |

**页签结构**（右栏 StackLayout，子项顺序必须与 TabButton 一致）：
详情 / 曲线 / 机队 / 航线 / 控制 / 参数 / **看板**。

---

## 2. 图表组件清单与 API

全部图表为 Canvas 自绘（Qt Charts 在 5.12 属可选安装且 QML 版重绘开销高），
共用 Theme 设计令牌，空态一律显式（不把缺失画成 0）。

### 2.1 TelemetryChart（趋势折线，双轴）
- `samples`: 点数组；`fields`: `{key, name, color, unit, axis}`（axis="l"/"r"）
- 内置：悬停参考线+浮签、图例色块开关、null 断线、**min/max 降采样**
- 降采样说明：点数超过绘图区像素时按桶聚合取 [min,max]——**保极值不削尖峰**
  （等距抽样会抹平电池突降/RSSI 毛刺这类告警形状）；悬停与图例读数走原始数据。

### 2.2 PieChart（环形占比，新）
- `segments`: `[{label, value, color}]`；value≤0 或非有限不参与占比
- `centerTitle/centerSubtitle`: 环心默认文字
- 悬停钻取：命中段加粗、其余压暗，环心显示该段 label/占比/值
- 空态：虚线环 + "无占比数据"（valid=false 显示"无数据"）

### 2.3 BarChart（对比柱状，新）
- `series`: `[{label, value, display, color, valid}]`；display 为柱顶文字（调用方格式化）
- `maxValue`: 固定满刻度（如百分比 100）；≤0 时按数据取 1.2×max
- 缺失槽位：虚线空槽 + "—"（槽位存在本身是信息，不画 0 高度假柱）
- 悬停：柱高亮 + 顶部浮签完整明细

### 2.4 DashboardPage（实时状态看板，新）
聚合卡：飞行状态行（模式/解锁/链路/GPS/电池/飞行时间）· 传感器健康占比 ·
电池对比 · EKF 矩阵 · 曲线页下钻入口 · 告警摘要（当前条数
+ 时间线最近 3 条）。未连接时显示横幅且各卡空态，遥测接入自动填充。
时间维曲线只在曲线页一处（原「趋势缩略×3」与曲线页同源同形，已收敛为
「打开曲线页」跳转入口，避免同一份数据出现第二份真相）。

---

## 3. 交互能力

| 能力 | 入口 | 说明 |
|---|---|---|
| 时间范围选择 | 曲线页 1/5/15 分钟按钮 | 采样缓冲 15 分钟上限，绘制按窗切片 |
| 序列开关 | 图表图例色块点击 | 立即生效并持久化 |
| **维度筛选（轴配置）** | 曲线页"指标配置"按钮 | 每序列 左轴/右轴/关闭 三态，7 个序列全覆盖 |
| **配置记忆** | 自动 | Qt.labs.settings：时间窗 + 全部序列配置，重启恢复；坏 JSON 静默回默认 |
| **配置存档/分享** | 曲线页"配置存档"按钮 | 命名保存 → 文档/PlanMap/*.json；分享=发文件，导入=弹窗按名选择，可删除 |
| 悬停详情 | 全部图表 | 折线：参考线+浮签；饼图：环心钻取；柱状图：柱浮签 |
| 曲线数据导出 | 曲线页"导出 CSV" | RFC4180，无效样本落空字段（断线语义） |

**数据下钻路径**：看板（全局一眼）→ 曲线页（时间维分析）→ 详情页（逐项核查）
→ 地图（空间维）。

---

## 4. 视觉设计规范

- **唯一真相**：`qml/components/Theme.qml` 单例——色板/圆角/间距（4pt 网格）
  全部令牌化。新界面代码**禁止散落色值字面量**（HUD 军标色板 hud* 例外，
  它们专用于姿态仪/罗盘且不随主题变化）。
- 对比度基线：textPrimary 13.3 / textSecondary 5.7 / success 7.6 / danger 5.3 /
  accent 6.9（对 surface #1F2937，WCAG）。textSecondary 是次要文字下限。
- 语义色约定：success=健康/在线，warning=注意（未启用/低电），danger=故障/告警，
  info=航线/链路标记，accent=选中/交互强调。
- 布局：卡片 radiusCard=10 / 控件 radiusControl=8；间距只用 spaceXS/SM/MD/LG；
  窄右栏（<560px）触发单列回流；触摸档（touchMode）按钮抬到 44px。

### 深色/浅色主题（现状与预留）
当前为**深色主题单一形态**（GCS 惯例 + 野外暗环境人因）。浅色主题**未实现**，
原因：main.qml 仍有 70 处硬编码色值（40 种）、Canvas 绘制代码大量内嵌色串，
无自动对比度验证手段，半改状态比不改更危险。改造路径（按序执行）：
1. Theme.qml 全部令牌加 light 分支（约 35 个令牌 × 2 值）
2. main.qml 40 种硬编码色值逐一收敛到 Theme 令牌（先 grep `#[0-9A-Fa-f]{6}` 盘点）
3. TelemetryChart/PieChart/BarChart 的 rgba 底色改为 Theme.overlay 类令牌
4. HUD 组件（CompassGauge/DronePFD）**保持深色不变**（军标识别性；旧 AttitudeIndicator/AltitudeTape/SpeedTape 已于 2026-11-06 删除）
5. 增加切换按钮 + QSettings 记忆；用视觉代理截图逐一页签核对
6. 契约测试加"禁止新增硬编码色值"守护（grep 断言）

---

## 5. 性能设计（200ms 交互预算）

| 手段 | 位置 | 效果 |
|---|---|---|
| min/max 降采样 | TelemetryChart.onPaint | 1800 点×多序列 → ≤像素数点，绘制开销 O(像素)，极值保留 |
| 33ms 重绘节流 | 地图轨迹 Canvas（复用 _trigger） | 高频信号不逐帧重绘 |
| 浅拷贝引用触发 | chartSnapshot 赋值 | 数组成员原地改不误触发绑定 |
| ListView 虚拟化 | 参数页（1400+ 项）/机队/存档列表 | Qt ListView 仅实例可见 delegate；滚动位置保存恢复 |
| 采样与渲染解耦 | chartTimer 全程 2Hz | 页签切换不重建数据，切页即显示 |
| 环形缓冲 | chartSamples/chartTrail 600~1800 点 | 内存有界，超限丢最旧 |

实测口径：曲线页满窗 15 分钟（1800 点×7 序列）绘制在抽稀后单帧毫秒级；
页签切换、悬停、配置弹窗均为纯属性/绑定操作，远低于 200ms。若未来把
采样率提上去（>5Hz），优先把 chartTimer 改增量 append + 定期切片，
其次再把降采样桶收紧到物理像素的 0.5 倍。

---

## 6. 自定义能力（操作员视角速查）

1. **改时间窗**：曲线页 → 1/5/15 分钟按钮
2. **改序列轴/开关**：曲线页 → 指标配置 → 每序列 左轴/右轴/关闭（自动记忆）
3. **临时开关单序列**：图表右上角图例色块点击
4. **存档**：曲线页 → 配置存档 → 输名字 → 保存当前配置
5. **分享**：把 `文档\PlanMap\<存档名>.json` 发给对方
6. **导入**：曲线页 → 配置存档 → 列表选一条 → 载入（对方把文件放进同目录即可见）
7. **删除存档**：配置存档列表 → 删除
8. 看板页数据不可配置（克制原则：聚合视图固定布局，避免操作员自造不可信视图）

存档 JSON 结构：`{version:1, chartWindowSec, fields:{alt:[{key,name,color,unit,axis,enabled}], volt:[...], link:[...]}}`。
version 不为 1 拒绝导入（向前兼容预留）。

---

## 7. 维护与扩展指南

**新增一页签/一卡**：
- 新 QML 组件必须同步登记两处：`qml/components/qmldir` 与 `qml.qrc`
  （qmllint 不报未知类型——裁决手段是真实启动）
- StackLayout 子项顺序必须与 TabButton 顺序一致（看板页 = 最后一个的先例）
- 数据只准来自 C++ Q_PROPERTY（带 NOTIFY）或既有采样缓冲；空态显式

**新增一图表序列**：
1. `pushChartSample()` 加字段（无效存 null，不存 0）
2. root 级 `chartXxxFields` 加定义（color 用 Theme 或既有语义色）
3. `exportChartCsv()` 同步列；`chartFieldConfigPopup` 组表自动跟随（组数加一项）
4. 契约测试 `tst_mapqml::visualizationDashboardContractsPresent` 补断言

**改 C++ 导出/存档**：ChartExporter 是唯一落盘收口（CSV + profile JSON）。
profile 名字白名单 `sanitizeProfileName` 防路径逃逸——**不要**绕过它自己拼路径。
单测隔离用环境变量 `PLANMAP_EXPORT_DIR`（见 tst_chartexporter）。

**Qt 5.12 的坑（本轮实测）**：
- 下划线开头属性**不能**声明 `on_XXXChanged` 处理器（加载即报"无效属性名"，
  qmllint 查不出）——悬停重绘走 MouseArea 手动 requestPaint
- `required property int index` 是 5.15 语法——delegate 直接用上下文 index
- 同一对象只能有一个根级 `Component.onCompleted`（重复声明致命）
- Connections 必须用隐式 `onXxx:` 语法（function 语法 5.15 才有，5.12 静默失效）

**测试**：
- 契约：`pwsh tools\run-tests.ps1 -Incremental -Class TestMapQml`（11 项，
  含 visualizationDashboardContractsPresent）
- 存档 IO：`-Class TestChartExporter`（4 用例：往返/名字白名单/列举排序/剥空拒绝）
- 全量 10 类 Totals 合计 164（exit code = 失败数）

---

## 8. 已知限制与后续方向

- 浅色主题：见第 4 节改造清单（未实现，预留）
- 图表类型暂缺：散点/热力（当前业务无对应数据维度，不预造）
- 看板布局不可拖拽重排（与"克制"取舍一致；若要支持，参考存档 JSON 扩展
  `dashboard:{cards:[...]}` 字段，version 升 2）
- 曲线页字段配置的"恢复默认"按钮未做（图例开关即可近似恢复；需要时在
  配置弹窗加 reset 分支重写三个 defs）
- SITL 在线状态下的视觉验收（看板带真实数据渲染）由操作员实测确认，
  离线代理截图仅能验证空态布局
