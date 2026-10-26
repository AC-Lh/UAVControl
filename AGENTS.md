# AGENTS.md — 项目协作记忆（AI 工具与多人共享）

> **定位**：给 AI 编码工具（Trae / Cursor / Claude Code 等）与新成员的项目记忆。
> 分工：环境搭建、构建部署、连接数据源、测试命令、目录结构 → [README.md](README.md)；
> 产品语域（用户画像、反参照、设计原则）→ [PRODUCT.md](PRODUCT.md)；
> **本文件是前两者的增量**——改代码前后的约定、硬约束、语言级坑与验证清单。
>
> 本文件随仓库分发。改了代码里的"规矩"，必须同步本文件（见文末自检清单）。
> 回答与代码注释一律使用中文。

---

## 1. 30 秒上下文

- **PlanMap**：多工作模式无人机地面站（Qt 5.12.12 / QML / MinGW 7.3 / FFmpeg / MAVLink ardupilotmega 方言）。
- 当前 Fly 阶段核心原则：**真实状态优先**——数据缺失/无效/过期必须明确显示，禁止伪装成正常读数（[PRODUCT.md](PRODUCT.md) 是反参照级约定，冲突时以它为准）。
- 界面语言：军标 HUD 风、克制、无装饰动画；安全操作与系统操作强制分组。
- 窗口：**无边框单窗口**（C++ FramelessHelper 拦 WM_NCCALCSIZE），顶部状态栏整条是系统拖动区。

## 2. 目录地图（速查）

```
PlanMap\
  src\core\      FramelessHelper、appSettings(QSettings)、VehicleRegistry 等基础设施
  src\map\       自建瓦片引擎（QML 固定网格 + 内存/磁盘双层缓存 + TileDownloader）
  src\video\     VideoController / AvDecoder / SrtReceiver（FFmpeg，RTSP→RTP / SRT 拉流）
  src\link\      MAVLink 链路（vendored 头文件，勿手改）
  src\control\   FlightControl / MissionControl（同构：门禁→255-190 发送→超时重发）
  qml\           main.qml（主界面，5000+ 行）+ components\（Theme/组件/设置页）
  tests\         tst_* 契约测试 + tests.pro（链接 FFmpeg）
tools\           build.ps1 / deploy.ps1 / run-tests.ps1（全部 pwsh 7 运行）
docs\            设计规格与可视化指南
```

**main.qml 结构备忘**：外层 ColumnLayout 包含 [顶栏 + mainLayout(RowLayout 三列：地图 | 右栏视频+控制 | 机群列) + mapContainer + videoContainer + fullscreenSafetyBar + SettingsPage]。往 mainLayout 插列要插在 rightPanel 闭合之后。videoContainer / mapContainer 都是**动态换父**的多挂载点组件，改动前先读注释。

## 3. AI 工作流：改代码前 / 改代码后

**改代码前（必做）**
1. 读目标文件的相关注释——本项目注释记录了大量"为什么"（历史翻车、方案否决记录），**不要重复已否决的方案**。
2. 查本文件与 README 第 8/9 节是否已有同类坑。
3. UI 改动先找对应契约测试（tests\tst_mapqml.cpp 按功能锚定源码文本），改动会破坏契约的，**测试与实现同步改**。
4. 新增需求先查设置页/既有入口是否已有同源功能（主页控件减负原则）。

**改代码后（完成声明前必须全绿，"证据先于断言"）**
1. `qmllint` 目标 qml 文件，退出码 0（注意：qmllint 查不出跨模块类型缺失与括号不平衡之外的语义错——**qmllint 过 ≠ 能加载**）。
2. `pwsh -NoProfile -File tools\build.ps1`（或 run-tests.ps1 自带构建）。
3. `pwsh -NoProfile -File tools\run-tests.ps1` 全量，退出码 0。QtTest 输出在本环境管道捕获不到 Totals，**排查失败用 `-o "路径.txt,txt"`（逗号必须在引号内）**，单类跑用 `PLANMAP_TEST_CLASS` 环境变量。
4. 涉及 QML 加载路径的改动做**启动冒烟**：真实启动应用，进程存活 + stderr 无 QML 报错（qmllint 5.12 查不出 import 缺失，只有真启动能裁决）。
5. 验证期间应用可能被真人操作——出现"突然退出/窗口消失"先查是否人为，别急着怀疑崩溃。

