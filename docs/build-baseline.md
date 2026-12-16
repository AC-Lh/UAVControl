# PlanMap 构建基线（B0）与构建门禁（B1）基础

> 适用范围：Windows x64 + Qt 5.12.12（qmake / MinGW 7.3.0 64-bit）。
> 本文只解决"能不能在任意一台开发机上复现同一份构建与同一份功能集"，不涉及业务代码与结构调整（那些属于后续 B 阶段）。

## 0. 一句话结论

构建配置里不再有写死的 `D:\Qt` 路径；可选的 FFmpeg / OpenSSL / MAVLink / QtSerialPort
缺失时**不再静默改变功能集**——每次构建都会打印"依赖状态"表，并落盘
`build-release\build-info.txt` / `build-tests\build-info.txt`。同一 commit 重建后比对这份文件，
即可判定功能集是否漂移。

## 1. 环境要求

| 依赖 | 版本 | 是否入库 | 获取方式 |
|---|---|---|---|
| Windows | x64（Win10/11） | — | — |
| Qt | 5.12.12 `mingw73_64` 套件 | 否 | Qt 在线安装器 5.12.12，勾选 MinGW 64-bit 套件 |
| MinGW | 7.3.0 64-bit（Qt 安装器 Tools 组件） | 否 | 同上 |
| PowerShell | **pwsh 7+** | — | 5.1 会按 GBK 解析 UTF-8 脚本，直接语法报错 |
| FFmpeg | **5.1 及以上** 的 **win64-shared** 包（MinGW 版；基线 5.1，实测到 9.1） | 否（体积大、许可独立） | 放 `PlanMap\third_party\ffmpeg\`（`include/` + `lib/` + `bin/`）；版本由 `.pri` 校验 |
| OpenSSL | 1.1.1 **h 及以上**（基线 1.1.1w） | 建议放 `PlanMap\third_party\openssl\bin\` | 两个 DLL：`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll` |
| MAVLink 头 | ardupilotmega 方言 | **是**（vendored） | `PlanMap\src\link\mavlink\`，由 `tools\sync-mavlink-headers.ps1` 同步 |

路径不再要求装在 `D:\Qt`：工具链位置由参数或环境变量给出（见 3.2）。

## 2. 改造前的构建流程梳理（B0 复现结果）

### 2.1 涉及的文件

| 文件 | 作用 | 改造前的问题 |
|---|---|---|
| `PlanMap\PlanMap.pro` | 应用工程（qmake/MinGW，Qt 5.12.12） | `exists()` 探测 FFmpeg / MAVLink，缺失只 `message()` 一行，构建照常成功 |
| `PlanMap\tests\tests.pro` | QtTest 单元测试工程 | 自己抄了一份 FFmpeg 探测，**与主工程口径不同**（主工程链 5 个 FFmpeg 库，测试链 4 个；MAVLink 完全没探测） |
| `tools\build.ps1` | qmake + mingw32-make，`-Clean/-Purge/-Deploy` | 硬编码 `D:\Qt\5.12.12\mingw73_64\bin`、`D:\Qt\Tools\mingw730_64\bin` |
| `tools\run-tests.ps1` | 全新构建测试并运行 | 同样的两处硬编码（第三份副本） |
| `tools\deploy.ps1` | windeployqt + OpenSSL + 启动自检 | 第三份硬编码；OpenSSL 默认来源写死 `D:\BaiduNetdisk\module\ImageViewer` |
| `PlanMap\PlanMap.rc` / `.manifest` | Windows 资源与清单 | 无问题 |
| `PlanMap\qml.qrc` | QML 资源清单 | 无问题 |

### 2.2 改造前的依赖判定（"静默降级"的确切位置）

| 依赖 | 判定位置 | 缺失时行为 | 后果 |
|---|---|---|---|
| FFmpeg | `PlanMap.pro` / `tests.pro` 的 `exists(include/libavcodec/avcodec.h)` | 只打印一行 `message`，`HAVE_FFMPEG` 不定义 | 视频只有协议栈没有画面；**测试少 4 项**（AvDecoder 6 → 3、SrtReceiver 4 → 3，全量 232 → 228）。两个工程判定口径还不一致 |
| FFmpeg 半装（有头无库） | 同上 | 判定"有"，照常编译 | 头文件检查通过、链接期才炸（undefined reference），错误信息与依赖无关 |
| MAVLink 头 | 两个 `.pro` 各自 `exists()` | 主工程降级为"无遥测"，测试工程直接编译失败 | 可能产出一个"能启动但收不到任何车"的地面站 |
| OpenSSL | **没有构建期判定**，只在 `deploy.ps1` 里校验运行时 | 构建成功，部署可能失败/跳过 | 应用能启动但在线地图全白，且无报错（只有 main.cpp 的 `[SSL]` 日志能看出来） |
| QtSerialPort | `qtHaveModule()` | `message()` 后降级 | 串口链路能力随 Qt 安装内容漂移，无记录 |

**这就是"同一 commit、功能集与测试用例数漂移"的根因**：功能集由"这台机器碰巧装了什么"决定，
且没有任何一处输出把结论固化下来。

## 3. 改造后：参数化与显式降级

### 3.1 新增 `PlanMap\planmap_deps.pri`（依赖探测单一真相）

两个 `.pro` 都 `include` 它，因此应用与测试对同一台机器必然得出同一份结论。
它输出三件事：

1. `HAVE_FFMPEG` / `HAVE_MAVLINK` 宏、`INCLUDEPATH`、`LIBS`（行为与改造前一致）；
2. 每条依赖一行机器可读报告，形如 `PLANMAP-DEP|<名字>|<状态>|<细节>`；
3. 状态语义（三档，不再有"悄悄降级"）：

| 状态 | 含义 | 构建结果 |
|---|---|---|
| `OK` | 依赖齐备，功能开启 | 继续 |
| `DEGRADED` | 可选依赖未安装 → **明确降级**，功能关闭 | 继续，但 `warning` 显眼提示 |
| `ERROR` | 半装状态 / 本应存在却缺失 / 门禁要求未满足 | `error()` 立即终止 |

各依赖的判定规则：

| 依赖 | OK | DEGRADED | ERROR |
|---|---|---|---|
| FFmpeg | 4 个头文件 + 导入库（`lib*.dll.a` / `lib*.a` / `*.lib`）都在 | 整个目录不存在（= 没装） | 有头无库等半装状态；或 `PLANMAP_REQUIRE_FFMPEG=1` 时缺失 |
| MAVLink | `src/link/mavlink/common/mavlink.h` 存在 | 仅当 `PLANMAP_ALLOW_MISSING_MAVLINK=1`（骨架构建） | 默认：头文件缺失（仓库自带，缺失=checkout 不完整） |
| OpenSSL | `third_party/openssl/bin` 下两个 DLL 都在 | 未备（只影响运行时在线地图） | 不会 ERROR（不参与编译） |
| QtSerialPort | `qtHaveModule(serialport)` 成立 | 该 Qt 安装没有此模块（串口链路关闭） | 不会 ERROR（属 Qt 安装内容） |

细节字段里刻意**不用分号**（qmake 把分号当语句分隔符），消息全为 ASCII（Windows 控制台按 GBK 解码）。

### 3.2 路径参数化

工具链与依赖路径的优先级（`tools\common.ps1` 统一实现，三份脚本不再各写一份）：

| 目标 | 1（最高） | 2 | 3 | 4（回退） |
|---|---|---|---|---|
| Qt kit | `-QtRoot` 参数 | `PLANMAP_QT_ROOT` | `QTDIR` | `D:\Qt\5.12.12\mingw73_64` |
| MinGW | `-MingwRoot` 参数 | `PLANMAP_MINGW_ROOT` | 由 QtRoot 推导 `<QtBase>\Tools\mingw730_64` | `D:\Qt\Tools\mingw730_64` |
| FFmpeg | `PLANMAP_FFMPEG_DIR` | 默认 `PlanMap\third_party\ffmpeg` | — | — |
| MAVLink | `PLANMAP_MAVLINK_DIR` | 默认 `PlanMap\src\link\mavlink` | — | — |
| OpenSSL | `-OpenSslSource` 参数 | `PLANMAP_OPENSSL_DIR` | 仓库内 `PlanMap\third_party\openssl\bin` | 开发期本机副本（告警） |

一条都没命中时脚本直接抛错，并在错误里列出**所有尝试过的来源**与设置方法，
不会再出现"MinGW 没进 PATH → g++ 退出码 1 且零输出"这种与代码无关的假故障。

脚本新增参数：

| 脚本 | 新增参数 | 用途 |
|---|---|---|
| `build.ps1` | `-QtRoot` `-MingwRoot` `-RequireFFmpeg` | 指定工具链；`-RequireFFmpeg` = 门禁口径（缺 FFmpeg 直接失败） |
| `run-tests.ps1` | `-QtRoot` `-MingwRoot` `-RequireFFmpeg` | 同上；避免"少跑 3 项还算全绿" |
| `deploy.ps1` | `-QtRoot` `-MingwRoot` `-OpenSslSource`（默认值改为解析式） | OpenSSL 来源优先取仓库内副本 |

### 3.3 构建报告 `build-info.txt`

`build.ps1` / `run-tests.ps1` 每次 qmake 后用 `planmap_deps.pri` 的输出生成：

```
# PlanMap build-info —— 自动生成，勿手改（B0 基线证据）
time        = 2026-12-15 16:00:00 +08:00
commit      = b721c44 (dirty)
project     = PlanMap/PlanMap.pro
config      = release
qmake       = 5.12.12
qt-root     = D:\Qt\5.12.12\mingw73_64
mingw-root  = D:\Qt\Tools\mingw730_64

