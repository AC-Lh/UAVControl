# UAVControl 修复规划：问题精简清单 + 批次规划

> 输入：`UAVControl-问题清单.md`（20 条）、`UAVControl-项目分析报告.md`
> 代码基线：`8eabb73`（默认分支 `feature/draw-control-refactor`）
> 本文件只做规划，不含代码改动。
> **环境前提（已实测）**：当前工作环境为 Linux，`qmake / qmllint / mingw32-make / pwsh / g++` **全部缺失**，仅有 bash、git、python3。因此凡涉及 Qt 构建、QtTest、GUI 启动、windeployqt、SITL 的验证项，**本环境一律无法执行**，必须到目标 Windows 机（Qt 5.12.12 mingw73_64 + MinGW 7.3 + pwsh 7）上跑。文中每批的"环境"列已逐项标注。

---

## 第一部分　20 条问题精简列表（按级别排序）

| 编号 | 级别 | 一句话问题 | 位置 |
|---|---|---|---|
| P0-1 | P0 | `main.qml` 6219 行单体，单对象 92 property + 62 function，地图/航线/控制/告警/图传/对话框全在一个文件 | `PlanMap/qml/main.qml:1405`（主布局起）、`:4914` |
| P0-2 | P0 | 契约测试用 324 处 `source.contains` 锚定 QML 源码文本，重构必红 | `PlanMap/tests/tst_mapqml.cpp:43` 起（13 处多行、10 处带固定缩进） |
| P0-3 | P0 | 安全相关规则（低电 20% 阈值重复两处、告警分级、门禁理由、航线编辑）写在 QML 视图层 | `PlanMap/qml/main.qml:454`、`:459`、`:237-400` |
| P0-4 | P0 | Qt/MinGW 路径硬编码 6 处、`-ldwmapi` 无 `win32:` 守卫、无 CI、`qmllint` 无任何脚本调用 | `tools/build.ps1:36`、`tools/deploy.ps1:35`、`tools/run-tests.ps1:37`、`PlanMap/PlanMap.pro:108` |
| P0-5 | P0 | FFmpeg/OpenSSL 不入库，`.pro` 探测失败静默降级，同 commit 在不同机器功能集与用例数不同 | `PlanMap/PlanMap.pro:41`、`:51`、`PlanMap/tests/tests.pro:23` |
| P1-1 | P1 | 三个控制类同构复制，255/190 硬编码 8+ 处；`MissionControl::selectTargetVehicle` 只声明无定义 | `PlanMap/src/control/missioncontrol.h:162`、`flightcontrol.cpp:299`、`missioncontrol.cpp:655`、`parametercontrol.cpp:454` |
| P1-2 | P1 | 瓦片 URL 模板 C++/QML 各写一份，漂移即静默失效；图源域名硬编码 | `PlanMap/qml/main.qml:3998`、`PlanMap/src/map/tiledownloader.cpp:96`、`src/main.cpp:55` |
| P1-3 | P1 | 死代码与半成品：`mainwindow.*`、悬空 submodule、`ParameterControl`/`GeometryFileHandler` 零消费、`QT+=sql/positioning` 零使用 | `PlanMap/mainwindow.cpp:1`、`third_party/QFlightinstruments`、`PlanMap/PlanMap.pro:11` |
| P1-4 | P1 | 13 个无类型 context property，QML 全非限定名访问，qmllint 查不出拼写错误 | `PlanMap/src/main.cpp:253`（至 `:311`） |
| P1-5 | P1 | QSettings 18 键由 QML 直接读写，JSON 键靠口头约定，无 schema/版本/迁移；另有 6 个环境变量 | `PlanMap/qml/main.qml:862`（至 `:912`） |
| P1-6 | P1 | 仓库仅 1 个 commit，无 tag、无对照分支，无 blame 无二分 | `git log`（`8eabb73`） |
| P1-7 | P1 | 设置/机队/主题的双写：`SettingsPage` 收 `property var store`，键定义与运行态仍在主文件 | `PlanMap/qml/components/SettingsPage.qml:54`、`qml/main.qml:862` |
| P1-8 | P1 | 全屏安全条（z=30）锚在会重排的列内，只有文本断言、无几何/遮挡断言 | `PlanMap/qml/main.qml:4914`、`main.cpp:377` |
| P1-9 | P1 | 视频编排层 20+ 隐式 bool 状态，仅 4 项测试；`HAVE_FFMPEG` 缺失时 CI 从未跑真实解码 | `PlanMap/src/video/videocontroller.h:122`、`tst_videocontroller.cpp` |
| P2-1 | P2 | 文档五处重复且存在断链（引用的 roadmap 文件不存在） | `docs/superpowers/plans/2026-10-08-planmap-gcs-roadmap-and-p0.md:5` |
| P2-2 | P2 | `.gitignore` 忽略 `.trae/` 与 `docs/superpowers/`，但两者文件已被跟踪 | `.gitignore:25`、`:26` |
| P2-3 | P2 | 注释密度过高，同一决策在代码注释/AGENTS.md/docs 三处重复 | `PlanMap/qml/main.qml`（多处，如 `:1876-1900`） |
| P2-4 | P2 | 日志按 Qt 消息文本字符串过滤噪音，依赖上游文案 | `PlanMap/src/main.cpp:138` |
| P2-5 | P2 | 死分支残留：`videoCollapsed` 恒 false 但下游折叠分支仍在 | `PlanMap/qml/main.qml:1882` |
| P2-6 | P2 | `build-release\<config>\` 兼作部署目录，`-Purge` 仅靠参数提示而非结构隔离 | `tools/build.ps1:48` |

---

## 第二部分　修复批次规划

### 2.1 依赖关系

```
B0 基线冻结 ──┬── B1 构建门禁 ── B2 依赖固化 ──┐
              │                                 ├── B3 测试解耦 ── B4 安全断言 ── B5 QML 拆分 ── B6 规则/配置下沉
              │                                 │                                          │
              │                                 └── B7 C++ 收敛（可与 B5 并行）────────────┘
              └── B8 卫生清理（随时可做，不阻塞任何批次，但 B8 的删除动作要排在 B5 之后）
