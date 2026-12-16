# PlanMap 开发环境准备（Windows）

> 目标：任何一位成员在一台干净的 Windows x64 机器上，照本文做完就能**复现同一份构建**，
> 并且用一条命令自证"我这台机器是齐的"。
> 构建流程与门禁规则见 [build-baseline.md](build-baseline.md)；本文只管"机器层面要装什么、怎么配、怎么验"。

## 0. 30 秒上手

```powershell
# 1) 装 Qt 5.12.12（mingw73_64）+ MinGW 7.3（见第 2 节），把路径写进环境变量（见第 3 节）
# 2) 自检：逐项 PASS/WARN/FAIL + 修复建议，退出码 0 才算可用
pwsh -NoProfile -File tools\check-env.ps1

# 3) 门禁：qmllint → 构建 → 全量测试
pwsh -NoProfile -File tools\gate.ps1
```

`check-env.ps1` 是**只读**脚本：不装东西、不改配置、不构建，可以随时反复跑。

## 1. 版本要求

| 组件 | 版本（基线） | 是否必需 | 说明 |
|---|---|---|---|
| Windows | 10 / 11，x64 | 必需 | 工程只支持 Windows 目标（DWM 无边框、硬件解码路径） |
| Qt | **5.12.12**，套件 `mingw73_64` | 必需 | MSVC 套件不可用：FFmpeg 用的是 MinGW 导入库（`.dll.a`）；`check-env` 用 `QMAKE_XSPEC=win32-g++` 判定 |
| MinGW | **7.3.0 64-bit**（Qt 安装器 Tools 组件） | 必需 | 与 Qt 套件同源；`cc1plus` 依赖同目录运行库 DLL |
| PowerShell | **pwsh 7+** | 必需 | 5.1 会按 GBK 解析 UTF-8 脚本，直接语法报错（不是脚本坏了） |
| OpenSSL | **1.1.1h 及以上**，基线 **1.1.1w** | 必需（运行时） | 不参与编译，但缺了在线地图全白且无报错；见第 5 节 |
| FFmpeg | **5.1 及以上** 的 **win64-shared**（MinGW 版；基线 5.1，实测到 9.1） | 可选 | 缺失 = 视频无画面、测试少 4 项（AvDecoder 6→3、SrtReceiver 4→3；全量 232→228）；`check-env` 标 WARN。**4.4 及更早会被 `.pri` 直接拒绝**（`ch_layout`） |
| MAVLink 头 | ardupilotmega 方言 | 随仓库 | 在 `PlanMap\src\link\mavlink`，不需要单独安装 |
| Git | 任意近期版本 | 必需 | 拉仓库、看 diff、打 patch |

## 2. 获取方式

### 2.1 Qt 5.12.12 + MinGW 7.3（推荐：官方在线安装器）

1. 下载 Qt Online Installer，登录后选择 **Qt 5.12.12** → 勾选 **MinGW 7.3.0 64-bit**（套件名 `mingw73_64`）；
2. 在 Tools 里勾选 **MinGW 7.3.0 64-bit**（与上面是同一个组件，安装器会一并装到 `<QtBase>\Tools\mingw730_64`）；
3. 安装目录建议保持默认（`C:\Qt` 或 `D:\Qt`），非默认也可以用环境变量指过去（见第 3 节）。

安装完成后应存在：

```
<QtBase>\5.12.12\mingw73_64\bin\qmake.exe
<QtBase>\5.12.12\mingw73_64\bin\windeployqt.exe
<QtBase>\5.12.12\mingw73_64\bin\qmllint.exe
<QtBase>\Tools\mingw730_64\bin\g++.exe
<QtBase>\Tools\mingw730_64\bin\mingw32-make.exe
```

### 2.2 命令行安装（可选，适合脚本化/CI）

```powershell
python -m pip install aqtinstall
python -m aqt install-qt windows desktop 5.12.12 win64_mingw73 -O C:\Qt
python -m aqt install-tool windows desktop tools_mingw qt.tools.win64_mingw730 -O C:\Qt
```

> CI 里已在 `.github/workflows/build-gate.yml` 用 `jurplel/install-qt-action` 做了同样的事。

### 2.3 OpenSSL 1.1.1（运行时）