PLANMAP-DEP|FFMPEG|OK|dir=...\third_party\ffmpeg,libs=avformat avcodec avutil swscale swresample
PLANMAP-DEP|MAVLINK|OK|dir=...\src\link\mavlink
PLANMAP-DEP|OPENSSL|DEGRADED|missing [...] ...
```

比对规则（B1 门禁）：**除 `time` 与 `commit` 外，同一 commit 在同一工具链上必须逐字一致**；
`DEGRADED` 行数变化即功能集漂移。`qmake.log`（同目录）保存了 qmake 的完整输出，失败时脚本会打印它。

## 4. 构建步骤（B0 基线命令序列）

```powershell
# 0) 可选：把工具链位置固化成环境变量，之后所有脚本自动生效
$env:PLANMAP_QT_ROOT    = 'D:\Qt\5.12.12\mingw73_64'
$env:PLANMAP_MINGW_ROOT = 'D:\Qt\Tools\mingw730_64'

# 1) 构建（也可用 -QtRoot/-MingwRoot 直接传，不依赖环境变量）
pwsh -NoProfile -File tools\build.ps1 -Config release
#    期望：末尾打印"依赖状态"表 + "构建成功：...\build-release\release\PlanMap.exe"
#    档案：build-release\build-info.txt、build-release\qmake.log

