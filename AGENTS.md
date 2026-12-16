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
- Canvas 仪表（姿态/罗盘/图表/高度带）必须带 Accessible 语义与 invalid 遮罩，不伪装读数。

**主题与视觉类**
- 所有颜色收敛到 Theme 令牌（qml\components\Theme.qml），**禁止散落硬编码色值**；深/浅/柔雾三主题下都可读；地图/视频叠层用固定暗玻璃组（overlayDark 系），不随主题翻转。
- 字号一律走 Theme.font* 五档令牌 + screenScale/dataScale 双输入缩放，禁止魔数。
- 动效预算：只传达状态（层切换/模态开合/选中反馈/告警色变），全部 ≤240ms OutCubic；遥测数值/告警脉冲/仪表平滑/地图/ComboBox popup 不动。**禁止花哨动画/发光/渐变**。
- 同锚点多 chip 必须收进 Row/RowLayout（不可见项自动跳位），禁止条件 margin 或互相锚定。
- 窗口恒无边框（WM_NCCALCSIZE + DWMWA_BORDER_COLOR），仅保留 DWM 阴影与 Win11 圆角。

## 5. 工程约定

- **单一真相**：设置类持久化唯一归 main.qml 的 appSettings（经 store 属性注入子页面）；图传预设 videoPresetsJson、每机视频记忆 fleetVideoJson 均以 JSON 字符串存 QSettings，损坏回默认。
- **构建配置单一真相**（B0，2026-12-15）：可选依赖探测唯一归 `PlanMap\planmap_deps.pri`（应用与 tests 工程共用，输出 `PLANMAP-DEP|名字|OK/DEGRADED/ERROR|细节` 行）；工具链路径解析唯一归 `tools\common.ps1`（`-QtRoot`/`-MingwRoot` > `PLANMAP_QT_ROOT`/`PLANMAP_MINGW_ROOT` > `QTDIR` > `D:\Qt` 默认）。**禁止再往 .pro 里写新的 exists() 备份探测、禁止在脚本里写死 Qt 路径**；构建结论落盘 `build-info.txt`，规则与验证方法见 [docs/build-baseline.md](docs/build-baseline.md)。
- **构建门禁单一入口**（B1，2026-12-15）：`tools\gate.ps1` = qmllint → 构建 → 全量测试（退出码 = 失败步数）；`tools\qmllint.ps1` 是 QML 检查的**唯一**入口（不要手敲 qmllint 后凭记忆说"过了"）；`tools\verify-b1.ps1` 断言本批构建改动的静态结论（守卫/硬编码/qrc/依赖矩阵）。改构建或改 QML 后跑前者，改门禁本身后跑后者。
- **环境问题先跑预检**（2026-12-15）：`tools\check-env.ps1` 只读、不构建，逐项 PASS/WARN/FAIL 并给修复建议（工具链定位/kit 类型/OpenSSL 版本/依赖快照/qrc 一致性）。遇到"g++ 零输出""地图全白""qmake 找不到"先跑它，别先怀疑代码；安装清单与常见报错见 [docs/env-setup.md](docs/env-setup.md)。
- **版本号单一来源**（2026-12-16）：版本只在 `PlanMap\planmap_version.h` 改；`PlanMap.rc` 的 VERSIONINFO 只引用宏，**禁止在 .rc / 脚本 / 文档里另写版本字面量**；发布前跑 `tools\version.ps1` 比对文件头与 exe 内嵌版本。`tools\deploy.ps1` 不接受任何"本机网盘目录"兜底（OpenSSL 只允许 参数 > `PLANMAP_OPENSSL_DIR` > 仓库内 `third_party\openssl\bin`），FFmpeg 最低 5.1（`avdecoder.cpp` 用 `AVFrame::ch_layout`）。
- **契约测试模式**：tests\tst_mapqml.cpp 用"读 qrc 源码文本 + 断言关键行"锚定 UI 行为与动效预算。改 UI 结构时同步更新契约断言（含缩进敏感的断言）。
- **新增 QML 组件**必须同步登记 `qml\components\qmldir` 与 `qml.qrc`，然后**重跑 qmake**（Makefile 的 qrc 文件清单有缓存）。
- **qrc 内嵌 QML 改动后必须重建测试二进制**再跑测试，否则跑的是旧嵌入版本（假绿）。run-tests.ps1 默认全新构建即为此；全新构建会清掉手动拷入的 ffmpeg DLL，需从 `PlanMap\third_party\ffmpeg\bin` 重拷 7 个 DLL 到 `build-tests\release`。
- 数据模型：ListModel 遍历 get(i) 不建立绑定依赖——"同数异文"刷新靠显式维护的键集合/计数器（参考 fatalAlarmKeys、missionRevision 模式）。
- 高频刷新列表用**指纹 diff 守卫**（_lastFleetKey 模式）防止 model 重置重建 delegate。
- 表单控件一律用 ThemeField / ThemeComboBox / ThemeCheckBox（全库裸 TextField/ComboBox/CheckBox 已清零；裸 CheckBox 走系统 palette，暗底文字实测不可读——impeccable polish 2026-10-20 补第三员）；checkable 状态开关用只读 checked 绑定 + onToggled 写 store（BND-2 坑，见下）。
- 中性底（`baseColor: Theme.border`）按钮的按压色一律走 ActionButton 默认 `surfacePressed`（蓝灰，G-color 2026-10-17），禁止显式传 `accentBright`——灰底突跳高饱和蓝是"亮蓝闪跳"；选中态（accent 底）按压才用 accentBright，主操作/危险按钮各用 accent、dangerDeepPressed 语义对。
- 字体家族同样收敛 Theme 单一真相（G-typeset，2026-10-16）：界面 sans 用 `Theme.fontFamilyUi`，遥测数值/时间戳/航点表等数据载体一律 `Theme.fontFamilyMono`（等宽，平台感知）——禁止再写 `"Consolas"` / `"Segoe UI"` 字面量（含仪表 Canvas 的 `ctx.font` 拼串与组件本地平台分支副本）。顶栏/设置页头部属 chrome 层：`bgDeep` + `borderStrong` 分隔线，与工作区 `surface` 分层；顶栏高度改 32 须与 main.cpp `setTitleBarHeight(32)` 同步。
- 控制类（FlightControl/MissionControl）同构：SITL 门禁 → 255-190 发送 → 2 秒×3 超时重发；新增控制类沿用同一结构。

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