```

**三条顺序铁律**

1. **B0 必须先做**：没有基线（测试 Totals + 启动冒烟 + 三主题截图），任何"没改坏"都无法证明。
2. **B3 必须早于 B5**：断言口径不迁移就拆 `main.qml`，等于用删测试的方式通过改造。
3. **B4 必须早于 B5**：安全条无几何断言就重排列结构，等于拿产品级硬约束赌运气。

---

### 2.2 批次总表

| 批次 | 名称 | 包含问题 | 主责角色 | 协作 | 环境要求 |
|---|---|---|---|---|---|
| **B0** | 基线冻结 | P1-6（+ P0-5 清单化前置） | 架构师 | 测试工程师、构建工程师 | 部分可（git/文档）＋ **需 Windows**（Totals/截图） |
| **B1** | 构建门禁 | P0-4 | 构建工程师 | 架构师 | 部分可（文本审查）＋ **需 Windows**（脚本/CI） |
| **B2** | 依赖固化 | P0-5 | 构建工程师 | 架构师 | **需 Windows**（真实 DLL/构建） |
| **B3** | 测试解耦 | P0-2 | 测试工程师 | QML 开发工程师 | **需 Windows**（QtTest） |
| **B4** | 安全断言先行 | P1-8 | 测试工程师 | QML 开发工程师 | **需 Windows**（QML 探针） |
| **B5** | QML 拆分 | P0-1 | QML 开发工程师 | 架构师（评审边界） | **需 Windows**（构建+冒烟+截图） |
| **B6** | 规则与配置下沉 | P0-3、P1-5、P1-7 | 开发工程师 | QML 开发工程师、架构师 | **需 Windows**（QtTest+冒烟） |
| **B7** | C++ 收敛 | P1-1、P1-2、P1-4、P1-9 | 开发工程师 | 架构师（评审）、测试工程师 | **需 Windows**（QtTest） |
| **B8** | 工程卫生清理 | P1-3、P2-1、P2-2、P2-3、P2-4、P2-5、P2-6 | 构建工程师 | 架构师、测试工程师 | 部分可（grep/git 静态校验） |

---

### 2.3 逐批说明

#### B0　基线冻结（P1-6 + P0-5 前置）

- **交付物**
  1. 基线提交打 tag（如 `baseline-2026-12`），并从该 tag 切出 `refactor/` 工作分支；
  2. 《基线证据包》：全量 QtTest 的 `-o` 落盘 Totals（16 类 / 202 函数）、启动冒烟日志（存活 + stderr 无 QML 报错）、三主题 × 三分辨率截图、当前依赖版本与 SHA256 清单；
  3. 《不碰区清单》书面化：全屏安全条与最低安全集、`PLANMAP_SITL_CONTROLS` 门禁、Theme 令牌单一真相、`LockedDiskCache` 线程模型、共享瓦片缓存实例。
- **验证方式**：tag 存在且指向已构建通过的提交；证据包可复现（同一台 Windows 机重跑得到同口径 Totals）；不碰区清单经架构师签字。
- **环境**：git/文档部分**本环境可做**；Totals、截图、依赖 SHA256 **必须 Windows**。
- **退出判据**：后续任一批次出问题时，能用基线证据在 1 小时内判定"是否由本批次引入"。

#### B1　构建门禁（P0-4）

- **交付物**
  1. 三份脚本的工具链路径改为参数/环境变量（默认值可仍指向 `D:\Qt`，但可覆盖）；
  2. `PlanMap.pro` 的 `-ldwmapi` 补 `win32:` 守卫（`framelesshelper` 同步条件编译）；
  3. 新增 `tools\lint.ps1`（qmllint 批量 + 退出码），并入 AGENTS.md 的验证步骤；
  4. Windows CI（构建 + 全量 QtTest + qmllint），MR 必过。
- **验证方式**：CI 首次绿灯；换一台不同盘符的 Windows 机能一次构建成功；`qmllint` 失败能让 CI 变红（故意造一个语法错误验证门禁有效）。
- **环境**：`.pro` 守卫、脚本文本**本环境可静态审查**（`grep 'D:\\Qt' tools/*.ps1` 应为 0，除默认值处）；**脚本可执行性与 CI 必须 Windows**（本环境连 pwsh 都没有，无法做 PowerShell 语法解析）。
- **退出判据**：新人照 README 在任意路径安装 Qt 后一次通过；不再需要人工记得跑 qmllint。

#### B2　依赖固化（P0-5）

- **交付物**
  1. 依赖清单文件（FFmpeg 版本 + 7 个 DLL、OpenSSL 1.1.1w 两 DLL 的 SHA256），配套一键校验脚本；
  2. `HAVE_FFMPEG` / `HAVE_MAVLINK` 缺失时的行为显式化：构建输出醒目警告 + 测试断言"降级已明示"，不再静默；
  3. CI 固定使用完整依赖，禁止降级构建进入绿灯。
- **验证方式**：同一 commit 在两台机器（含 CI）上得到**相同的测试用例数**；移除 ffmpeg 目录后构建仍成功但测试显式 SKIP 并在日志首行说明。
- **环境**：**必须 Windows**（需要真实 DLL 计算哈希、需要构建）。清单文本结构本环境可写，但无法校验真实文件。
- **退出判据**："同 commit 不同结果"不再出现。

#### B3　测试解耦（P0-2）

- **交付物**：`tst_mapqml.cpp` 中 324 处 `source.contains` 分级处理——
  - **迁移**为行为断言（加载组件 → 断言属性/信号/可见性/几何），覆盖 ≥ 主界面与设置页的关键交互；
  - **保留**为文本断言的仅限"禁止回归项"（禁用色值黑名单、退役文件不得复活）；
  - 建立一条元规则断言：`main.qml` 内移动/重排代码不应导致契约测试失败。
- **验证方式**：做一次"无害搬迁实验"——把 `main.qml` 中任一函数上下移动 50 行，全量测试仍绿；同时故意改坏一个绑定，测试必须变红（证明不是空断言）。
- **环境**：**必须 Windows**（QtTest 运行；本环境无 Qt，无法执行）。
- **退出判据**：搬迁实验通过 + 注入缺陷实验变红，两者同时成立。

#### B4　安全断言先行（P1-8）

- **交付物**：全屏三态（地图全屏 / 视频全屏 / 互换）下对 `fullscreenSafetyBar` 的运行时断言：`visible` 为真、承载告警文本与解锁状态、未被更高 `z` 覆盖且与顶栏不重叠。
- **验证方式**：断言在基线代码上通过；人为把安全条 `z` 降到 0 或挪出可视区，断言必须失败。
- **环境**：**必须 Windows**（QML 运行时探针；offscreen 平台可在 CI 跑，但仍需 Qt）。
- **退出判据**：B5 拆列后该断言仍绿，作为"安全集未被破坏"的机器证明。

#### B5　QML 拆分（P0-1）

- **交付物**：按块搬迁，**每块一个独立提交**：`MapView`（瓦片 + 航点 + 跟随）→ `TelemetryColumn` → `ControlPanel`（门禁 + 确认流）→ `VideoDock`（浮窗/停靠/全屏）→ `MissionEditor` → `Alarms` → 对话框。每块同步 `qmldir` + `qml.qrc`，并重跑 qmake。
- **验证方式**：每提交：全量测试绿 + 启动冒烟（存活、stderr 无 QML 报错）+ 三主题截图与基线逐张比对 + B4 安全断言绿。
- **环境**：**必须 Windows**。注意 qrc 内嵌 QML 改动后必须重建测试二进制，否则跑的是旧嵌入版本（假绿）。
- **退出判据**：`main.qml` 降到 ≤ 1500 行且只剩布局装配与跨块状态；154 个根成员降到可列举规模。

#### B6　规则与配置下沉（P0-3、P1-5、P1-7）

- **交付物**
  1. 告警规则下沉为可测单元（阈值集中常量、分级可审、历史 diff 有行为测试）；
  2. 航线编辑规则下沉（追加/重编号/删除/距离/ETA 有单测）；
  3. `AppSettings` 门面：18 键 + 6 环境变量的唯一声明处，含默认值、校验、版本号与迁移；`SettingsPage` 只读类型化接口。
- **验证方式**：阈值改动只需改一处（grep 断言）；坏 JSON / 缺键 / 旧版本键三种输入的迁移测试；设置项"保存后生效"的端到端断言。
- **环境**：**必须 Windows**。
- **退出判据**：安全规则不再只能被文本断言覆盖。

#### B7　C++ 收敛（P1-1、P1-2、P1-4、P1-9）

- **交付物**
  1. `CommandServiceBase`：门禁链 → 目标选择 → 发送（255/190 单一常量）→ ACK 匹配 → finish 收口；删除 `MissionControl::selectTargetVehicle` 死声明与四处内联重复；
  2. 瓦片模板单一真相（C++ 提供，QML 取用），域名判定与缓存策略同源；
  3. context property 迁 `qmlRegisterSingletonInstance`（分两批，先只读服务后带写服务）；
  4. 视频编排状态显式化为枚举状态机，补"重连退避""SDP 应用顺序"确定性测试。
- **验证方式**：71 项控制类测试全绿且行为不变；新增"三类门禁一致"参数化测试；瓦片离线包端到端（预下载 → 断网 → 仍出图）；视频状态机迁移前后用例等价。
- **环境**：**必须 Windows**（QtTest；视频真实解码路径还需 FFmpeg 就位）。
- **退出判据**：新增第四种控制类时不再复制骨架。

#### B8　工程卫生清理（P1-3、P2-1～P2-6）

- **交付物**：删除 `mainwindow.*` 与悬空 submodule 指针；`QT+=sql/positioning` 与无实现开关出 `.pro`；`ParameterControl`/`GeometryFileHandler` 二选一（接线或标注）；`.gitignore` 与已跟踪文件对齐；文档去重并补断链；日志过滤改为按消息类型/上下文；删死分支；构建与部署输出目录分离。
- **验证方式**：`grep` 静态断言（被删符号零引用）、`git ls-files` 校验、构建通过 + 测试数不变、部署目录独立后 `-Purge` 不再影响运行时。
- **环境**：静态部分**本环境可做**（grep/git）；构建与部署验证**必须 Windows**。
- **退出判据**：新人读 README 不再误判技术栈与能力边界。

---

### 2.4 环境可验证性对照表

| 验证动作 | 本环境（Linux，无 Qt/pwsh/g++） | 需目标 Windows 机 |
|---|---|---|
| `grep`/`git` 静态校验（行数、零引用、tag、跟踪状态） | ✅ 可执行 | — |
| 文档与 `.gitignore`/`.pro` 文本审查 | ✅ 可执行 | — |
| `.pro` 的 `win32:` 守卫存在性 | ✅ 可静态确认 | 需 Windows 确认实际构建通过 |
| 依赖 SHA256 清单生成 | ❌ | ✅ 需真实 DLL |
| PowerShell 脚本语法与执行 | ❌（无 pwsh） | ✅ |
| `qmllint` | ❌（无 qmllint） | ✅ |
| `qmake` + `mingw32-make` 构建 | ❌ | ✅ |
| 全量 QtTest（`planmap_tests.exe`） | ❌ | ✅ |
| 启动冒烟（存活 + stderr 无 QML 报错） | ❌ | ✅（且需 DWM/Win32） |
| 三主题截图基线比对 | ❌ | ✅ |
| `windeployqt` / `deploy.ps1` 自检 | ❌ | ✅ |
| SITL 端到端（控制/任务/参数） | ❌ | ✅ 还需 Ubuntu VM + mavproxy |
| CI runner 建立与跑通 | ❌ | ✅ Windows runner |
| 视频真实解码路径 | ❌ | ✅ 需 FFmpeg DLL 就位 |

**结论**：本环境只能承担"文本级与版本控制级的静态验收"（B0 文档部分、B1 文本审查、B8 静态清理）。**B2～B7 的全部退出判据都必须在 Windows 机执行**——这也是为什么 B1（构建门禁 + CI）必须先于所有结构改造：没有那台机器上的自动化，后续每一批的"已完成"都只是口头承诺。

---

### 2.5 里程碑视图（按交付节奏，非时间估算）

| 里程碑 | 完成批次 | 达成状态 |
|---|---|---|
| M1 可信基线 | B0 | 能证明"没改坏" |
| M2 自动门禁 | B1 + B2 | 每笔改动都有机器裁决 |
| M3 可重构底座 | B3 + B4 | 可以安全动 `main.qml` |
| M4 结构收敛 | B5 + B6 + B7 | 单体拆解、规则下沉、重复消除 |
| M5 债务清偿 | B8 | 范围与文档不再误导 |

---

## 附：清单与批次的对应校验

- 问题编号全覆盖：P0-1～P0-5、P1-1～P1-9、P2-1～P2-6 共 20 条，全部出现在 2.2 总表；
- 每个批次都有主责角色（架构师 / 开发工程师 / QML 开发工程师 / 测试工程师 / 构建工程师之一为主责）；
- 每个批次都给出可观测的退出判据，且判据不依赖"看起来正常"这类主观判断。