## 4. 硬约束（违反 = 返工）

**安全类**
- 控制指令受 `PLANMAP_SITL_CONTROLS=1` 门禁，解锁按钮复用 `requestControl` 门禁链路；安全关键操作（解锁）与系统偏好操作（主题/退出）视觉分组，热区满足桌面可用性下限。
- 全屏态（地图/视频/互换）必须保留最低安全集：fullscreenSafetyBar 承载告警 + 解锁状态 + 解锁按钮。**新增全窗覆盖层/浮层前必须确认不遮挡它**（其 z=30，挂在 leftPanel 左上角）。
- 告警分 fatal/warn 两级，致命告警未知悉时呼吸脉冲；同源遥测数据全屏去重（HUD 角标只在右栏不可见时显示）。
- Canvas 仪表（姿态/罗盘/图表/高度带）必须带 Accessible 语义与明确的 invalid 指示，不伪装读数。invalid 呈现形式（2026-10-24 用户决策去遮罩）：读数位占位（"—"/"--"）+ 当前值指示线/指针/三角隐藏 + Accessible 报"无数据/等待"，刻度骨架照常；**不再用整面暗遮罩**（DronePFD 四面 hudMask、罗盘整盘 hudMask、DroneBattery 整件 hudMask 已删——DroneBattery 遮罩曾与状态行形成同屏双份"无数据"，实测观感破碎；罗盘仅保留盘心"无航向数据"文字——该字符串测试锚定不得改动）。库内未实例化组件（AttitudeIndicator/VerticalBarGauge/ZoneBarGauge/SpeedTape/AltitudeTape）保留旧遮罩形态不动。
- **仪表盘面主题化 + 立体感（2026-10-24 用户决策）**：DronePFD/CompassGauge 的盘面底/描边/刻度、RingGauge 的立体着色假设统一走 gaugePanel/gaugeBezel/gaugeTickPri/gaugeTickSec 四令牌随主题（深/柔雾=凹陷暗井、浅=白仪表面）；天地色/罗盘红针三件/hudGold/hudPointerDark/hudCyan(ADI 胶囊) 仍行业编码固定。立体感统一做法=**低透明 #AARRGGBB 平色叠层**：凹陷仪表井内缘"上影下光"1px 线、环带经 ring.frag 半弧叠层（上半白/下半黑=圆柱管着色）、凸起壳体（DroneBattery）"上光下影"；禁渐变/发光/DropShadow 实现立体感。

**主题与视觉类**
- 所有颜色收敛到 Theme 令牌（qml\components\Theme.qml），**禁止散落硬编码色值**；深/浅/柔雾三主题下都可读；地图/视频叠层用固定暗玻璃组（overlayDark 系），不随主题翻转。
- 字号一律走 Theme.font* 五档令牌 + screenScale/dataScale 双输入缩放，禁止魔数。
- 动效预算：只传达状态（层切换/模态开合/选中反馈/告警色变），全部 ≤240ms OutCubic；遥测数值/告警脉冲/仪表平滑/地图/ComboBox popup 不动，**禁止花哨动画**。
- 渐变/发光/投影**不设禁令**（2026-10-22 用户决策解禁，原"禁止发光/渐变"废止；DronePFD 等既有纯色实现不变，是否引入新效果按需个案决定）。底线仍是两条：颜色收敛 Theme 令牌（半透明叠层可用 #AARRGGBB 或新增令牌档）+ 深/浅/柔雾三主题逐一验证可读。刻度线/告警色等细线与小字号元素上叠加发光会直接降低辨识度，引入前自查对比度。
- **渐变限档与四层约定（G-layer 2026-10-23）**：全库唯一允许的渐变是 chrome 头部条微渐变（`chromeGradTop`→`chromeGradBottom`，明度差 ~1.1:1 近乎不可察，仅顶栏/设置页头部）；主按钮/药丸/卡片/语义色一律平色，按压反馈走 surfacePressed 色变。层次感靠"层+线"而非光效：四层色阶越抬越亮（bgDeep→surface→surfaceRaised，fieldBg 反向下陷=输入框），结构用 1px border（常规）/borderStrong（激活/浮层）表达，禁止用渐变/发光造层次（AI 模板脸的来源）。
- **区间 3× 节律（2026-10-24 呼吸感改版）**：右栏按"视频区/常驻仪表/数据面板"三区分层，**区间隔 spaceXL(24) / 组内 spaceSM~MD(8-12)**，与设置页 spaceXL 分节同构；页签与其内容卡是组内关系保持紧档。面板/块间距一律用 Theme.space* 令牌（4pt 网格），不持有网格外孤儿档（panelGap 10×uiScale 已退役）。设计基准 1920×1080：详情五卡完整可见不滚动——预算前提是 PFD 行高由 gaugeSize 宽度三档固定、不随右栏高度压缩，改 gaugeSize 分档或区间档位时必须重核这笔账（临界退 spaceLG(16)，勿用网格外值）。
- 同锚点多 chip 必须收进 Row/RowLayout（不可见项自动跳位），禁止条件 margin 或互相锚定。
- 窗口恒无边框（WM_NCCALCSIZE + DWMWA_BORDER_COLOR），仅保留 DWM 阴影与 Win11 圆角。

