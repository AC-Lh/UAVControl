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
| FFmpeg | 4.4 / 5.1 的 **win64-shared** 包（MinGW 版） | 否（体积大、许可独立） | 放 `PlanMap\third_party\ffmpeg\`（`include/` + `lib/` + `bin/`） |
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
| FFmpeg | `PlanMap.pro` / `tests.pro` 的 `exists(include/libavcodec/avcodec.h)` | 只打印一行 `message`，`HAVE_FFMPEG` 不定义 | 视频只有协议栈没有画面；**测试少 3 项**（AvDecoder 6 → 3，全量 214 → 211）。两个工程判定口径还不一致 |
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

基线参考值（FFmpeg 就位口径，来自 README 第 6 节）：全量 15 类、逐类 Totals 合计 **214** 项；
缺 FFmpeg 时 AvDecoder 3 项，合计 **211** 项。数字落在 `build-tests\build-info.txt` 对应的依赖快照上，
两者必须自洽。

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
| FFmpeg 未安装（降级） | 临时把 `PlanMap\third_party\ffmpeg` 改名 | `warning` 出现 `PLANMAP-DEP\|FFMPEG\|DEGRADED`；构建继续；测试 AvDecoder 3 项、全量 211 |
| FFmpeg 缺失但要求必备 | 同上，加 `-RequireFFmpeg` | qmake `error()` 退出非 0；`build.ps1` 打印 qmake 日志并以非 0 退出 |
| FFmpeg 半装 | 只留 `include\`、删掉 `lib\*.dll.a` | `PLANMAP-DEP\|FFMPEG\|ERROR\|incomplete install`，构建立即失败（不再等到链接期） |
| MAVLink 头缺失 | 临时改名 `src\link\mavlink` | 默认 `ERROR`；加 `PLANMAP_ALLOW_MISSING_MAVLINK=1` 才降级为 `DEGRADED` |
| OpenSSL 未备 | 清空 `PlanMap\third_party\openssl\bin` | 构建期 `OPENSSL DEGRADED` 告警；`deploy.ps1` 报错并给出放置位置；显式给来源则成功 |
| OpenSSL 版本过旧 | 换成 1.1.1g | `deploy.ps1` 拒绝（CVE-2022-0778） |
| 工具链路径错误 | `-QtRoot Z:\nope` | 明确报错并列出所有尝试过的来源，不产生"g++ 零输出"式假故障 |
| 功能集漂移 | 同一 commit 前后两次构建比对 `build-info.txt` | 除 `time`/`commit` 外逐字一致 |

## 6. 已知限制

1. **本次改动只在本 Linux 沙箱做过静态验证**（见第 7 节）：没有 Windows/MinGW 目标机，
   未执行真实编译、未运行测试二进制、未做启动冒烟。**首次在目标机上必须按第 4、5 节完整跑一遍。**
2. OpenSSL 版本校验依赖 Windows 文件版本信息（`VersionInfo.ProductVersion`），
   在非 Windows 环境无法验证；Linux 上该字段为空会按"版本无法识别"拒绝。
3. `PlanMap.pro` 的 `LIBS += -ldwmapi` 与 `win32:RC_FILE` 未加平台守卫，工程仍只能构建 Windows 目标
   （与改造前一致，属已知边界，不在 B0 范围内）。
4. FFmpeg 运行期 DLL（`third_party\ffmpeg\bin\*.dll`）仍**不**由 `deploy.ps1` 拷贝，
   需人工放到 `PlanMap.exe` 同级；`deploy.ps1` 会检查 `Qt5Core.dll`、`platforms\qwindows.dll`、
   两个 OpenSSL DLL，但不检查 FFmpeg DLL。这是既有缺口，留待 B1 一并处理。
5. `build-tests\` 默认每次清空；README 所说"历次验收日志证据"需自行另存。
6. 仍无 CI：`build-info.txt` + `-RequireFFmpeg` 已具备接入 CI 的最小条件（非 0 退出 + 可 diff 的档案）。

## 7. 本次改动的验证状态（如实标注）

| 项目 | 状态 | 依据 |
|---|---|---|
| `planmap_deps.pri` 语法与依赖分支 | **已验证** | 用官方 Qt **5.12.12** 的 `qmake -E` 实跑 8 个场景全通过（含 OK/DEGRADED/ERROR/门禁/半装/缺 MAVLink/OpenSSL/全环境变量） |
| `PlanMap.pro`、`tests.pro` 解析未破坏 | **已验证** | 改造前后用同一 qmake 评估，二者都在同一处（该环境的 Qt 为缺失模块的最小安装）报同一个环境错误，我们的改动没有引入新错误 |
| `tools\common.ps1` 工具链解析 / 报告解析 / build-info | **已验证** | pwsh 7.4.6 下 16 项断言全通过（优先级、推导、PATH 前置、状态解析、落盘、`-RequireFFmpeg` 透传） |
| `build.ps1` / `run-tests.ps1` / `deploy.ps1` 控制流 | **已验证（桩程序）** | 用桩 `qmake`/`mingw32-make`/`windeployqt` 跑通正常路径、`-RequireFFmpeg` 失败路径、工具链缺失报错、OpenSSL 来源缺失报错 |
| 真实 Windows/MinGW 编译 | **未验证** | 沙箱为 Linux，缺 Windows 工具链 |
| QtTest 全量与用例数（214 / 211） | **未验证** | 未构建测试二进制 |
| `deploy.ps1` 启动自检、OpenSSL 版本校验 | **未验证** | 依赖 Windows 文件版本信息与真实 GUI 进程 |
| FFmpeg 真实链接（`-lav*`） | **未验证** | 沙箱内用伪 FFmpeg 树验证的是判定逻辑，不是链接结果 |

## 8. 下一步（B1 构建门禁建议）

1. 目标机上按第 4、5 节跑通一轮，把 `build-release\build-info.txt`、`build-tests\build-info.txt`
   与测试 `-o` 落盘文件一并作为 B1 基线证据归档。
2. 门禁命令固化为两条：`build.ps1 -RequireFFmpeg` + `run-tests.ps1 -RequireFFmpeg`（非 0 即失败），
   并 diff `build-info.txt` 的依赖段。
3. 补齐 FFmpeg 运行期 DLL 的部署（`deploy.ps1`）与检查，消除第 6 节第 4 条缺口。
4. 有条件时上 CI（Windows runner + Qt 5.12.12 aqt 安装），直接复用上述两条命令。