## 7. 环境与进程坑（Windows）

- 所有 .ps1 用 **pwsh 7**（`$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe`），PowerShell 5.1 按 GBK 读 UTF-8 脚本直接解析爆炸。
- **管理员权限跑过的 PlanMap.exe 会锁住链接**（Permission denied / tasklist 可见但 taskkill 拒绝）——改完代码链接前先让用户关窗；僵尸进程（0 线程无窗口）不锁 exe 可直接构建。
- 看程序 stderr：`QT_ASSUME_STDERR_HAS_CONSOLE=1` + 重定向；中文乱码是 GBK/UTF-8 误读，用枚举码判断而非 errorString 文本。
- 真机接入：`MAVLINK_PEER=192.168.1.20` 锁定仅接受树莓派数据包（环境变量锁了 IP 时 127.0.0.1 全 drop，症状 rx=0 drop=N）。
- Windows 自动化点击验证两件利器：NCHITTEST SendMessage 直查窗口命中；临时挂 contentItem 级 TapHandler 打印命中链。**截图点击坐标先放大裁剪定位**，凭缩略图目测 y 轴普遍偏低 15-30px。
- FramelessHelper 的 HTCAPTION 拖动区是纯几何判定：全窗覆盖层的顶部交互按钮会被吞，须检查 setCaptionExcludeLeft/Right 豁免带。
- 树莓派远端（图传/数传调试）：plink/pscp + 固定 hostkey 指纹，`-batch` 必须配 `-hostkey`；sudo 密码禁止内嵌命令，root 操作写脚本让用户自跑。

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