## 5. 工程约定

- **单一真相**：设置类持久化唯一归 main.qml 的 appSettings（经 store 属性注入子页面）；图传预设 videoPresetsJson、每机视频记忆 fleetVideoJson 均以 JSON 字符串存 QSettings，损坏回默认。
- **契约测试模式**：tests\tst_mapqml.cpp 用"读 qrc 源码文本 + 断言关键行"锚定 UI 行为与动效预算。改 UI 结构时同步更新契约断言（含缩进敏感的断言）。
- **新增 QML 组件**必须同步登记 `qml\components\qmldir` 与 `qml.qrc`，然后**重跑 qmake**（Makefile 的 qrc 文件清单有缓存）。
- **qrc 内嵌 QML 改动后必须重建测试二进制**再跑测试，否则跑的是旧嵌入版本（假绿）。run-tests.ps1 默认全新构建即为此；ffmpeg 运行时 DLL 由脚本在构建后自动从 `PlanMap\third_party\ffmpeg\bin` 重拷到 `build-tests\release`（2026-10-23 起，勿再手动补拷）。
- 数据模型：ListModel 遍历 get(i) 不建立绑定依赖——"同数异文"刷新靠显式维护的键集合/计数器（参考 fatalAlarmKeys、missionRevision 模式）。
- 高频刷新列表用**指纹 diff 守卫**（_lastFleetKey 模式）防止 model 重置重建 delegate。
- 表单控件一律用 ThemeField / ThemeComboBox / ThemeCheckBox（全库裸 TextField/ComboBox/CheckBox 已清零；裸 CheckBox 走系统 palette，暗底文字实测不可读——impeccable polish 2026-10-20 补第三员）；checkable 状态开关用只读 checked 绑定 + onToggled 写 store（BND-2 坑，见下）。
- 中性底（`baseColor: Theme.border`）按钮的按压色一律走 ActionButton 默认 `surfacePressed`（蓝灰，G-color 2026-10-17），禁止显式传 `accentBright`——灰底突跳高饱和蓝是"亮蓝闪跳"；选中态（accent 底）按压才用 accentBright，主操作/危险按钮各用 accent、dangerDeepPressed 语义对。
- 字体家族同样收敛 Theme 单一真相（G-typeset，2026-10-16）：界面 sans 用 `Theme.fontFamilyUi`，遥测数值/时间戳/航点表等数据载体一律 `Theme.fontFamilyMono`（等宽，平台感知）——禁止再写 `"Consolas"` / `"Segoe UI"` 字面量（含仪表 Canvas 的 `ctx.font` 拼串与组件本地平台分支副本）。顶栏/设置页头部属 chrome 层：`bgDeep` + `borderStrong` 分隔线，与工作区 `surface` 分层；顶栏高度改 32 须与 main.cpp `setTitleBarHeight(32)` 同步。
- 控制类（FlightControl/MissionControl）同构：SITL 门禁 → 255-190 发送 → 2 秒×3 超时重发；新增控制类沿用同一结构。罗盘校准（CompassCalibration）在此之上加**多窗超时按 statusCode 分派**（2026-10-26 真机评审 R1）：命令窗/校准窗/待接受窗三段独立——校准成功进 WaitingAccept 必须清校准态、换窗续跑，否则人工确认会被校准窗判超时（曾因此"校准白做"）；多罗盘按 compass_id 分存聚合（进度最慢/质量最差/任一失败整体失败），禁止只看 0 号。该模块已入测试工程（tst_compasscalibration），**新控制类必须随做进 tests.pro**——罗盘校准曾因不在测试工程让两处高危存活到真机评审前。
- **多链路架构（2026-10-26 路线 B，QGC 式）**：链路编排收敛在 LinkManager（src\link\linkmanager，context property `linkManager`）——MavlinkLink 实例不再单例，每链路带 id（"udp:14550"/"serial:COM5"）；VehicleRegistry 维护 sysid→链路绑定（双参 handleMessage），控制类上行一律走 `registry.sendToSysid()` 按"目标机所在链路"路由，**禁止再直连单链路 sendMessage**。新控制类构造第一参是 LinkManager*。链路层纪律不变："不知道 sysid 语义"——路由决策在 Registry，LinkManager 只做通道编排。blockReason 双层链路判定惯例：聚合级"MAVLink 链路未连接"（linkManager.linkState，无 sysid 依赖先查）→ 目标机绑定级"目标机链路未连接"（linkForSysid，后置）。QML 侧 appSettings 端口集持久化键 `mavlinkUdpPortsJson`（JSON 数组，""=启动默认，primary 永不移除）；MAVLINK_PEER 只作用主链路。