- 需要两个 DLL：`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`，**必须同版本配对**；
- **不要**用 1.0.2 的 `libeay32.dll` / `ssleay32.dll`（Qt 5.12.12 不认）；
- **必须 ≥ 1.1.1h**：更早的补丁版缺 CVE-2022-0778 等修复，而本项目用 TLS 拉远程瓦片，正落在攻击面上；
- 放到 `PlanMap\third_party\openssl\bin\`（推荐，随仓库分发），或自行指定目录（第 3 节）；
- **对外发布前必须换成可信来源，并记录版本号 + SHA256**（`tools\deploy.ps1` 会打印 SHA256）。

### 2.4 FFmpeg（可选，视频解码）

必须是 **MinGW 版共享库（shared）**，不要 MSVC 的 `.lib`，也不要 static。

```
PlanMap\third_party\ffmpeg\
├── include\libavcodec\avcodec.h 等   （libavcodec / libavformat / libavutil / libswscale）
├── lib\libavcodec.dll.a 等            （导入库；MinGW）
└── bin\avcodec-*.dll 等               （运行时 DLL，需拷到 PlanMap.exe 同级）
```

**版本要求：5.1 及以上**（基线 5.1；实测 9.1 亦可）。原因是 `src/video/avdecoder.cpp` 用了
`AVFrame::ch_layout`（FFmpeg 5.1 起才有），4.x 会在编译期报 "no member"。`planmap_deps.pri`
读 `include/libavcodec/version.h` 与 `libavutil/version.h` 的主版本号，低于 59 / 57 直接 `error()`。
二进制不入库（体积 + 许可），由每人自备。

## 3. 环境变量

所有变量都是**可选**的：不设时脚本按"参数 > 环境变量 > 约定目录 > 历史默认"回落。
多人机器配置不一致时，推荐统一设前两个。

| 变量 | 作用 | 不设时的回落 |
|---|---|---|
| `PLANMAP_QT_ROOT` | Qt 套件根目录（含 `bin\qmake.exe`） | `QTDIR` → `D:\Qt\5.12.12\mingw73_64` |
| `PLANMAP_MINGW_ROOT` | MinGW 根目录（含 `bin\mingw32-make.exe`） | 由 QtRoot 推导 `<QtBase>\Tools\mingw730_64` → `D:\Qt\Tools\mingw730_64` |
| `PLANMAP_OPENSSL_DIR` | 放两个 OpenSSL DLL 的目录 | 仓库内 `PlanMap\third_party\openssl\bin` |
| `PLANMAP_FFMPEG_DIR` | FFmpeg 根目录 | `PlanMap\third_party\ffmpeg` |
| `PLANMAP_MAVLINK_DIR` | MAVLink 头根目录 | `PlanMap\src\link\mavlink` |
| `PLANMAP_REQUIRE_FFMPEG` | `=1` 时 FFmpeg 缺失即构建失败（门禁口径） | 未设（允许降级） |
| `PLANMAP_ALLOW_MISSING_MAVLINK` | `=1` 时允许 MAVLink 缺失降级（只编骨架） | 未设（缺失即报错） |
| `PLANMAP_MAVLINK_SOURCE` | `sync-mavlink-headers.ps1` 的头文件来源 | 探测本机 `Z:` 映射，否则报错 |

设置示例（**当前窗口临时生效**）：

```powershell
$env:PLANMAP_QT_ROOT    = 'D:\Qt\5.12.12\mingw73_64'
$env:PLANMAP_MINGW_ROOT = 'D:\Qt\Tools\mingw730_64'
$env:PLANMAP_OPENSSL_DIR = 'D:\UAVControl\PlanMap\third_party\openssl\bin'
```

持久化（**新开窗口才生效**；`setx` 有 1024 字符长度限制，且不会清理旧值）：

```powershell
setx PLANMAP_QT_ROOT    'D:\Qt\5.12.12\mingw73_64'
setx PLANMAP_MINGW_ROOT 'D:\Qt\Tools\mingw730_64'
```

> 不要把 MinGW/Qt 的 `bin` 手工塞进系统 PATH 当唯一手段——脚本自己会按上面的规则前置 PATH，
> 手工改动反而容易造成"多个 Qt 混用"的隐性故障。系统 PATH 里若已有其他 Qt（Qt6/MSVC），
> 请确认它不会抢在脚本前置的路径之前。

## 4. 配置步骤（一次做完）

1. **装 Qt + MinGW**（第 2.1 节），确认 `<QtBase>\5.12.12\mingw73_64\bin\qmake.exe` 存在；
2. **装 pwsh 7**：`winget install Microsoft.PowerShell`（或 MSI 安装包），确认 `pwsh -v` 可用；
3. **拉仓库**，进入仓库根目录；
4. **设环境变量**（第 3 节，建议用 `setx` 持久化后重开终端）；
5. **放 OpenSSL 两个 DLL** 到 `PlanMap\third_party\openssl\bin\`；
6. **（可选）放 FFmpeg** 到 `PlanMap\third_party\ffmpeg\`（`include` + `lib` + `bin` 三件齐）；
7. **自检**：
   ```powershell
   pwsh -NoProfile -File tools\check-env.ps1
   ```
   期望：`FAIL=0`，退出码 `0`；FFmpeg 未装时 `C2` 为 WARN（可接受）。
8. **首次构建 + 部署 + 测试**：
   ```powershell
   pwsh -NoProfile -File tools\deploy.ps1 -OpenSslSource PlanMap\third_party\openssl\bin
   pwsh -NoProfile -File tools\run-tests.ps1
   ```
   （`deploy.ps1` 会顺带用 windeployqt 补齐 Qt 运行时，并真的启动一次应用做自检。）

## 5. 验证命令与预期

| 命令 | 预期 | 判据 |
|---|---|---|
| `pwsh -NoProfile -File tools\check-env.ps1` | 逐项 `[PASS]/[WARN]/[FAIL]`，末尾 `结果：PASS=n WARN=m FAIL=0 SKIP=k` | **退出码 0**（FAIL 数）；加 `-Strict` 时 WARN 也算失败 |
| `pwsh -NoProfile -File tools\check-env.ps1 -RequireFFmpeg` | 同上，但 FFmpeg 缺失为 FAIL | 发布口径自检 |
| `pwsh -NoProfile -File tools\verify-b1.ps1 -SkipBuild -SkipTests` | `结果：PASS=12 FAIL=0` | 退出码 0 |
| `pwsh -NoProfile -File tools\gate.ps1` | 三行 `PASS`（qmllint / build / tests），`B1 门禁通过` | 退出码 0 |
| `pwsh -NoProfile -File tools\run-tests.ps1` | `Totals` 落盘、退出码 = 失败数 | 0；FFmpeg 就位 232 项、缺失 228 项（2026-12-15 实测） |
| `pwsh -NoProfile -File tools\version.ps1` | 版本头 ↔ exe 版本一致，打印 SHA256 | 退出码 0（`-SourceOnly` 只读版本头） |

`check-env.ps1` 的检查项编号速查：

| 编号 | 检查 | FAIL 的后果 |
|---|---|---|
| A1–A3 | Windows x64 / 系统版本 / pwsh 7 | 无法构建或脚本无法解析 |
| B1–B6 | 工具链定位、qmake 5.12.12、kit=MinGW、g++ 7.3、mingw32-make、windeployqt | 构建/部署失败 |
| C1–C5 | 依赖快照（FFmpeg / MAVLink / QtSerialPort / 平台） | 功能集缺失或构建直接报错 |
| D1–D2 | OpenSSL 两个 DLL + 版本 ≥ 1.1.1h | 在线地图全白、deploy 拒绝 |
| E1–E2 | qml.qrc ↔ qml 目录一致性 | 运行时"找不到类型" |
| F1 | 构建/门禁脚本与工程文件齐备 | 检出或分支不对 |

加 `-JsonPath env.json` 可输出机器可读结果（贴给同事排查用）。
`-SkipHostCheck` 只用于**非 Windows 环境自测脚本逻辑**，真实开发机不要加。

## 6. 常见报错与处理

| 症状 | 原因 | 处理 |
|---|---|---|
| `PLANMAP-DEP\|FFMPEG\|ERROR\|version too old` | 装的 FFmpeg < 5.1（头里没有 `ch_layout`） | 换 5.1+ 的 win64-shared；或移除 `third_party\ffmpeg` 表示不使用视频解码 |
| `deploy.ps1` 报 "没有找到 OpenSSL ..." | 三个来源都没有（参数/环境变量/仓库内目录） | 把两个 DLL 放进 `PlanMap\third_party\openssl\bin`，或用 `-OpenSslSource` 指定；**不再有网盘兜底** |
| `pwsh` 跑 .ps1 报"语法错误" | 用了 Windows PowerShell 5.1（按 GBK 解析 UTF-8） | 改用 pwsh 7（第 2.1/第 4 节） |
| `找不到 qmake.exe：...` | 工具链路径不对 | `setx PLANMAP_QT_ROOT ...`，或用 `-QtRoot` 传参 |
| `g++ 退出码 1 且零输出` | MinGW 的 `bin` 不在 PATH，`cc1plus` 起不来 | 用 `tools\build.ps1` / `gate.ps1` 构建（脚本会前置 PATH），不要手工绕过 |
| `Cannot find -ldwmapi` / 链接一堆 undefined | 用错 Qt 套件（MSVC）或 FFmpeg 头库不匹配 | `check-env` 看 B3；装 `mingw73_64`，FFmpeg 用 MinGW 版 |
| 双击 exe 退出码 `0xC0000135` | 缺 Qt 运行时 DLL（没部署） | `tools\deploy.ps1`（或 `build.ps1 -Deploy`） |
| 地图全白、stderr 有 `TLS initialization failed` | OpenSSL 缺失/过老/只放了一个 | 按第 2.3 节放两个同版本 DLL，`deploy.ps1` 会校验版本 |
| 启动日志 `[SSL] supportsSsl = false` | 同上（OpenSSL 未生效） | 同上；确认 DLL 与 exe 同级 |
| `FFmpeg not found` / 视频无画面 | 未装 FFmpeg（可选） | 需要视频就按第 2.4 节装；不需要则忽略（check-env 标 WARN） |
| `PLANMAP-DEP\|FFMPEG\|ERROR\|incomplete install` | 只放了 `include\`，缺 `lib\`（有头无库） | 三件齐；或把整个目录移走表示"明确不用视频" |
| `PLANMAP-DEP\|MAVLINK\|ERROR` | MAVLink 头缺失（检出不全） | 重新拉取，或按 `PlanMap\src\link\mavlink\README.md` 同步 |
| `qmllint：找不到 qmllint.exe` | Qt 安装缺 qtdeclarative | 重装/补装 Qt 的 QML 组件 |
| 测试跑完控制台没输出 | QtTest stdout 被吞（本环境已知） | 看 `-o` 落盘文件；`run-tests.ps1` 已处理 |
| `setx` 设置了变量但脚本读不到 | `setx` 只对新进程生效 | 关掉并重开终端 |

## 7. 团队成员统一配置清单（交接用）

- [ ] Qt 5.12.12 `mingw73_64` + MinGW 7.3.0 已装（`check-env` B1–B6 全 PASS）
- [ ] pwsh 7 已装（A3 PASS）
- [ ] `PLANMAP_QT_ROOT` / `PLANMAP_MINGW_ROOT` 已设（同一台机器的路径写进团队清单）
- [ ] OpenSSL 两个 DLL 已放入 `PlanMap\third_party\openssl\bin`（D1 PASS、D2 PASS/WARN）
- [ ] FFmpeg（可选）已装或**明确决定不装**（C2 为 PASS 或 WARN，不允许 ERROR）
- [ ] `tools\check-env.ps1` 退出码 0
- [ ] `tools\gate.ps1` 通过（本地 B1 门禁全绿）
- [ ] 记录一条证据：`build-release\build-info.txt`（依赖快照）贴到交接记录

## 8. 本文档与脚本的验证状态

- `tools\check-env.ps1` 已在**沙箱桩环境**（伪 qmake/MinGW/OpenSSL/FFmpeg）下自测：
  正常、FFmpeg 降级、FFmpeg 半装、OpenSSL 缺失、qrc 不一致等场景的判定与退出码均符合预期；
  并通过 PowerShell 语法解析。
- **未在真实 Windows 上验证**的部分：`VersionInfo.ProductVersion` 读取 OpenSSL 版本、
  `PROCESSOR_ARCHITECTURE`/`OSVersion` 的真实取值、`windeployqt` 实际存在性、`QMAKE_XSPEC` 的真实返回值。
  这些在目标机上首次运行 `check-env.ps1` 即可确认；若与文档不符，以脚本输出为准并更新本文件。