# 2) 部署（windeployqt + OpenSSL + 启动自检）
pwsh -NoProfile -File tools\deploy.ps1 -OpenSslSource PlanMap\third_party\openssl\bin
#    期望：进程存活、[SSL] supportsSsl = true、无 TLS initialization failed

# 3) 测试（默认全新构建，避免陈旧目标文件造成假绿）
pwsh -NoProfile -File tools\run-tests.ps1
#    期望：退出码 0（= 失败数）；档案 build-tests\build-info.txt
```

实测基线（2026-12-15，Wine + 官方 Windows Qt 5.12.12 / MinGW 7.3，见
[validation-report.md](validation-report.md)）：全量 **16 类**；FFmpeg 就位时 Totals 合计 **232** 项，
缺失时 **228** 项（AvDecoder 6 → 3、SrtReceiver 4 → 3）。数字落在 `build-tests\build-info.txt`
对应的依赖快照上，两者必须自洽。

## 5. 验证方法（含负向验证）

### 5.1 快速核对依赖矩阵（不需要编译器）

qmake 的 `-E` 只评估工程文件、不生成 Makefile，因此可以在不编译的情况下验证判定逻辑：

```powershell
# 在任意空目录执行；只关心输出里的 PLANMAP-DEP 行
D:\Qt\5.12.12\mingw73_64\bin\qmake.exe -E <仓库>\PlanMap\PlanMap.pro
D:\Qt\5.12.12\mingw73_64\bin\qmake.exe -E <仓库>\PlanMap\tests\tests.pro
```

两个工程输出的依赖行必须**完全一致**（FFmpeg / MAVLink / OpenSSL 三行；应用另多一行 SERIALPORT）。

### 5.2 负向验证清单（B1 门禁落地前必须逐条过）

| 场景 | 操作 | 期望 |
|---|---|---|
| FFmpeg 未安装（降级） | 临时把 `PlanMap\third_party\ffmpeg` 改名 | `warning` 出现 `PLANMAP-DEP\|FFMPEG\|DEGRADED`；构建继续；测试 AvDecoder 3 项、全量 228 |
| FFmpeg 缺失但要求必备 | 同上，加 `-RequireFFmpeg` | qmake `error()` 退出非 0；`build.ps1` 打印 qmake 日志并以非 0 退出 |
| FFmpeg 半装 | 只留 `include\`、删掉 `lib\*.dll.a` | `PLANMAP-DEP\|FFMPEG\|ERROR\|incomplete install`，构建立即失败（不再等到链接期） |
| MAVLink 头缺失 | 临时改名 `src\link\mavlink` | 默认 `ERROR`；加 `PLANMAP_ALLOW_MISSING_MAVLINK=1` 才降级为 `DEGRADED` |
| OpenSSL 未备 | 清空 `PlanMap\third_party\openssl\bin` | 构建期 `OPENSSL DEGRADED` 告警；`deploy.ps1` 报错并给出放置位置；显式给来源则成功 |
| OpenSSL 版本过旧 | 换成 1.1.1g | `deploy.ps1` 拒绝（CVE-2022-0778） |
| 工具链路径错误 | `-QtRoot Z:\nope` | 明确报错并列出所有尝试过的来源，不产生"g++ 零输出"式假故障 |
| 功能集漂移 | 同一 commit 前后两次构建比对 `build-info.txt` | 除 `time`/`commit` 外逐字一致 |

## 6. 已知限制

1. **本次改动只在本 Linux 沙箱做过静态验证**（见第 7 节）：没有 Windows/MinGW 目标机，
   未执行真实编译、未运行测试二进制、未做启动冒烟。**首次在目标机上必须跑 `tools\verify-b1.ps1` 与第 4 节命令。**
2. OpenSSL 版本校验依赖 Windows 文件版本信息（`VersionInfo.ProductVersion`），
   在非 Windows 环境无法验证；Linux 上该字段为空会按"版本无法识别"拒绝。
3. `PlanMap.pro` 的 `-ldwmapi` 已加 `win32:` 守卫（B1），工程仍只支持 Windows 目标——
   这是产品事实，非缺陷；非 win32 目标会在 qmake 阶段打出 `PLATFORM DEGRADED` 告警。
4. FFmpeg 运行期 DLL（`third_party\ffmpeg\bin\*.dll`）仍**不**由 `deploy.ps1` 拷贝，
   需人工放到 `PlanMap.exe` 同级；`deploy.ps1` 会检查 `Qt5Core.dll`、`platforms\qwindows.dll`、
   两个 OpenSSL DLL，但不检查 FFmpeg DLL。这是既有缺口，尚未处理。
5. `build-tests\` 默认每次清空；README 所说"历次验收日志证据"需自行另存。
6. CI 工作流已入库，但**尚未在 GitHub 上实跑过**（无法在本地验证 GitHub Actions 环境）；
   Qt 安装动作的版本号/工具包命名若与 runner 不符，属 CI 配置问题，按第 8.3 节调整。

## 7. 本次改动的验证状态（如实标注）

| 项目 | 状态 | 依据 |
|---|---|---|
| `planmap_deps.pri` 语法与依赖分支 | **已验证** | 用官方 Qt **5.12.12** 的 `qmake -E` 实跑 8 个场景全通过（含 OK/DEGRADED/ERROR/门禁/半装/缺 MAVLink/OpenSSL/全环境变量） |
| `PlanMap.pro`、`tests.pro` 解析未破坏 | **已验证** | 改造前后用同一 qmake 评估，二者都在同一处（该环境的 Qt 为缺失模块的最小安装）报同一个环境错误，我们的改动没有引入新错误 |
| `-ldwmapi` 的 `win32:` 守卫 | **已验证（静态）** | 真实 qmake 5.12.12 `-E` 通过；`verify-b1.ps1` B1 断言守卫存在且无裸写 |
| `tools\common.ps1` 工具链解析 / 报告解析 / build-info | **已验证** | pwsh 7.4.6 下 16 项断言全通过（优先级、推导、PATH 前置、状态解析、落盘、`-RequireFFmpeg` 透传） |
| `build.ps1` / `run-tests.ps1` / `deploy.ps1` 控制流 | **已验证（桩程序）** | 用桩 `qmake`/`mingw32-make`/`windeployqt` 跑通正常路径、`-RequireFFmpeg` 失败路径、工具链缺失报错、OpenSSL 来源缺失报错 |
| `tools\qmllint.ps1` 逻辑（枚举/退出码/汇总） | **已验证（桩 qmllint）** | 29 个 QML 文件逐个执行；桩返回 3 时脚本退出码为 29，全绿时为 0 |
| `tools\gate.ps1` 门禁编排 | **已验证（桩工具链）** | 全绿场景退出码 0 并生成 `gate-summary.txt`；qmllint 失败时其余步骤仍执行、退出码 1 |
| `tools\verify-b1.ps1` 自身 | **已验证** | 在 Linux + 桩工具链上 A–F 共 15 项断言全 PASS（退出码 0） |
| CI 工作流 YAML | **已验证（可解析）** | pyyaml 解析通过，7 个步骤；**未在 GitHub 上实跑** |
| 真实 qmllint 5.12 二进制在本沙箱的运行 | **未验证** | Qt 官方 Linux 包依赖系统 ICU 56，沙箱无该库；Windows 上不受影响 |
| 真实 Windows/MinGW 编译 | **已验证（Wine）** | 官方 Windows Qt 5.12.12 mingw73_64 + MinGW 7.3 在 Wine 下 qmake/mingw32-make 成功：应用 39 个编译单元、测试 63 个，产物 PlanMap.exe / planmap_tests.exe；原生 Windows 复跑仍建议（见 validation-report.md） |
| QtTest 全量与用例数（232 / 228） | **已验证** | Wine + 官方 Windows Qt 5.12.12/MinGW 7.3 真实构建并运行：16 类、232 全绿（FFmpeg 就位）/ 228 全绿（缺失） |
| `deploy.ps1` 启动自检、OpenSSL 版本校验 | **未验证** | 依赖 Windows 文件版本信息与真实 GUI 进程 |
| FFmpeg 真实链接（`-lav*`） | **已验证（Wine）** | gyan.dev win64-shared（FFmpeg 9.1）经 dlltool 生成 .dll.a 后链接成功，AvDecoder 6 项全过 |
| VERSIONINFO（发布产物可查询版本） | **已验证（windres + PE 解析）** | 真实 windres 在 shadow build 目录编译 `PlanMap.rc`（qmake 传 `--include-dir`）成功；链接探针 PE 后解析出 FileVersion=0.9.0、ProductVersion=0.9.0、FILEVERSION 0.9.0.0，manifest 资源同时在位 |
| FFmpeg 5.1 版本门禁 | **已验证（qmake -E）** | 伪造 5.1 头（含 `ch_layout`）→ `FFMPEG\|OK,min_version_satisfied=5.1`；伪造 4.4 头 → `ERROR` 并指出缺 `ch_layout` |
| `tools\version.ps1` | **部分验证** | `-SourceOnly`、缺产物（exit 2）、Linux 下读不到 PE 版本（exit 3）均符合预期；**exe 版本一致路径需在 Windows 上验证** |

## 8. B1 构建门禁（P0-4）

B0 解决的是"同一 commit 能不能复现同一份构建"；B1 解决的是"这份构建能不能被机器判定为通过"。
本批新增三个入口，都不改业务代码：

| 入口 | 作用 | 退出码 |
|---|---|---|
| `tools\qmllint.ps1` | 对 `PlanMap\qml\**\*.qml` 逐个跑 qmllint（AGENTS 要求的 QML 检查） | 失败文件数 |
| `tools\gate.ps1` | 门禁一条命令：qmllint → build → tests，逐步独立执行并汇总 | 失败步数 |
| `tools\verify-b1.ps1` | 本批改动的自证脚本：静态守卫 + qrc 一致性 + 依赖矩阵 + 构建/测试 | FAIL 数 |

### 8.1 平台守卫

`PlanMap.pro` 的 `LIBS += -ldwmapi` 已加 `win32:` 守卫（dwmapi 只在 Windows 存在，
否则非 Windows 目标会在链接期报 `cannot find -ldwmapi`，看起来像依赖问题）。
同时在非 win32 目标上输出一行 `PLANMAP-DEP|PLATFORM|DEGRADED|...`，
把"本工程只支持 Windows"这件事在 qmake 阶段就说清楚，而不是留到链接期。

### 8.2 qmllint 接入

- 文件清单取自**文件系统**而不是 `qml.qrc`：qrc 漏登记的文件更要被检查到；
  qrc 与目录集合的一致性由 `verify-b1.ps1` 的 C1 单独断言（当前 32 == 32）。
- 能力边界：qmllint 只查语法/绑定写法，**查不出跨模块未知类型与运行时 TypeError**，
  所以"qmllint 全绿 ≠ 能加载"，启动冒烟仍是最终裁决（AGENTS.md §3）。
- 失败时逐文件打印 qmllint 原始输出，并汇总失败清单。

### 8.4 发布可复现（版本 / 依赖来源 / 版本查询）

发布"不可复现"在本项目有三个具体来源，B1 之后逐个封死：

| 来源 | 现状 |
|---|---|
| 产物查不到版本 | `PlanMap\planmap_version.h` 是**唯一版本来源**，`PlanMap.rc` 的 VERSIONINFO 引用其宏（RC 内不写数字）。exe 的"属性 → 详细信息"可直接看到 FileVersion/ProductVersion |
| OpenSSL 来源因人而异 | `deploy.ps1` 只接受 参数 > `PLANMAP_OPENSSL_DIR` > 仓库内 `third_party\openssl\bin`；**已删除网盘目录兜底**，缺失即报错 |
| FFmpeg 版本因人而异 | `.pri` 读 `libavcodec/version.h` 与 `libavutil/version.h`，低于 5.1（59/57）直接 `error()`；`avdecoder.cpp` 依赖 5.1 的 `ch_layout` |

发布前必跑（三条都要 exit 0）：

```powershell
pwsh -NoProfile -File tools\gate.ps1 -Config release          # release 构建 + 全量测试 + qmllint
pwsh -NoProfile -File tools\version.ps1 -JsonPath build-release\version-info.json   # 版本一致 + SHA256
pwsh -NoProfile -File tools\verify-b1.ps1 -SkipBuild -SkipTests                     # 静态守卫/依赖矩阵
```

产物里可追溯的东西：`build-info.txt`（commit/version/工具链/依赖快照）、
`version-info.json`（版本 + SHA256）、`gate-summary.txt`（门禁结论）。

改版本号的唯一动作：改 `PlanMap\planmap_version.h` 三个数字，重新构建，再跑 `tools\version.ps1` 确认。

### 8.5 CI

新增 `.github/workflows/build-gate.yml`（Windows 2019 + `jurplel/install-qt-action@v4`
装 Qt 5.12.12 win64_mingw73 与 MinGW 7.3），步骤为：
导出工具链路径 → 环境自检 → `gate.ps1` → `verify-b1.ps1 -SkipBuild -SkipTests` → 归档证据
（`gate-summary.txt`、`gate-*.log`、两份 `build-info.txt`、`qmake.log`）。

CI 的已知边界（刻意写清楚，避免"CI 绿 = 什么都有"的误解）：

- **不加 `-RequireFFmpeg`**：FFmpeg 二进制不入库，CI 上必然是 FFmpeg 降级口径，
  测试比本地完整口径少 4 项（AvDecoder 6 → 3、SrtReceiver 4 → 3）。要 CI 也要求完整功能集，
  需先把 FFmpeg 预置到 `third_party\ffmpeg`（或走缓存/私有包），再给 gate 加 `-RequireFFmpeg`。
- **不跑 `deploy.ps1`**：它需要 OpenSSL DLL 与 GUI 会话，属目标机验收，不进 CI。

## 9. 下一步

1. 目标机上按第 4、5 节跑通一轮，把 `build-release\build-info.txt`、`build-tests\build-info.txt`
   与测试 `-o` 落盘文件一并作为 B1 基线证据归档。
2. 门禁命令固化为两档：
   - 本地/CI 常规：`pwsh -NoProfile -File tools\gate.ps1`
   - 发布口径：`pwsh -NoProfile -File tools\gate.ps1 -RequireFFmpeg`
3. 补齐 FFmpeg 运行期 DLL 的部署（`deploy.ps1`）与检查，消除第 6 节第 4 条缺口。
4. CI 首次跑通后，把 `windows-2019` 换成团队长期使用的镜像，并把构建耗时与缓存策略记录下来。

## 10. 交接信息（B0 + B1 + 环境预检）

- 分支：`trae/agent-2a092007f9a4061d`
- 提交（用 `git log --oneline` 看当前实际哈希，下列为写作时的结构）：
  - `feat: update workspace` —— 工作区快照，**已含 B0 构建参数化与 B1 构建门禁的全部改动**；
  - `feat(tools): 开发环境预检 check-env.ps1 + 环境准备文档 env-setup.md` —— 环境统一配置这一批。
- 补丁（仓库根，`git apply` 可直接应用，均做过 `git apply --check`）：
  - `b1-build-gate.patch` —— B1 构建门禁（平台守卫 / qmllint / gate / CI / 清理硬编码）；
  - `env-check.patch` —— 环境预检脚本与 `docs/env-setup.md`。
- 说明：B0 的改动因基线提交在当前仓库被压缩成快照提交而**没有独立 patch**，
  其文件级"改前 / 改后"完整记录在第 2、3 节；接收方若分支上没有 B0，
  以第 3 节为施工单落一遍，然后跑第 4 节命令即可。
- 接手后的第一条命令：
  ```powershell
  pwsh -NoProfile -File tools\check-env.ps1          # 环境预检：期望 FAIL=0、退出码 0
  pwsh -NoProfile -File tools\verify-b1.ps1          # 期望 退出码 0
  pwsh -NoProfile -File tools\gate.ps1               # 期望 B1 门禁通过
  ```
- 环境安装清单（版本、获取方式、环境变量、常见报错）见 [env-setup.md](env-setup.md)。