## 6. Qt 5.12 / QML 高频坑（README 未覆盖的语言级）

- **信号处理无参数注入**（5.15 才有）：MouseArea 处理器用隐式 `mouse` 对象，写 `onClicked:` 而非 `onClicked: (m) =>`。
- **Qt 5.12 的 Image 没有 implicitSourceSize**（Qt 6 才有）——引用即 TypeError 且绑定永久死亡；等价物是加载后的 implicitWidth/implicitHeight。
- **Behavior on 不能挂 readonly 属性**，否则 QML 加载失败。
- **QtObject 单例的 JS 环境中 Qt.color() 抛 TypeError**（测试探针环境实测）——纯 JS 十六进制解析替代（Theme._tok 的 mix 实现即为此）。
- **CheckBox/AbstractButton 的 checked 绑定会被内部 setChecked 打破**：状态开关用"checked 只读绑定 store + onToggled 只写 store"。
- **QQuickPixmapReader 是独立线程**，QQmlNetworkAccessManagerFactory::create() 在该线程被调；共享 QNetworkDiskCache 的 NAM 必须**全程共存不销毁**（"前一个 NAM 已析构、新 NAM 再挂同一缓存"会访问冲突）。瓦片 cache-first 必须用 PreferCache（5.12 的 AlwaysCache 未命中直接报错不回退网络）。
- **Qt 5.12 QMap 无 QHash 构造器**，手动循环 insert。
- **QDirIterator 循环先 next() 再取 fileInfo()**，只判 hasNext() 会无限循环卡死主线程；耗时同步 IO 不能绑属性，只能动作后手动刷新。
- **测试进程必须 QGuiApplication**（默认 offscreen）：QML 探针实例化 QQuickControl 读 QStyleHints，QCoreApplication 下 0xC0000005；QML stub 必须用 setContextProperty 注册（组件内非限定名只走上下文链），stub 的 Q_INVOKABLE 用 property var 函数模拟。
- **同步读动画中间值会拿到过渡态颜色**，断言前等动画完成。
- **Positioner（Column/Row）的 implicitWidth 按子项当前 width 计算**——子项 width 绑父 implicitWidth 是真绑定环，实测布局随机错乱（标签与值挤同行，qmllint 查不出）。子项块内右/中对齐用"父级显式固定宽 + 子项 width: parent.width + horizontalAlignment"，不绑 implicitWidth（视频右数据列即此写法）。
- **clip 与 rotation 禁止同一 Item**（2026-10-23 姿态仪仿真溢出首例）：clip 在 Item 自身坐标系裁剪后才随 Item 整体旋转，rotation 一转裁剪框跟着转出目标区域——矩形窗旋转 45° 时边缘中点外溢可达 ~0.2×边长，固定遮罩环盖不住。须拆两层：外层只 clip 不旋转，内层只做旋转/平移变换（AttitudeIndicator 与 DronePFD 姿态层即此结构）。

## 7. 环境与进程坑（Windows）

- 所有 .ps1 用 **pwsh 7**（`$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe`），PowerShell 5.1 按 GBK 读 UTF-8 脚本直接解析爆炸。
- **管理员权限跑过的 PlanMap.exe 会锁住链接**（Permission denied / tasklist 可见但 taskkill 拒绝）——改完代码链接前先让用户关窗；僵尸进程（0 线程无窗口）不锁 exe 可直接构建。
- 看程序 stderr：`QT_ASSUME_STDERR_HAS_CONSOLE=1` + 重定向；中文乱码是 GBK/UTF-8 误读，用枚举码判断而非 errorString 文本。
- 真机接入：`MAVLINK_PEER=192.168.1.20` 锁定仅接受树莓派数据包（环境变量锁了 IP 时 127.0.0.1 全 drop，症状 rx=0 drop=N）。
- Windows 自动化点击验证两件利器：NCHITTEST SendMessage 直查窗口命中；临时挂 contentItem 级 TapHandler 打印命中链。**截图点击坐标先放大裁剪定位**，凭缩略图目测 y 轴普遍偏低 15-30px。
- FramelessHelper 的 HTCAPTION 拖动区是纯几何判定：全窗覆盖层的顶部交互按钮会被吞，须检查 setCaptionExcludeLeft/Right 豁免带。
- **QML 新引入 import 模块后必须重跑 deploy.ps1**（2026-10-22 罗盘换 Shapes 首例）：qrc 内嵌 qml 不经 windeployqt 扫描源目录就不会部署对应 QML 插件（如 QtQuick\Shapes），qmllint/契约测试全查不出（测试 offscreen 加载走 Qt 安装目录），只有真实启动报"模块未安装"才裁决——新增 import 后冒烟前先 deploy。
- 树莓派远端（图传/数传调试）：plink/pscp + 固定 hostkey 指纹，`-batch` 必须配 `-hostkey`；sudo 密码禁止内嵌命令，root 操作写脚本让用户自跑。SSH 免密走 `ssh pi137`（~/.ssh/config 绑定专用免口令密钥 `id_ed25519_pi137`，直接 `ssh zf@192.168.137.91` 会失败——主密钥有口令保护）。
- 树莓派数传链路（2026-10-22 搭建）：飞控 USB（ArduPilot fmuv3，`/dev/serial/by-id/usb-ArduPilot_fmuv3_*`，115200）→ 树莓派 mavlink-router（源码 `~/mavlink-router`，meson 编译需加 `-Dsystemdsystemunitdir=/lib/systemd/system` 绕过缺 libsystemd-dev）→ UDP 双出口：电台网 192.168.1.100:14550（主，实测遥测流 ~3KB/s）+ 热点网 192.168.137.1:14550（冗余）。systemd 服务 `mavlink-router.service` 开机自启；重装/改配置重跑 `~/mavlink-router/install-mavlink-router.sh`（root，用户自跑）。GCS 侧 PlanMap 默认监听 14550，真机接入配 `MAVLINK_PEER=192.168.1.20`。
- **GCS 数传双后端（2026-10-23 串口直连落地）**：UDP 监听或串口直连二选一（8N1 无流控固定，设置页数传链路节配置，键 `mavlinkTransport`/`mavlinkSerialName`/`mavlinkBaud`/`mavlinkAutoConnect`）。自动识别走独立 worker 线程试探 115200/57600（串口枚举绝不能进主线程——USB CDC 驱动会挂死 GUI）；串口恢复失败自动回退 UDP 且**不改写设置**（下次启动仍按串口恢复）；首次连上主动请求遥测流（旧 `REQUEST_DATA_STREAM` + 新 `SET_MESSAGE_INTERVAL` 双路径）。配置语义与回退规则详见 README 5a，勿在本文件重复展开。测试工程 tests.pro 故意不链 serialport，`serialAvailable=false` 覆盖 QML 串口档隐藏分支——串口 C++ 新逻辑要保证无串口形态可编过。

## 8. 改动自检清单（提交前）

- [ ] qmllint 退出码 0
- [ ] 全量测试退出码 0（含新功能同步的契约断言）
- [ ] 涉及 QML 加载路径：真实启动冒烟通过
- [ ] 新组件：qmldir + qml.qrc + qmake 三件套齐
- [ ] 颜色/字号/间距/圆角全部走 Theme 令牌，无新硬编码
- [ ] 动效 ≤240ms OutCubic 且只传达状态
- [ ] 深/浅/柔雾三主题 + 窄右栏（<600px 回流档）可读不溢出
- [ ] 安全项：解锁门禁、安全条可见性、Accessible 语义未被破坏
- [ ] 改了"规矩"（约定/流程/坑）：本文件与 README 已同步
