# PlanMap MAVLink 遥测链路 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 PlanMap 通过 UDP 接收 SITL 的 MAVLink 遥测，驱动姿态仪、罗盘、HUD、遥测面板与连接状态，使"SITL 与地面站建立连接"这件事可见、可验证。

**Architecture:** 四层单向下行：`MavlinkLink`（字节 ↔ 报文，持有 QUdpSocket 与 peer 学习）→ `VehicleRegistry`（按 sysid 路由）→ `VehicleState`（报文 → Q_PROPERTY + NOTIFY）→ QML 绑定。链路层不携带业务语义，状态层不接触 socket，因此两者都能脱离仿真机做单元测试。

**Tech Stack:** Qt 5.12.12 / MinGW-W64 7.3.0 / C++14 / qmake / QtTest / MAVLink v2 C 库（`ardupilotmega` 方言，vendored 自仿真机构建产物）

**依据规格：** [2026-09-30-planmap-mavlink-link-design.md](../specs/2026-09-30-planmap-mavlink-link-design.md)

**本计划的范围：** 仅**下行遥测**（规格第 1–4、6.1–6.2、7、9 节）。
上行指令（`CommandSender`）与航线上传/下载（`MissionTransfer`）见后续 Plan 2，其接口依赖本计划定稿的 `MavlinkLink` / `VehicleState`。

---

## 关键环境事实（动手前必读）

1. **编译必须先把 `D:\Qt\Tools\mingw730_64\bin` 放进 PATH。**
   否则 `cc1plus.exe` 因 `STATUS_DLL_NOT_FOUND`（`0xC0000135`）起不来，而 `g++` 表现为
   **退出码 1 且不打印任何错误**——会被误判成代码问题。Task 1 的 `build.ps1` / `run-tests.ps1` 已固化。
2. **MAVLink 头文件离线可得**，来自仿真机：`Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0\`
   （与 SITL 二进制同一次 mavgen 生成，严格同版本）。**不需要联网、不需要自己生成。**
3. **顶层方言必须用 `ardupilotmega`**：`MAV_CMD_COMPONENT_ARM_DISARM` 等 ArduPilot 指令不在 `common` 里。
4. **mavproxy 的 `--out` 用临时源端口且不监听 14550**（实测源端口每次运行都变）。
   所以 PlanMap 绑定 14550 被动收，并从入站报文**学习 peer**，上行发往该 peer。
5. 仓库**已在 Task 0 建立**：分支 `feature/mavlink-telemetry`（默认分支名是 `main` —— git 2.51 的默认，
   不再是 `master`）。所有任务在此分支提交，不要提交到默认分支。
6. **QtTest 的 `Totals` 会把每个测试类的 `initTestCase`/`cleanupTestCase` 计入**，
   所以通过数是「用例数 + 2 × 测试类数」。各步骤里写的 `Totals: N passed` 只是量级参考，
   **真正的判据是 `0 failed` 与退出码 0** —— 不要死抠 passed 的数字，
   写死数字在合并多个测试类之后必然对不上。
7. **多测试类共用一个可执行文件，用「类选择」而不是 QtTest 的位置过滤。**
   QtTest 5.12 的位置参数只匹配「测试函数名」；更糟的是，当可执行文件里有多个测试类时，
   **第一个不拥有该函数名的类会直接终止进程** —— 已实测：传第二个类的函数名时，第一个类的
   `qExec` 报 `Unknown test function` 并退出，第二个类根本没跑。因此本计划约定：
   - `main.cpp` 用环境变量 `PLANMAP_TEST_CLASS` 选择要跑的类（未设置 = 全部跑），
     并在选择器匹配不到任何类时打印可用类名并 `exit 1`，避免拼错类名被当成"通过"。
   - `run-tests.ps1` 暴露 `-Class` 与 `-Function`；`-Function` 只允许与 `-Class` 同时使用
     （位置过滤只有在单一类下才安全）。
   **每新增一个测试类只做三件事**：① 新建 `tst_<name>.h/.cpp`；② 在 `tests.pro` 的
   `HEADERS` / `SOURCES` 各加一行；③ 在 `main.cpp` 加一行
   `runClass<TestXxx>("TestXxx", argc, argv);`。后续任务里的"Modify `main.cpp`"即指第 ③ 步。
8. **测试必须默认全新构建。** 若源文件的 mtime 因"保持时间戳的还原"而**倒退**
   （本计划的故意失败注入步骤正是这种操作），`make` 会认为无需重编，于是**跑的是旧目标文件、
   报出假绿** —— 已实测复现：把源码改成必失败，`make` 只回 `Nothing to be done`，
   测试仍报 `0 failed`、退出码 0。所以 `run-tests.ps1` **默认先清空 `build-tests\` 再构建**
   （本项目全新构建仅约 11 秒），`-Incremental` 才复用目标文件。
   判据始终是 `0 failed` **且** 退出码 0，两者缺一不可。
9. **`build-release\<config>\` 不只是构建产物，它同时是 `windeployqt` 的部署目录。**
   构建（`tools\build.ps1`）与部署（`tools\deploy.ps1`）是**两件事**：
   - `-Clean` 只删构建产物（`*.o` / `moc_*` / `qrc_*` / `*.exe` / `Makefile*`），**安全**；
   - `-Purge` 会删除整个目录（连部署一起清空），**必须显式 `-Force`**，且之后必须重新 `deploy.ps1`。
   任何任务都**不得**运行 `-Purge`。验证构建之后请顺带确认部署仍在：
   `build-release\release` 应为 45 项左右，且含 `Qt5Core.dll`、`platforms\qwindows.dll`、
   `libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`。
   曾因整目录 `-Clean` 把部署删掉，应用以 `0xC0000135`（缺 `Qt5Core.dll`）完全打不开 ——
   所以 **"构建成功"不等于"软件能打开"**；后者由 `deploy.ps1` 的启动自检负责
   （进程存活 + `supportsSsl = true` + 无 `TLS initialization failed`）。

---

## 文件结构

| 文件 | 职责 |
|---|---|
| `.gitignore`（新建，仓库根） | 排除构建产物；**保留** `tools/sim/logs/*.log`（验收证据） |
| `tools/sync-mavlink-headers.ps1`（新建） | 从仿真机同步 MAVLink 头文件裁剪闭包 |
| `tools/build.ps1`（新建） | 设置 PATH → qmake → mingw32-make |
| `tools/run-tests.ps1`（新建） | 构建并运行单元测试 |
| `PlanMap/src/link/mavlink/**`（新建，vendored） | 第三方 MAVLink v2 C 库（344 文件 / 7.72 MB） |
| `PlanMap/src/link/mavlink/README.md`（新建） | 来源、版本、裁剪闭包、重新同步方法 |
| `PlanMap/src/link/mavlinkchannel.h`（新建） | 薄封装，集中 `#include <ardupilotmega/mavlink.h>` |
| `PlanMap/src/link/mavlinklink.{h,cpp}`（新建） | UDP 收发、报文解析、peer 学习、心跳与链路状态 |
| `PlanMap/src/core/vehiclestate.{h,cpp}`（新建） | 报文 → 状态属性（Q_PROPERTY + NOTIFY） |
| `PlanMap/src/core/vehicleregistry.{h,cpp}`（新建） | sysid → VehicleState 路由、`current` |
| `PlanMap/tests/tests.pro`、`main.cpp`、`tst_mavlinklink.cpp`、`tst_vehiclestate.cpp`（新建） | QtTest 单元测试 |
| `PlanMap/PlanMap.pro`（修改） | 加入新源文件 |
| `PlanMap/src/main.cpp`（修改） | 构造并注册 link/registry |
| `PlanMap/qml/main.qml`（修改） | 遥测绑定、连接指示灯 |
| `PlanMap/qml/components/AttitudeIndicator.qml`、`CompassGauge.qml`（修改） | 删除 `demoDrive` |

---

## Task 0: 建立版本控制

**Files:**
- Create: `.gitignore`
- Create: `docs/.gitkeep`（确保 docs 被纳入）

- [ ] **Step 1: 初始化仓库**

Run（在 `D:\UAVControl`）:
```powershell
git init
git config core.autocrlf false
```
Expected: `Initialized empty Git repository in D:/UAVControl/.git/`

> `core.autocrlf false` 是刻意的：`tools/sim/*.sh` 必须是 LF，否则部署到 Linux 会报
> `bad interpreter: /bin/bash^M`。部署脚本已做规范化，这里再加一道保险。

- [ ] **Step 2: 写 `.gitignore`**

创建 `D:\UAVControl\.gitignore`：
```gitignore
# ---- 构建产物 ----
build-release/
build-tests/
build-*/
*.o
*.obj
*.a
*.exe
*.dll
moc_*.cpp
qrc_*.cpp
ui_*.h
.qmake.stash
Makefile
Makefile.Debug
Makefile.Release

# ---- 日志（但保留仿真验收证据）----
*.log
!tools/sim/logs/*.log

# ---- 编辑器 / 系统 ----
.vscode/
.idea/
Thumbs.db
desktop.ini
```

- [ ] **Step 3: 检查将要纳入的文件（确认没有巨型二进制）**

Run:
```powershell
git add -A
git status --short | Measure-Object -Line
git ls-files --cached | Where-Object { $_ -match 'build-release' } | Measure-Object -Line
```
Expected: 第二条输出 `0`（构建产物已被排除）。
若第一条超过 2000 行，检查是否有意外目录被纳入。

- [ ] **Step 4: 首次提交**

Run:
```powershell
git commit -m "chore: 纳入版本控制（含仿真脚本与设计文档）"
git log --oneline
```
Expected: 一条提交记录；`git log --oneline` 输出 1 行。

---

## Task 1: vendored MAVLink 头文件 + 构建脚本

**Files:**
- Create: `tools/sync-mavlink-headers.ps1`
- Create: `tools/build.ps1`
- Create: `PlanMap/src/link/mavlink/**`（由脚本生成）
- Create: `PlanMap/src/link/mavlink/README.md`

- [ ] **Step 1: 写同步脚本**

创建 `D:\UAVControl\tools\sync-mavlink-headers.ps1`：
```powershell
<#
.SYNOPSIS
    从仿真机同步 MAVLink v2 C 库到 PlanMap/src/link/mavlink/。

.DESCRIPTION
    头文件来自 ArduPilot 构建 SITL 时的产物，与飞控二进制严格同版本，
    无需联网、无需自行运行 mavgen。

    只需"裁剪闭包"而非整棵树（实测 344 文件 / 7.72 MB，完整树 428 / 9.19 MB）：
      - 顶层 7 个 .h（mavlink_types.h / mavlink_helpers.h / checksum.h / protocol.h 等）
      - ardupilotmega（我们使用的顶层方言）
      - ardupilotmega 级联引用的兄弟方言：common / uAvionix / csAirLink / cubepilot / icarous / loweheiser
      - common 又需要 minimal 与 standard
    依赖闭包是实测得出的；若日后 ArduPilot 升级后编译报缺文件，把缺失的方言名加进
    $dialects 即可，或改用 -Full 同步整棵树。

.EXAMPLE
    .\sync-mavlink-headers.ps1
    .\sync-mavlink-headers.ps1 -Full
#>
[CmdletBinding()]
param(
    [string]$Source = 'Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0',
    [string]$Target = (Join-Path (Split-Path -Parent $PSScriptRoot) 'PlanMap\src\link\mavlink'),
    [switch]$Full
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Source)) {
    throw "找不到头文件来源：$Source`n请确认仿真机在运行且 Z: 盘已映射（net use Z: \\192.168.150.101\myshare）。"
}

$dialects = @('minimal', 'standard', 'common', 'ardupilotmega',
              'uAvionix', 'csAirLink', 'cubepilot', 'icarous', 'loweheiser')

Write-Host "来源：$Source"
Write-Host "目标：$Target"

if (Test-Path -LiteralPath $Target) {
    Write-Host "清空旧的头文件目录…"
    Remove-Item -LiteralPath $Target -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $Target | Out-Null

# 顶层头文件
Copy-Item -Path (Join-Path $Source '*.h') -Destination $Target -Force

if ($Full) {
    Copy-Item -Path (Join-Path $Source '*') -Destination $Target -Recurse -Force
    Write-Host "已同步完整树（-Full）"
} else {
    foreach ($d in $dialects) {
        $src = Join-Path $Source $d
        if (-not (Test-Path -LiteralPath $src)) { throw "缺少方言目录：$src" }
        Copy-Item -LiteralPath $src -Destination $Target -Recurse -Force
    }
    Write-Host "已同步裁剪闭包：$($dialects -join ', ')"
}

$files = Get-ChildItem -LiteralPath $Target -Recurse -File
$mb = [Math]::Round(($files | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
Write-Host "完成：$($files.Count) 个文件 / $mb MB"

# 关键文件校验
$need = Join-Path $Target 'ardupilotmega\mavlink.h'
if (-not (Test-Path -LiteralPath $need)) { throw "同步后缺少 $need" }
Write-Host "校验通过：ardupilotmega/mavlink.h 存在"
```

- [ ] **Step 2: 运行同步脚本**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\sync-mavlink-headers.ps1
```
Expected（数字可能略有出入，量级应一致）：
```
完成：344 个文件 / 7.72 MB
校验通过：ardupilotmega/mavlink.h 存在
```

- [ ] **Step 3: 写来源说明**

创建 `D:\UAVControl\PlanMap\src\link\mavlink\README.md`：
```markdown
# MAVLink v2 C 库（vendored，请勿手工编辑）

本目录是**第三方生成代码的副本**，不要手工修改。改动会在下次同步时被覆盖。

## 来源

- 来源路径：仿真机 `192.168.150.101` 的
  `/home/yxh/ardupilot/build/sitl/libraries/GCS_MAVLink/include/mavlink/v2.0/`
  （Windows 侧即 `Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0\`）
- 由 ArduPilot 构建 SITL 时的 mavgen 生成，**与 SITL 二进制同版本**
- ArduPilot 提交：`665c0deeecd438c9a6bc5207790985d4c267d144`
  （`git describe` = `ArduPilot-4.6.0-beta1-8627-g665cdeeec`）
- mavlink 子模块：`71d925850d7ddb01d0e56defc1046f9d9d3bf8ae`（`1.0.12-560-g71d92585`）
- 线协议版本：`MAVLINK_WIRE_PROTOCOL_VERSION` = `"2.0"`
- 生成时间戳：`MAVLINK_BUILD_DATE` = `"Fri Sep 18 2026"`

## 顶层方言

代码统一使用 **`ardupilotmega`**（`#include <ardupilotmega/mavlink.h>`），
不用 `common`：ArduPilot 专有指令（如 `MAV_CMD_COMPONENT_ARM_DISARM`）只在 `ardupilotmega` 中。

## 内容

裁剪闭包，344 个文件 / 7.72 MB：顶层 7 个头文件 +
`ardupilotmega`、`common`、`uAvionix`、`csAirLink`、`cubepilot`、`icarous`、`loweheiser`、
`minimal`、`standard`。完整树为 428 文件 / 9.19 MB。

## 重新同步

ArduPilot 升级后（或换了仿真机）执行：

```powershell
cd D:\UAVControl\tools
.\sync-mavlink-headers.ps1          # 裁剪闭包
.\sync-mavlink-headers.ps1 -Full    # 若报缺少方言，改同步整棵树
```

若编译报某个方言头文件缺失，把该方言名加入 `sync-mavlink-headers.ps1` 的 `$dialects` 数组。

## 许可

MAVLink 的 C 库由 mavlink 项目以 MIT 许可发布；本目录仅作原样副本使用。
```

- [ ] **Step 4: 写构建脚本**

创建 `D:\UAVControl\tools\build.ps1`：
```powershell
<#
.SYNOPSIS
    构建 PlanMap（qmake + mingw32-make）。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH。这一步不是可选项：
    MinGW 的 cc1plus.exe 依赖同目录下的运行库 DLL，缺了它 g++ 会以
    "退出码 1 + 零输出" 的方式静默失败，看起来像代码有错，实际是环境问题。

.EXAMPLE
    .\build.ps1                # release 构建
    .\build.ps1 -Clean         # 先清干净再构建
    .\build.ps1 -Config debug
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$Clean,
    [int]$Jobs = 0
)

$ErrorActionPreference = 'Stop'

$QtBin    = 'D:\Qt\5.12.12\mingw73_64\bin'
$MingwBin = 'D:\Qt\Tools\mingw730_64\bin'
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root    = Split-Path -Parent $PSScriptRoot
$projDir = Join-Path $root 'PlanMap'
$build   = Join-Path $root 'build-release'

if ($Clean -and (Test-Path -LiteralPath $build)) {
    Write-Host "清理 $build"
    Remove-Item -LiteralPath $build -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $build | Out-Null

if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }

Push-Location $build
try {
    Write-Host "[1/2] qmake（$Config）"
    & qmake.exe (Join-Path $projDir 'PlanMap.pro') "CONFIG+=$Config"
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }

    Write-Host "[2/2] mingw32-make -j$Jobs"
    & mingw32-make.exe "-j$Jobs"
    if ($LASTEXITCODE -ne 0) { throw "构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

$exe = Join-Path $build "release\PlanMap.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "构建结束但没有产物：$exe" }
Write-Host ""
Write-Host "构建成功：$exe"
```

> **产物目录随配置变化**：`CONFIG+=debug` 时 qmake 会把 `OBJECTS_DIR` 与 `DESTDIR` 设为 `debug`，
> 产物落在 `build-release\debug\PlanMap.exe`。上面的检查若硬编码 `release\`，debug 构建会
> **成功却抛"没有产物"**。正确写法是按 `$Config` 推导：
> ```powershell
> $sub = if ($Config -eq 'debug') { 'debug' } else { 'release' }
> $exe = Join-Path $build "$sub\PlanMap.exe"
> ```
> 并在改动后用 `.\build.ps1 -Config debug` **实际跑一次**确认（不能只靠推理）。

- [ ] **Step 5: 构建并确认 `HAVE_MAVLINK` 已生效**

> **Task 1b 修订（2026-10-03）**：本步骤原写 `build.ps1 -Clean`，而当时的 `-Clean` 会删除**整个**
> `build-release\` —— 那个目录同时是 `windeployqt` 的部署目录，删除后应用再也打不开（已实际发生）。
> 现在 `-Clean` 已改为**只删构建产物**，不再动部署的 DLL 与插件目录；要连部署一起清空必须
> `-Purge -Force`。部署本身请用 `tools\deploy.ps1`（见"关键环境事实 #9"）。下面的命令与判据仍然有效。

Run（在 `D:\UAVControl\tools`）:
```powershell
.\build.ps1 -Clean
```
Expected:
- 输出 **不含** `Project MESSAGE: MAVLink headers not found ... telemetry disabled (M3)`
  （这是本任务成功的关键判据：`PlanMap.pro` 探测到了 `common/mavlink.h`）
- 结尾输出 `构建成功：D:\UAVControl\build-release\release\PlanMap.exe`

> 注意：`PlanMap.pro:52` 探测的是 `$$MAVLINK_DIR/common/mavlink.h`。裁剪闭包含 `common`，
> 所以即使我们代码里用 `ardupilotmega`，该探测依旧成立。

- [ ] **Step 6: 提交**

Run（在 `D:\UAVControl`）:
```powershell
git add .gitignore tools/sync-mavlink-headers.ps1 tools/build.ps1 PlanMap/src/link/mavlink
git commit -m "build: vendored MAVLink v2 C 库并加入构建脚本"
```

---

## Task 2: 单元测试工程骨架

**Files:**
- Create: `PlanMap/src/link/mavlinkchannel.h`
- Create: `PlanMap/tests/tests.pro`
- Create: `PlanMap/tests/tst_smoke.h`
- Create: `PlanMap/tests/main.cpp`
- Create: `PlanMap/tests/tst_smoke.cpp`
- Create: `tools/run-tests.ps1`

> **为什么 `mavlinkchannel.h` 在 Task 2 而不是 Task 3 创建**：本任务的冒烟测试就是用来证明
> vendored 头文件真能用（能编译、常量对、报文能回环）。冒烟测试 `#include` 的正是这个薄封装头，
> 所以它必须与本任务同时出现 —— 否则 Task 2 无法编译。Task 3 只消费它，不再创建。

- [ ] **Step 1: 写 MAVLink 薄封装头与测试工程文件**

创建 `D:\UAVControl\PlanMap\src\link\mavlinkchannel.h`：
```cpp
#pragma once

// 集中 MAVLink 依赖的唯一入口。
// 用 ardupilotmega 而不是 common：ArduPilot 专有指令（如
// MAV_CMD_COMPONENT_ARM_DISARM）只在 ardupilotmega 方言中定义。
//
// 实测结论：多个翻译单元同时包含本头是安全的（库内辅助函数都是 static inline），
// 但仍集中在此处，便于日后更换方言或协议版本。
#include <ardupilotmega/mavlink.h>

#include <QMetaType>

// 让 mavlink_message_t 能进 Qt 的信号槽与 QSignalSpy（测试用）。
// 注意：Q_DECLARE_METATYPE 只提供**编译期**的类型 id；按名字解析
// （字符串 SIGNAL()/SLOT()、QML、QMetaObject::invokeMethod、QVariant 按名取类型）
// 还需要运行期 qRegisterMetaType —— 那一处放在 MavlinkLink 的构造函数里。
Q_DECLARE_METATYPE(mavlink_message_t)
```

创建 `D:\UAVControl\PlanMap\tests\tests.pro`：
```pro
# PlanMap 单元测试（QtTest，控制台程序）
QT += core network testlib
QT -= gui
CONFIG += console c++14
CONFIG -= app_bundle
TEMPLATE = app
TARGET = planmap_tests

INCLUDEPATH += $$PWD/../src
INCLUDEPATH += $$PWD/../src/link
INCLUDEPATH += $$PWD/../src/core
INCLUDEPATH += $$PWD/../src/link/mavlink

HEADERS += \
    tst_smoke.h \
    ../src/link/mavlinkchannel.h

SOURCES += \
    main.cpp \
    tst_smoke.cpp
```

- [ ] **Step 2: 写冒烟测试（先让它通过，确认工程能跑）**

创建 `D:\UAVControl\PlanMap\tests\tst_smoke.h`：
```cpp
#pragma once

#include <QObject>

class TestSmoke : public QObject
{
    Q_OBJECT
private slots:
    void mavlinkHeaderIsUsable();
    void heartbeatRoundTrips();
};
```

创建 `D:\UAVControl\PlanMap\tests\tst_smoke.cpp`：
```cpp
#include "tst_smoke.h"
#include "../src/link/mavlinkchannel.h"

#include <QtTest>

void TestSmoke::mavlinkHeaderIsUsable()
{
    // 验证用的是 ardupilotmega 方言：该指令只在 ardupilotmega 中定义
    QCOMPARE(static_cast<int>(MAV_CMD_COMPONENT_ARM_DISARM), 400);
    QCOMPARE(QString(MAVLINK_WIRE_PROTOCOL_VERSION), QStringLiteral("2.0"));
}

void TestSmoke::heartbeatRoundTrips()
{
    mavlink_message_t tx;
    const uint16_t len = mavlink_msg_heartbeat_pack(
        255, 190, &tx, MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID, 0, 0, 0);
    QVERIFY(len > 0);
    QCOMPARE(static_cast<int>(tx.msgid), 0);

    unsigned char buf[300];
    const uint16_t n = mavlink_msg_to_send_buffer(buf, &tx);

    // 注意：解析状态必须零初始化。mavlink_frame_char_buffer 会直接 switch
    // status->parse_state 而没有 default 分支，栈上的垃圾值会让每个字节都变成空操作，
    // QVERIFY(got) 就会随机失败。
    mavlink_message_t rx{};
    mavlink_status_t st{};
    bool got = false;
    for (uint16_t i = 0; i < n; ++i) {
        if (mavlink_parse_char(MAVLINK_COMM_0, buf[i], &rx, &st)) {
            got = true;
        }
    }
    QVERIFY(got);
    QCOMPARE(static_cast<int>(rx.msgid), 0);

    mavlink_heartbeat_t hb;
    mavlink_msg_heartbeat_decode(&rx, &hb);
    QCOMPARE(static_cast<int>(hb.type), static_cast<int>(MAV_TYPE_GCS));
    QCOMPARE(static_cast<int>(hb.autopilot), static_cast<int>(MAV_AUTOPILOT_INVALID));
}
```

创建 `D:\UAVControl\PlanMap\tests\main.cpp`：
```cpp
// 单一测试可执行文件里跑多个测试类：自定义 main，逐个调用 QTest::qExec。
// 这样不必为每个测试类建一个 .pro（保持文件少、构建快）。
//
// 为什么不用 QtTest 位置参数挑类/挑文件：位置参数只匹配「测试函数名」，而且在多类
// 可执行文件里，第一个不拥有该函数名的类会直接终止进程（实测：传第二个类的函数名时，
// 第一个类报 Unknown test function 并退出，第二个类根本没跑）。
// 所以改用环境变量 PLANMAP_TEST_CLASS 选类，未设置则全部跑。
#include <QtTest>

#include <cstdio>

#include "tst_smoke.h"

namespace {

int g_status = 0;      // 各测试类结果的按位或
int g_matched = 0;     // 被选中的类数
QString g_wantClass;   // 空 = 全部跑

template <typename T>
void runClass(const char *name, int argc, char **argv)
{
    if (!g_wantClass.isEmpty() && g_wantClass != QLatin1String(name)) {
        return;
    }
    ++g_matched;
    T tc;
    g_status |= QTest::qExec(&tc, argc, argv);
}

} // namespace

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    g_wantClass = QString::fromLocal8Bit(qgetenv("PLANMAP_TEST_CLASS"));

    runClass<TestSmoke>("TestSmoke", argc, argv);
    // 后续任务在此按同一形式追加：
    // runClass<TestMavlinkLink>("TestMavlinkLink", argc, argv);

    if (!g_wantClass.isEmpty() && g_matched == 0) {
        std::fprintf(stderr,
                     "Unknown test class: %s\n"
                     "Known classes are those registered in main.cpp via runClass<>().\n",
                     qPrintable(g_wantClass));
        return 1;
    }
    return g_status;
}
```

- [ ] **Step 3: 写测试运行脚本**

创建 `D:\UAVControl\tools\run-tests.ps1`：
```powershell
<#
.SYNOPSIS
    构建并运行 PlanMap 的单元测试。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH —— 编译与**运行**都需要它：
    编译期缺了它 cc1plus 起不来且 g++ 会静默退出 1；运行期缺了它，测试 exe 会因为
    找不到 Qt5Core.dll 直接以 0xC0000135 退出，而且没有任何输出。

    默认**先清空 build-tests\ 再全新构建**。这是刻意的：若源文件的 mtime 因
    "保持时间戳的还原"而倒退，make 会认为无需重编，于是跑的是旧目标文件、报出假绿
    （已实测）。本项目全新构建仅约 11 秒，不值得为省几秒冒这个风险。
    需要复用目标文件时用 -Incremental。

    不要用 QtTest 的位置参数挑类：多类可执行文件里，第一个不拥有该函数名的类会
    直接终止进程。请用 -Class / -Function。

.EXAMPLE
    .\run-tests.ps1
    .\run-tests.ps1 -Class TestSmoke
    .\run-tests.ps1 -Class TestSmoke -Function heartbeatRoundTrips
    .\run-tests.ps1 -Incremental
#>
[CmdletBinding()]
param(
    [string]$Class = '',
    [string]$Function = '',
    [switch]$Incremental
)

$ErrorActionPreference = 'Stop'

if ($Function -and -not $Class) {
    throw "-Function 必须与 -Class 同时使用：QtTest 的位置过滤在多类可执行文件里会终止进程。"
}

$QtBin    = 'D:\Qt\5.12.12\mingw73_64\bin'
$MingwBin = 'D:\Qt\Tools\mingw730_64\bin'
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root  = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build-tests'

# 默认全新构建，避免陈旧目标文件造成假绿
if (-not $Incremental -and (Test-Path -LiteralPath $build)) {
    Write-Host "清空 $build（默认全新构建；-Incremental 可复用目标文件）"
    Remove-Item -LiteralPath $build -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $build | Out-Null

Push-Location $build
try {
    & qmake.exe (Join-Path $root 'PlanMap\tests\tests.pro')
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }

    & mingw32-make.exe "-j$([Environment]::ProcessorCount)"
    if ($LASTEXITCODE -ne 0) { throw "测试构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

$exe = Join-Path $build 'release\planmap_tests.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "找不到测试可执行文件：$exe" }

if ($Class) {
    $env:PLANMAP_TEST_CLASS = $Class
} else {
    Remove-Item Env:\PLANMAP_TEST_CLASS -ErrorAction SilentlyContinue
}

$exeArgs = @()
if ($Function) { $exeArgs += $Function }

Write-Host ""
Write-Host "运行：$exe $($exeArgs -join ' ')   (PLANMAP_TEST_CLASS=$($Class))"
& $exe @exeArgs
exit $LASTEXITCODE
```

- [ ] **Step 4: 运行测试，确认骨架可用**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\run-tests.ps1
```
Expected:
```
********* Start testing of TestSmoke *********
PASS   : TestSmoke::mavlinkHeaderIsUsable()
PASS   : TestSmoke::heartbeatRoundTrips()
Totals: 2 passed, 0 failed, 0 skipped
```
退出码 0。

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/tests tools/run-tests.ps1
git commit -m "test: 加入 QtTest 测试工程与运行脚本"
```

---

## Task 3: MavlinkLink — 报文解析

**Files:**
- Modify: `PlanMap/src/link/mavlinkchannel.h`（Task 2 已创建；本任务只确认其内容，不改动）
- Create: `PlanMap/src/link/mavlinklink.h`
- Create: `PlanMap/src/link/mavlinklink.cpp`
- Create: `PlanMap/tests/tst_mavlinklink.h`
- Create: `PlanMap/tests/tst_mavlinklink.cpp`
- Modify: `PlanMap/tests/tests.pro`、`PlanMap/tests/main.cpp`

- [ ] **Step 1: 确认薄封装头已就位（不重复创建）**

`PlanMap/src/link/mavlinkchannel.h` 已在 **Task 2** 创建（本任务的测试也依赖它，故不能等到这里才建）。
只需确认内容如下；若与 Task 2 写下的内容不一致，停下来报告而不是自行改写：

```cpp
#pragma once

// 集中 MAVLink 依赖的唯一入口。
// 用 ardupilotmega 而不是 common：ArduPilot 专有指令（如
// MAV_CMD_COMPONENT_ARM_DISARM）只在 ardupilotmega 方言中定义。
//
// 实测结论：多个翻译单元同时包含本头是安全的（库内辅助函数都是 static inline），
// 但仍集中在此处，便于日后更换方言或协议版本。
#include <ardupilotmega/mavlink.h>

#include <QMetaType>

// 让 mavlink_message_t 能进 Qt 的信号槽与 QSignalSpy（测试用）。
// 注意：Q_DECLARE_METATYPE 只提供**编译期**的类型 id；按名字解析
// （字符串 SIGNAL()/SLOT()、QML、QMetaObject::invokeMethod、QVariant 按名取类型）
// 还需要运行期 qRegisterMetaType —— 那一处放在 MavlinkLink 的构造函数里。
Q_DECLARE_METATYPE(mavlink_message_t)
```

- [ ] **Step 2: 写失败的测试**

创建 `D:\UAVControl\PlanMap\tests\tst_mavlinklink.h`：
```cpp
#pragma once

#include <QObject>

class TestMavlinkLink : public QObject
{
    Q_OBJECT
private slots:
    void parsesSingleHeartbeat();
    void ignoresGarbageWithoutCountingAMessage();
};
```

创建 `D:\UAVControl\PlanMap\tests\tst_mavlinklink.cpp`：
```cpp
#include "tst_mavlinklink.h"
#include "mavlinkchannel.h"
#include "mavlinklink.h"

#include <QtTest>
#include <QSignalSpy>

namespace {

// 生成一条"飞控发来的"心跳
QByteArray makeVehicleHeartbeat()
{
    mavlink_message_t msg;
    mavlink_msg_heartbeat_pack(1, 1, &msg, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 6 /*RTL*/, 4);
    unsigned char buf[300];
    const uint16_t n = mavlink_msg_to_send_buffer(buf, &msg);
    return QByteArray(reinterpret_cast<const char *>(buf), n);
}

} // namespace

void TestMavlinkLink::parsesSingleHeartbeat()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 1);
    const auto msg = spy.at(0).at(0).value<mavlink_message_t>();
    QCOMPARE(static_cast<int>(msg.msgid), static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    QCOMPARE(static_cast<int>(msg.sysid), 1);

    mavlink_heartbeat_t hb;
    mavlink_msg_heartbeat_decode(&msg, &hb);
    QCOMPARE(static_cast<int>(hb.custom_mode), 6);
}

void TestMavlinkLink::ignoresGarbageWithoutCountingAMessage()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    link.handleDatagram(QByteArray("not a mavlink frame at all"),
                        QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 0);
}
```

- [ ] **Step 3: 把新测试挂进工程**

按"关键环境事实 #7"的三步走。**不要**改回裸的 `status |= qExec` 循环 —— 那会让 QtTest 的位置
过滤在多类可执行文件里直接终止进程（已实测）。

1. `PlanMap/tests/tests.pro`：`HEADERS` 追加两行 `tst_mavlinklink.h \` 与 `../src/link/mavlinklink.h`；
   `SOURCES` 追加两行 `tst_mavlinklink.cpp \` 与 `../src/link/mavlinklink.cpp`。
   **不要动已有的 4 行 `INCLUDEPATH`**（已含 `../src`、`../src/link`、`../src/core`、`../src/link/mavlink`）。
2. `PlanMap/tests/main.cpp`：加 `#include "tst_mavlinklink.h"`，并在 TestSmoke 那一行之后加一行
   `runClass<TestMavlinkLink>("TestMavlinkLink", argc, argv);`
3. 其余（类选择器、未知类名报错、退出码按位或）保持不变。

- [ ] **Step 4: 运行测试，确认失败**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\run-tests.ps1
```
Expected: 构建**失败**，报错类似
`fatal error: mavlinklink.h: No such file or directory`
（`MavlinkLink` 尚未实现——这正是我们要验证的失败。）

- [ ] **Step 5: 写最小实现**

创建 `D:\UAVControl\PlanMap\src\link\mavlinklink.h`：
```cpp
#pragma once

#include "mavlinkchannel.h"

#include <QElapsedTimer>
#include <QHostAddress>
#include <QObject>
#include <QString>

class QUdpSocket;
class QTimer;

// 链路层：只负责"字节 ↔ 报文"，不含任何业务语义（不知道什么是姿态、航点）。
// 上行一律发往从入站数据报学到的 peer —— mavproxy 的 --out 使用临时源端口
// 且不监听 14550，所以不能假定对端端口固定。
class MavlinkLink : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int linkState READ linkState NOTIFY linkStateChanged)
    Q_PROPERTY(QString peerText READ peerText NOTIFY peerChanged)

public:
    enum LinkState {
        Disconnected = 0, // 未监听
        Bound,            // 已绑定端口，尚无心跳
        Connected,        // 心跳正常
        Lost              // 曾经连上，心跳超时
    };
    Q_ENUM(LinkState)

    explicit MavlinkLink(QObject *parent = nullptr);
    ~MavlinkLink() override;

    // port = 0 时由系统分配（测试用）；返回是否绑定成功
    bool start(quint16 port = 14550);
    void stop();

    // 测试入口：直接喂入一个数据报，绕过 socket
    void handleDatagram(const QByteArray &data,
                        const QHostAddress &sender,
                        quint16 senderPort);

    // 已学到的 peer 的本地端口（测试用）
    quint16 localPort() const;

    LinkState linkState() const { return m_state; }
    QString peerText() const;
    quint32 lastMessageId() const { return m_lastMessageId; }

signals:
    void messageReceived(const mavlink_message_t &msg);
    void linkStateChanged(LinkState state);
    void peerChanged();

private slots:
    void onReadyRead();

private:
    void setLinkState(LinkState s);
    void rememberPeer(const QHostAddress &addr, quint16 port);

    QUdpSocket *m_socket = nullptr;
    mavlink_message_t m_rxMsg{};
    mavlink_status_t m_rxStatus{};
    QHostAddress m_peerAddress;
    quint16 m_peerPort = 0;
    bool m_hasPeer = false;
    LinkState m_state = Disconnected;
    quint32 m_lastMessageId = 0;
};
```

创建 `D:\UAVControl\PlanMap\src\link\mavlinklink.cpp`：
```cpp
#include "mavlinklink.h"

#include <QDebug>
#include <QNetworkDatagram>
#include <QUdpSocket>

MavlinkLink::MavlinkLink(QObject *parent)
    : QObject(parent)
{
    // 让 mavlink_message_t 能进信号槽（QSignalSpy 需要）
    qRegisterMetaType<mavlink_message_t>("mavlink_message_t");

    m_socket = new QUdpSocket(this);
    connect(m_socket, &QUdpSocket::readyRead, this, &MavlinkLink::onReadyRead);
}

MavlinkLink::~MavlinkLink()
{
    stop();
}

bool MavlinkLink::start(quint16 port)
{
    stop();

    const bool ok = m_socket->bind(QHostAddress::AnyIPv4, port,
                                   QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint);
    if (!ok) {
        qWarning() << "[MAVLink] bind failed on udp port" << port
                   << ":" << m_socket->errorString();
        setLinkState(Disconnected);
        return false;
    }

    setLinkState(Bound);
    qInfo() << "[MAVLink] listening on udp:0.0.0.0:" << m_socket->localPort();
    return true;
}

void MavlinkLink::stop()
{
    if (m_socket->state() == QAbstractSocket::BoundState) {
        m_socket->close();
    }
    m_hasPeer = false;
    m_peerAddress.clear();
    m_peerPort = 0;
    setLinkState(Disconnected);
}

quint16 MavlinkLink::localPort() const
{
    return m_socket->localPort();
}

QString MavlinkLink::peerText() const
{
    if (!m_hasPeer) {
        return QStringLiteral("—");
    }
    return QStringLiteral("%1:%2").arg(m_peerAddress.toString()).arg(m_peerPort);
}

void MavlinkLink::rememberPeer(const QHostAddress &addr, quint16 port)
{
    if (port == 0) {
        return;
    }
    if (m_hasPeer && m_peerAddress == addr && m_peerPort == port) {
        return;
    }
    m_peerAddress = addr;
    m_peerPort = port;
    m_hasPeer = true;
    qInfo() << "[MAVLink] peer learned:" << peerText();
    emit peerChanged();
}

void MavlinkLink::onReadyRead()
{
    while (m_socket->hasPendingDatagrams()) {
        const QNetworkDatagram dg = m_socket->receiveDatagram();
        handleDatagram(dg.data(), dg.senderAddress(), static_cast<quint16>(dg.senderPort()));
    }
}

void MavlinkLink::handleDatagram(const QByteArray &data,
                                 const QHostAddress &sender,
                                 quint16 senderPort)
{
    rememberPeer(sender, senderPort);

    for (int i = 0; i < data.size(); ++i) {
        const uint8_t byte = static_cast<uint8_t>(data.at(i));
        const uint8_t framing = mavlink_parse_char(MAVLINK_COMM_0, byte, &m_rxMsg, &m_rxStatus);

        if (framing == MAVLINK_FRAMING_OK) {
            m_lastMessageId = m_rxMsg.msgid;
            emit messageReceived(m_rxMsg);
        }
    }
}

void MavlinkLink::setLinkState(LinkState s)
{
    if (m_state == s) {
        return;
    }
    m_state = s;
    qInfo() << "[MAVLink] link state ->" << static_cast<int>(s);
    emit linkStateChanged(s);
}
```

- [ ] **Step 6: 运行测试，确认通过**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\run-tests.ps1
```
Expected: 两个新用例都 `PASS`，且 **`0 failed`、退出码 0**。
`Totals` 的数字会把每个测试类的 `initTestCase`/`cleanupTestCase` 计入，
所以按"关键环境事实 #6"，**不要死抠 passed 的数字**。

- [ ] **Step 7: 提交**

Run:
```powershell
git add PlanMap/src/link PlanMap/tests
git commit -m "feat(link): MavlinkLink 解析 MAVLink 报文"
```

---

## Task 4: MavlinkLink — 分包/粘包/坏包统计

**Files:**
- Modify: `PlanMap/src/link/mavlinklink.h`
- Modify: `PlanMap/src/link/mavlinklink.cpp`
- Modify: `PlanMap/tests/tst_mavlinklink.h`
- Modify: `PlanMap/tests/tst_mavlinklink.cpp`

- [ ] **Step 1: 写失败的测试**

在 `tst_mavlinklink.h` 的 `private slots:` 中追加：
```cpp
    void parsesByteByByteDelivery();
    void parsesTwoMessagesInOneDatagram();
    void countsDroppedFramesOnBadCrc();
```

在 `tst_mavlinklink.cpp` 中追加（放在 `ignoresGarbage...` 之后）：
```cpp
void TestMavlinkLink::parsesByteByByteDelivery()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    const QByteArray frame = makeVehicleHeartbeat();
    // UDP 不保证一次收到完整报文：逐字节喂，解析器必须能拼回来
    for (int i = 0; i < frame.size(); ++i) {
        link.handleDatagram(frame.mid(i, 1), QHostAddress::LocalHost, 40000);
    }

    QCOMPARE(spy.count(), 1);
}

void TestMavlinkLink::parsesTwoMessagesInOneDatagram()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    // 两个报文粘在一个数据报里
    link.handleDatagram(makeVehicleHeartbeat() + makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 2);
}

void TestMavlinkLink::countsDroppedFramesOnBadCrc()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    QByteArray frame = makeVehicleHeartbeat();
    frame[frame.size() - 1] = static_cast<char>(frame.at(frame.size() - 1) ^ 0xFF); // 破坏 CRC
    link.handleDatagram(frame, QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 0);
    QCOMPARE(link.packetsDropped(), 1ULL);
    QCOMPARE(link.packetsReceived(), 0ULL);
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`error: 'class MavlinkLink' has no member named 'packetsDropped'`

- [ ] **Step 3: 加计数器与统计信号**

在 `mavlinklink.h` 的 `Q_PROPERTY` 区追加：
```cpp
    Q_PROPERTY(qulonglong packetsReceived READ packetsReceived NOTIFY statisticsChanged)
    Q_PROPERTY(qulonglong packetsDropped READ packetsDropped NOTIFY statisticsChanged)
```

在 `public:` 区（`lastMessageId()` 之后）追加：
```cpp
    qulonglong packetsReceived() const { return m_packetsReceived; }
    qulonglong packetsDropped() const { return m_packetsDropped; }
```

在 `signals:` 区追加：
```cpp
    void statisticsChanged();
```

在 `private:` 成员区追加：
```cpp
    qulonglong m_packetsReceived = 0;
    qulonglong m_packetsDropped = 0;
```

> **不要加 `m_lastParseErrorCount`**（本计划早期版本有这一条，是错的）：见 Step 4 的库语义分析 ——
> `parse_error` 每次调用结束就被清零，根本不存在"累计值"。保存上一次计数不仅是死代码，
> 还会在清零边沿上虚增丢包数。

- [ ] **Step 4: 实现统计**

在 `mavlinklink.cpp` 中把 `handleDatagram` 的循环体替换为：

```cpp
    // 丢帧计数必须取自"通道状态"，**不能**取自传入的 m_rxStatus。
    // 已核对 vendored 库源码（行号对应 PlanMap/src/link/mavlink/mavlink_helpers.h）：
    //   1) 坏 CRC 时 mavlink_parse_char() 返回 0（:1026），返回值不可用；
    //   2) _mav_parse_error() 累加的是 mavlink_get_channel_status() 那一份（:1017），
    //      而我们传进去的 m_rxStatus.parse_error **恒为 0**（它只被写 packet_rx_drop_count，:863-871）；
    //   3) mavlink_frame_char_buffer() 在每次调用末尾把 parse_error 清零（:871），
    //      它是"本字节产生的错误数"而非累计值 —— 必须逐字节取走，不能做跨字节差值。
    mavlink_status_t *const chanStatus = mavlink_get_channel_status(MAVLINK_COMM_0);

    for (int i = 0; i < data.size(); ++i) {
        const uint8_t byte = static_cast<uint8_t>(data.at(i));
        const uint8_t framing = mavlink_parse_char(MAVLINK_COMM_0, byte, &m_rxMsg, &m_rxStatus);

        if (framing == MAVLINK_FRAMING_OK) {
            ++m_packetsReceived;
            m_lastMessageId = m_rxMsg.msgid;
            emit messageReceived(m_rxMsg);
            emit statisticsChanged();
        }

        if (chanStatus->parse_error != 0) {
            m_packetsDropped += chanStatus->parse_error;
            chanStatus->parse_error = 0; // 取走，避免同一错误被下一个字节重复计入
            emit statisticsChanged();
        }
    }
```

> **已知限制（留给多机任务）**：`MAVLINK_HELPER` 是 `static inline`（`protocol.h:82`），
> 而 `m_mavlink_status[]` 是**函数内静态**（`mavlink_helpers.h:33`），因此解析状态是**按翻译单元共享**的：
> 同一个进程里若有第二个 `MavlinkLink`（第二条 UDP 链路或串口链路），两个实例会共用写死的
> `MAVLINK_COMM_0` 并互相破坏分帧、共享丢包计数；`stop()` 也不重置解析状态，重启链路会残留半帧。
> 本阶段只有一条链路，故不阻塞；**将来加第二条链路时**，必须给每条链路分配独立通道
> （`MAVLINK_COMM_1` 起），或把解析状态从通道静态里搬出来。

- [ ] **Step 5: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected:
```
PASS   : TestMavlinkLink::parsesByteByByteDelivery()
PASS   : TestMavlinkLink::parsesTwoMessagesInOneDatagram()
PASS   : TestMavlinkLink::countsDroppedFramesOnBadCrc()
Totals: 7 passed, 0 failed, 0 skipped
```

- [ ] **Step 6: 提交**

Run:
```powershell
git add PlanMap/src/link PlanMap/tests
git commit -m "feat(link): 处理分包粘包并统计丢帧"
```

---

## Task 5: MavlinkLink — peer 学习与上行发送

**Files:**
- Modify: `PlanMap/src/link/mavlinklink.h`
- Modify: `PlanMap/src/link/mavlinklink.cpp`
- Modify: `PlanMap/tests/tst_mavlinklink.h`
- Modify: `PlanMap/tests/tst_mavlinklink.cpp`

- [ ] **Step 1: 写失败的测试**

在 `tst_mavlinklink.h` 的 `private slots:` 中追加：
```cpp
    void learnsPeerFromInboundDatagram();
    void sendsToLearnedPeerOverLoopback();
```

在 `tst_mavlinklink.cpp` 中追加：
```cpp
void TestMavlinkLink::learnsPeerFromInboundDatagram()
{
    MavlinkLink link;
    QSignalSpy peerSpy(&link, &MavlinkLink::peerChanged);

    QCOMPARE(link.peerText(), QStringLiteral("—"));
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress("192.168.150.101"), 44912);

    QCOMPARE(peerSpy.count(), 1);
    QCOMPARE(link.peerText(), QStringLiteral("192.168.150.101:44912"));
}

void TestMavlinkLink::sendsToLearnedPeerOverLoopback()
{
    // 模拟 mavproxy：一个绑在本地临时端口的 socket，先发后收
    QUdpSocket peer;
    QVERIFY(peer.bind(QHostAddress::LocalHost, 0));
    const quint16 peerPort = peer.localPort();

    MavlinkLink link;
    QVERIFY(link.start(0));                 // 系统分配端口
    const quint16 linkPort = link.localPort();
    QVERIFY(linkPort != 0);

    // 1) peer 先发心跳 -> link 学到 peer（地址 127.0.0.1、端口 peerPort）
    peer.writeDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, linkPort);
    QTRY_COMPARE_WITH_TIMEOUT(link.linkState(), MavlinkLink::Connected, 3000);
    QCOMPARE(link.peerText(),
             QStringLiteral("127.0.0.1:%1").arg(peerPort));

    // 2) link 回发一条心跳 -> peer 必须收到
    mavlink_message_t hb;
    mavlink_msg_heartbeat_pack(255, 190, &hb, MAV_TYPE_GCS,
                               MAV_AUTOPILOT_INVALID, 0, 0, 0);
    link.sendMessage(hb);

    QVERIFY(peer.waitForReadyRead(3000));
    const QNetworkDatagram dg = peer.receiveDatagram();
    QVERIFY(dg.data().size() > 0);

    // 解析状态必须零初始化（同 Task 2 的说明）：未初始化时 parse_state 可能是垃圾值，
    // 会让每个字节都变成空操作。
    mavlink_message_t rx{};
    mavlink_status_t st{};
    bool got = false;
    for (int i = 0; i < dg.data().size(); ++i) {
        if (mavlink_parse_char(MAVLINK_COMM_1,
                               static_cast<uint8_t>(dg.data().at(i)), &rx, &st)) {
            got = true;
        }
    }
    QVERIFY(got);
    QCOMPARE(static_cast<int>(rx.msgid), static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    QCOMPARE(static_cast<int>(rx.sysid), 255);
}
```

需要在 `tst_mavlinklink.cpp` 顶部补两个 include：
```cpp
#include <QUdpSocket>
#include <QNetworkDatagram>
```

> 该测试用 `MAVLINK_COMM_1` 解析，避免与 link 内部使用的 `MAVLINK_COMM_0` 状态串扰。

- [ ] **Step 2: 运行测试，确认失败**

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`error: 'class MavlinkLink' has no member named 'sendMessage'`

- [ ] **Step 3: 实现发送**

在 `mavlinklink.h` 的 `public:` 区（`handleDatagram` 之后）追加：
```cpp
    // 发往已学到的 peer；无 peer 时丢弃并发警告
    void sendMessage(const mavlink_message_t &msg);
```

在 `mavlinklink.cpp` 中 `handleDatagram` 之后追加：
```cpp
void MavlinkLink::sendMessage(const mavlink_message_t &msg)
{
    if (!m_hasPeer) {
        qWarning() << "[MAVLink] no peer learned yet, drop outgoing msgid" << msg.msgid;
        return;
    }
    if (m_socket->state() != QAbstractSocket::BoundState) {
        qWarning() << "[MAVLink] socket not bound, drop outgoing msgid" << msg.msgid;
        return;
    }

    unsigned char buf[MAVLINK_MAX_PACKET_LEN];
    const uint16_t n = mavlink_msg_to_send_buffer(buf, &msg);
    const qint64 written = m_socket->writeDatagram(
        reinterpret_cast<const char *>(buf), n, m_peerAddress, m_peerPort);
    if (written != n) {
        qWarning() << "[MAVLink] short write:" << written << "of" << n;
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected: 两个新用例都 `PASS`，且 **`0 failed`、退出码 0**（按"关键环境事实 #6"，不要死抠 passed 的数字）。

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/link PlanMap/tests
git commit -m "feat(link): peer 学习与上行发送"
```

---

## Task 6: MavlinkLink — 心跳与链路状态机

**Files:**
- Modify: `PlanMap/src/link/mavlinklink.h`
- Modify: `PlanMap/src/link/mavlinklink.cpp`
- Modify: `PlanMap/tests/tst_mavlinklink.h`
- Modify: `PlanMap/tests/tst_mavlinklink.cpp`

- [ ] **Step 1: 写失败的测试**

在 `tst_mavlinklink.h` 的 `private slots:` 中追加：
```cpp
    void heartbeatMakesLinkConnected();
    void linkGoesLostAfterHeartbeatTimeout();
```

在 `tst_mavlinklink.cpp` 中追加：
```cpp
void TestMavlinkLink::heartbeatMakesLinkConnected()
{
    MavlinkLink link;
    QVERIFY(link.start(0));
    QCOMPARE(link.linkState(), MavlinkLink::Bound);

    QSignalSpy spy(&link, &MavlinkLink::linkStateChanged);
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.linkState(), MavlinkLink::Connected);
}

void TestMavlinkLink::linkGoesLostAfterHeartbeatTimeout()
{
    MavlinkLink link;
    link.setHeartbeatTimeout(300);   // 缩短，便于测试
    QVERIFY(link.start(0));

    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);
    QCOMPARE(link.linkState(), MavlinkLink::Connected);

    // 不再喂心跳，等待超时检查触发
    QTRY_COMPARE_WITH_TIMEOUT(link.linkState(), MavlinkLink::Lost, 3000);
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`error: 'class MavlinkLink' has no member named 'setHeartbeatTimeout'`

- [ ] **Step 3: 实现心跳与状态机**

在 `mavlinklink.h` 的 `public:` 区追加：
```cpp
    // 测试可缩短；同时作为 GCS 侧心跳周期
    void setHeartbeatInterval(int ms);
    void setHeartbeatTimeout(int ms);
```

在 `mavlinklink.h` 的 `private slots:` 区追加：
```cpp
    void onHeartbeatTick();
    void onTimeoutCheck();
```

在 `mavlinklink.h` 的 `private:` 成员区追加：
```cpp
    QTimer *m_heartbeatTimer = nullptr;
    QTimer *m_timeoutTimer = nullptr;
    QElapsedTimer m_sinceLastHeartbeat;
    int m_heartbeatIntervalMs = 1000;
    int m_timeoutMs = 3000;
```

在 `mavlinklink.cpp` 顶部补 include：
```cpp
#include <QTimer>
```

在构造函数末尾追加：
```cpp
    m_heartbeatTimer = new QTimer(this);
    m_heartbeatTimer->setInterval(m_heartbeatIntervalMs);
    connect(m_heartbeatTimer, &QTimer::timeout, this, &MavlinkLink::onHeartbeatTick);

    m_timeoutTimer = new QTimer(this);
    m_timeoutTimer->setInterval(250);
    connect(m_timeoutTimer, &QTimer::timeout, this, &MavlinkLink::onTimeoutCheck);
```

在 `start()` 的 `setLinkState(Bound);` 之前插入：
```cpp
    m_sinceLastHeartbeat.start();
    m_heartbeatTimer->start();
    m_timeoutTimer->start();
```

在 `stop()` 的 `setLinkState(Disconnected);` 之前插入：
```cpp
    m_heartbeatTimer->stop();
    m_timeoutTimer->stop();
```

在 `handleDatagram` 中，把 `framing == MAVLINK_FRAMING_OK` 分支改为：
```cpp
        if (framing == MAVLINK_FRAMING_OK) {
            ++m_packetsReceived;
            m_lastMessageId = m_rxMsg.msgid;

            if (m_rxMsg.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
                m_sinceLastHeartbeat.restart();
                if (m_state != Connected) {
                    setLinkState(Connected);
                }
            }

            emit messageReceived(m_rxMsg);
            emit statisticsChanged();
        }
```

在 `setLinkState` 之后追加两个槽实现：
```cpp
void MavlinkLink::setHeartbeatInterval(int ms)
{
    m_heartbeatIntervalMs = qMax(50, ms);
    if (m_heartbeatTimer) {
        m_heartbeatTimer->setInterval(m_heartbeatIntervalMs);
    }
}

void MavlinkLink::setHeartbeatTimeout(int ms)
{
    m_timeoutMs = qMax(100, ms);
}

void MavlinkLink::onHeartbeatTick()
{
    // GCS 侧心跳：sysid 255 / compid 190 = MAV_COMP_ID_MISSIONPLANNER。
    // 让飞控与 mavproxy 知道有一个地面站在线。
    mavlink_message_t hb;
    mavlink_msg_heartbeat_pack(255, MAV_COMP_ID_MISSIONPLANNER, &hb,
                               MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID,
                               0, 0, 0);
    sendMessage(hb);
}

void MavlinkLink::onTimeoutCheck()
{
    if (m_state != Connected) {
        return;
    }
    if (m_sinceLastHeartbeat.isValid() && m_sinceLastHeartbeat.elapsed() > m_timeoutMs) {
        qWarning() << "[MAVLink] heartbeat timeout after"
                   << m_sinceLastHeartbeat.elapsed() << "ms";
        setLinkState(Lost);
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected: 两个新用例都 `PASS`，且 **`0 failed`、退出码 0**（同上，不要死抠 passed 的数字）。
注意 `linkGoesLostAfterHeartbeatTimeout` 依赖**定时器**：它用 `setHeartbeatTimeout(300)` 缩短窗口，
再由 250 ms 的超时检查定时器触发 `Lost`，所以用例内部必须用 `QTRY_COMPARE_WITH_TIMEOUT`（计划原文已如此），
不能用 `QCOMPARE` 立即断言。

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/link PlanMap/tests
git commit -m "feat(link): GCS 心跳与链路状态机"
```

---

## Task 7: VehicleState — 报文 → 状态属性

**Files:**
- Create: `PlanMap/src/core/vehiclestate.{h,cpp}`
- Create: `PlanMap/tests/tst_vehiclestate.{h,cpp}`
- Modify: `PlanMap/tests/tests.pro`、`PlanMap/tests/main.cpp`

- [ ] **Step 1: 写失败的测试**

创建 `D:\UAVControl\PlanMap\tests\tst_vehiclestate.h`：
```cpp
#pragma once

#include <QObject>

class TestVehicleState : public QObject
{
    Q_OBJECT
private slots:
    void attitudeUpdatesRollPitchYaw();
    void heartbeatUpdatesArmedModeAndType();
    void vfrHudUpdatesHeadingAndSpeed();
    void globalPositionUpdatesLatLonAlt();
    void batteryUpdatesFromBatteryStatus();
    void sysStatusAlsoProvidesVoltage();
    void gpsUpdatesFixAndSatellites();
    void homePositionSetsHome();
    void statustextFeedsLastMessage();
    void flightModeNameCoversArduCopter();
};
```

创建 `D:\UAVControl\PlanMap\tests\tst_vehiclestate.cpp`：
```cpp
#include "tst_vehiclestate.h"
#include "mavlinkchannel.h"
#include "vehiclestate.h"

#include <QtTest>
#include <cstring>

void TestVehicleState::attitudeUpdatesRollPitchYaw()
{
    VehicleState vs;
    mavlink_message_t m;
    mavlink_msg_attitude_pack(1, 1, &m, 12345, 0.30f, -0.10f, 1.57f, 0.0f, 0.0f, 0.0f);
    vs.handleMessage(m);

    QVERIFY(qAbs(vs.roll() - 0.30) < 1e-4);
    QVERIFY(qAbs(vs.pitch() - (-0.10)) < 1e-4);
    QVERIFY(qAbs(vs.yaw() - 1.57) < 1e-4);
    QVERIFY(vs.attitudeValid());
}

void TestVehicleState::heartbeatUpdatesArmedModeAndType()
{
    VehicleState vs;
    mavlink_message_t m;
    // base_mode 带 SAFETY_ARMED 位表示已解锁；custom_mode 6 = RTL
    const uint8_t baseMode = MAV_MODE_FLAG_CUSTOM_MODE_ENABLED | MAV_MODE_FLAG_SAFETY_ARMED;
    mavlink_msg_heartbeat_pack(1, 1, &m, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, baseMode, 6, 4);
    vs.handleMessage(m);

    QCOMPARE(vs.armed(), true);
    QCOMPARE(vs.customMode(), 6u);
    QCOMPARE(vs.flightMode(), QStringLiteral("RTL"));
    QCOMPARE(static_cast<int>(vs.vehicleType()), static_cast<int>(MAV_TYPE_QUADROTOR));
    QCOMPARE(vs.heartbeatValid(), true);
}

void TestVehicleState::vfrHudUpdatesHeadingAndSpeed()
{
    VehicleState vs;
    mavlink_message_t m;
    // 签名已核对：airspeed, groundspeed, heading(int16), throttle(uint16), alt, climb
    mavlink_msg_vfr_hud_pack(1, 1, &m, 12.5f, 15.0f, 45 /*heading*/, 123 /*throttle*/,
                             100.0f /*alt*/, 1.25f /*climb*/);
    vs.handleMessage(m);

    QCOMPARE(vs.heading(), 45);
    QVERIFY(qAbs(vs.groundSpeed() - 15.0) < 1e-4);
    QVERIFY(qAbs(vs.altitude() - 100.0) < 1e-4);
    QVERIFY(qAbs(vs.climbRate() - 1.25) < 1e-4);
}

void TestVehicleState::globalPositionUpdatesLatLonAlt()
{
    VehicleState vs;
    mavlink_message_t m;
    mavlink_msg_global_position_int_pack(1, 1, &m, 1234,
        399042000, 1164074000, 50000, 30000, 0, 0, 0, 9000);
    vs.handleMessage(m);

    QVERIFY(qAbs(vs.lat() - 39.9042) < 1e-5);
    QVERIFY(qAbs(vs.lon() - 116.4074) < 1e-5);
    QVERIFY(qAbs(vs.altRel() - 30.0) < 1e-3);
    QVERIFY(qAbs(vs.altMsl() - 50.0) < 1e-3);
}

void TestVehicleState::batteryUpdatesFromBatteryStatus()
{
    VehicleState vs;
    mavlink_message_t m;
    // 签名已核对：14 个数据参数，voltages 是 10 格数组（UINT16_MAX = 该格未用）。
    // 注意 BATTERY_STATUS 没有 voltage_battery 字段（那在 SYS_STATUS 里），
    // 因此总电压由各格求和得到。
    uint16_t cells[10];
    for (int i = 0; i < 10; ++i) { cells[i] = UINT16_MAX; }
    cells[0] = 4000; cells[1] = 4000; cells[2] = 4000;   // 3S = 12.0 V
    uint16_t ext[4] = { 0, 0, 0, 0 };

    mavlink_msg_battery_status_pack(1, 1, &m, 0 /*id*/, MAV_BATTERY_FUNCTION_ALL,
        MAV_BATTERY_TYPE_LIPO, INT16_MAX /*temperature 未知*/, cells,
        -1 /*current*/, -1, -1, 77 /*remaining*/, 0, 0, ext, 0, 0);
    vs.handleMessage(m);

    QVERIFY(qAbs(vs.batteryVoltage() - 12.0) < 1e-3);
    QCOMPARE(vs.batteryCellCount(), 3);
    QCOMPARE(vs.batteryRemaining(), 77);
}

void TestVehicleState::sysStatusAlsoProvidesVoltage()
{
    VehicleState vs;
    mavlink_message_t m;
    mavlink_msg_sys_status_pack(1, 1, &m, 0, 0, 0, 500 /*load*/,
        12000 /*voltage_battery mV*/, -1 /*current_battery*/, 65 /*battery_remaining %*/,
        0, 0, 0, 0, 0 /*errors_count1..4*/,
        0, 0, 0 /*v2 扩展字段*/);
    vs.handleMessage(m);

    QVERIFY(qAbs(vs.batteryVoltage() - 12.0) < 1e-3);
    QCOMPARE(vs.batteryRemaining(), 65);
}

void TestVehicleState::gpsUpdatesFixAndSatellites()
{
    VehicleState vs;
    mavlink_message_t m;
    // 签名已核对：16 个数据参数（含 v2 扩展字段）
    mavlink_msg_gps_raw_int_pack(1, 1, &m, 1000ULL /*time_usec*/, 3 /*fix_type: 3D FIX*/,
        399042000, 1164074000, 50000,
        120 /*eph -> hdop 1.20*/, 150 /*epv*/, 45 /*vel*/, 9000 /*cog*/,
        12 /*satellites_visible*/,
        0, 0, 0, 0, 0, 0);
    vs.handleMessage(m);

    QCOMPARE(vs.gpsFixType(), 3);
    QCOMPARE(vs.satellitesVisible(), 12);
    QVERIFY(vs.gpsValid());
    QVERIFY(qAbs(vs.hdop() - 1.20) < 1e-3);
}

void TestVehicleState::homePositionSetsHome()
{
    VehicleState vs;
    mavlink_message_t m;
    const float q[4] = { 1.0f, 0.0f, 0.0f, 0.0f };
    // 签名已核对：11 个数据参数
    mavlink_msg_home_position_pack(1, 1, &m, 399042000, 1164074000, 50000,
                                   0.0f, 0.0f, 0.0f, q, 0.0f, 0.0f, 0.0f, 0ULL);
    vs.handleMessage(m);

    QVERIFY(vs.homeValid());
    QVERIFY(qAbs(vs.homeLat() - 39.9042) < 1e-5);
    QVERIFY(qAbs(vs.homeLon() - 116.4074) < 1e-5);
}

void TestVehicleState::statustextFeedsLastMessage()
{
    VehicleState vs;
    mavlink_message_t m;
    // 签名已核对：severity, text, id, chunk_seq
    char text[50] = { 0 };
    const char *src = "PreArm: Hardware safety switch";
    std::memcpy(text, src, std::strlen(src));
    mavlink_msg_statustext_pack(1, 1, &m, MAV_SEVERITY_WARNING, text, 0, 0);
    vs.handleMessage(m);

    QCOMPARE(vs.statustextSeverity(), static_cast<int>(MAV_SEVERITY_WARNING));
    QVERIFY(vs.lastStatustext().startsWith(QStringLiteral("PreArm")));
}

void TestVehicleState::flightModeNameCoversArduCopter()
{
    QCOMPARE(VehicleState::flightModeName(0), QStringLiteral("STABILIZE"));
    QCOMPARE(VehicleState::flightModeName(3), QStringLiteral("AUTO"));
    QCOMPARE(VehicleState::flightModeName(4), QStringLiteral("GUIDED"));
    QCOMPARE(VehicleState::flightModeName(6), QStringLiteral("RTL"));
    QCOMPARE(VehicleState::flightModeName(9), QStringLiteral("LAND"));
    QCOMPARE(VehicleState::flightModeName(999), QStringLiteral("MODE 999"));
}
```

- [ ] **Step 2: 把测试挂进工程并确认失败**

修改 `tests.pro`：
```pro
HEADERS += \
    tst_smoke.h \
    tst_mavlinklink.h \
    tst_vehiclestate.h \
    ../src/link/mavlinkchannel.h \
    ../src/link/mavlinklink.h \
    ../src/core/vehiclestate.h

SOURCES += \
    main.cpp \
    tst_smoke.cpp \
    tst_mavlinklink.cpp \
    tst_vehiclestate.cpp \
    ../src/link/mavlinklink.cpp \
    ../src/core/vehiclestate.cpp
```

修改 `main.cpp` 加入 `TestVehicleState`：
```cpp
#include <QtTest>

#include "tst_smoke.h"
#include "tst_mavlinklink.h"
#include "tst_vehiclestate.h"

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);

    int status = 0;
    {
        TestSmoke tc;
        status |= QTest::qExec(&tc, argc, argv);
    }
    {
        TestMavlinkLink tc;
        status |= QTest::qExec(&tc, argc, argv);
    }
    {
        TestVehicleState tc;
        status |= QTest::qExec(&tc, argc, argv);
    }
    return status;
}
```

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`fatal error: vehiclestate.h: No such file or directory`

- [ ] **Step 3: 实现 VehicleState**

创建 `D:\UAVControl\PlanMap\src\core\vehiclestate.h`：
```cpp
#pragma once

#include "../link/mavlinkchannel.h"

#include <QObject>
#include <QString>

// 状态层：把 MAVLink 报文翻译成界面可直接绑定的状态属性。
// 不持有 socket、不知道数据从哪来，因此可脱离仿真机做单元测试。
class VehicleState : public QObject
{
    Q_OBJECT

    // 姿态
    Q_PROPERTY(double roll READ roll NOTIFY attitudeChanged)
    Q_PROPERTY(double pitch READ pitch NOTIFY attitudeChanged)
    Q_PROPERTY(double yaw READ yaw NOTIFY attitudeChanged)
    Q_PROPERTY(bool attitudeValid READ attitudeValid NOTIFY attitudeValidChanged)

    // 飞行
    Q_PROPERTY(int heading READ heading NOTIFY hudChanged)
    Q_PROPERTY(double groundSpeed READ groundSpeed NOTIFY hudChanged)
    Q_PROPERTY(double altitude READ altitude NOTIFY hudChanged)
    Q_PROPERTY(double climbRate READ climbRate NOTIFY hudChanged)
    Q_PROPERTY(double altRel READ altRel NOTIFY positionChanged)
    Q_PROPERTY(double altMsl READ altMsl NOTIFY positionChanged)
    Q_PROPERTY(double lat READ lat NOTIFY positionChanged)
    Q_PROPERTY(double lon READ lon NOTIFY positionChanged)
    Q_PROPERTY(bool positionValid READ positionValid NOTIFY positionValidChanged)

    // 系统
    Q_PROPERTY(bool armed READ armed NOTIFY heartbeatChanged)
    Q_PROPERTY(quint32 customMode READ customMode NOTIFY heartbeatChanged)
    Q_PROPERTY(QString flightMode READ flightMode NOTIFY heartbeatChanged)
    Q_PROPERTY(int vehicleType READ vehicleType NOTIFY heartbeatChanged)
    Q_PROPERTY(bool heartbeatValid READ heartbeatValid NOTIFY heartbeatValidChanged)

    // 电源
    Q_PROPERTY(double batteryVoltage READ batteryVoltage NOTIFY batteryChanged)
    Q_PROPERTY(int batteryRemaining READ batteryRemaining NOTIFY batteryChanged)
    Q_PROPERTY(int batteryCellCount READ batteryCellCount NOTIFY batteryChanged)

    // 卫星定位
    Q_PROPERTY(int gpsFixType READ gpsFixType NOTIFY gpsChanged)
    Q_PROPERTY(int satellitesVisible READ satellitesVisible NOTIFY gpsChanged)
    Q_PROPERTY(double hdop READ hdop NOTIFY gpsChanged)
    Q_PROPERTY(bool gpsValid READ gpsValid NOTIFY gpsValidChanged)

    // 家位置
    Q_PROPERTY(double homeLat READ homeLat NOTIFY homeChanged)
    Q_PROPERTY(double homeLon READ homeLon NOTIFY homeChanged)
    Q_PROPERTY(bool homeValid READ homeValid NOTIFY homeChanged)

    // 文本告警（喂 alarmModel）
    Q_PROPERTY(QString lastStatustext READ lastStatustext NOTIFY statustextChanged)
    Q_PROPERTY(int statustextSeverity READ statustextSeverity NOTIFY statustextChanged)

    // 固件
    Q_PROPERTY(int autopilotType READ autopilotType NOTIFY heartbeatChanged)
    Q_PROPERTY(QString firmwareVersion READ firmwareVersion NOTIFY firmwareChanged)

public:
    explicit VehicleState(quint8 sysid, QObject *parent = nullptr);

    quint8 sysid() const { return m_sysid; }

    // 测试与上层统一入口：喂入一条已解析的报文
    void handleMessage(const mavlink_message_t &msg);

    // ArduCopter 飞行模式名（custom_mode -> 名称）
    static QString flightModeName(quint32 customMode);

    double roll() const { return m_roll; }
    double pitch() const { return m_pitch; }
    double yaw() const { return m_yaw; }
    bool attitudeValid() const { return m_attitudeValid; }

    int heading() const { return m_heading; }
    double groundSpeed() const { return m_groundSpeed; }
    double altitude() const { return m_altitude; }
    double climbRate() const { return m_climbRate; }
    double altRel() const { return m_altRel; }
    double altMsl() const { return m_altMsl; }
    double lat() const { return m_lat; }
    double lon() const { return m_lon; }
    bool positionValid() const { return m_positionValid; }

    bool armed() const { return m_armed; }
    quint32 customMode() const { return m_customMode; }
    QString flightMode() const { return m_flightMode; }
    int vehicleType() const { return m_vehicleType; }
    bool heartbeatValid() const { return m_heartbeatValid; }

    double batteryVoltage() const { return m_batteryVoltage; }
    int batteryRemaining() const { return m_batteryRemaining; }
    int batteryCellCount() const { return m_batteryCellCount; }

    int gpsFixType() const { return m_gpsFixType; }
    int satellitesVisible() const { return m_satellitesVisible; }
    double hdop() const { return m_hdop; }
    bool gpsValid() const { return m_gpsValid; }

    double homeLat() const { return m_homeLat; }
    double homeLon() const { return m_homeLon; }
    bool homeValid() const { return m_homeValid; }

    QString lastStatustext() const { return m_lastStatustext; }
    int statustextSeverity() const { return m_statustextSeverity; }

    int autopilotType() const { return m_autopilotType; }
    QString firmwareVersion() const { return m_firmwareVersion; }

    // 供测试缩短失效判定窗口
    void setStaleTimeout(int ms);
    void checkStale();   // 由外部定时器驱动；测试可直接调用

signals:
    void attitudeChanged();
    void attitudeValidChanged();
    void hudChanged();
    void positionChanged();
    void positionValidChanged();
    void heartbeatChanged();
    void heartbeatValidChanged();
    void batteryChanged();
    void gpsChanged();
    void gpsValidChanged();
    void homeChanged();
    void statustextChanged();
    void firmwareChanged();

private:
    void markAttitudeStale();
    void markPositionStale();
    void markHeartbeatStale();

    quint8 m_sysid = 0;

    double m_roll = 0.0, m_pitch = 0.0, m_yaw = 0.0;
    bool m_attitudeValid = false;
    QElapsedTimer m_attitudeAge;

    int m_heading = 0;
    double m_groundSpeed = 0.0, m_altitude = 0.0, m_climbRate = 0.0;

    double m_altRel = 0.0, m_altMsl = 0.0, m_lat = 0.0, m_lon = 0.0;
    bool m_positionValid = false;
    QElapsedTimer m_positionAge;

    bool m_armed = false;
    quint32 m_customMode = 0;
    QString m_flightMode = QStringLiteral("—");
    int m_vehicleType = 0;
    bool m_heartbeatValid = false;
    QElapsedTimer m_heartbeatAge;

    double m_batteryVoltage = 0.0;
    int m_batteryRemaining = -1;
    int m_batteryCellCount = 0;

    int m_gpsFixType = 0;
    int m_satellitesVisible = 0;
    double m_hdop = 0.0;
    bool m_gpsValid = false;

    double m_homeLat = 0.0;
    double m_homeLon = 0.0;
    bool m_homeValid = false;

    QString m_lastStatustext;
    int m_statustextSeverity = 0;

    int m_autopilotType = 0;
    QString m_firmwareVersion = QStringLiteral("—");

    int m_staleTimeoutMs = 3000;
};
```

> `vehiclestate.h` 需要 `#include <QElapsedTimer>`；把它加进 include 区（放在 `<QObject>` 前）。

创建 `D:\UAVControl\PlanMap\src\core\vehiclestate.cpp`：
```cpp
#include "vehiclestate.h"

#include <cstring>

VehicleState::VehicleState(quint8 sysid, QObject *parent)
    : QObject(parent)
    , m_sysid(sysid)
{
}

QString VehicleState::flightModeName(quint32 customMode)
{
    // ArduCopter 模式表（ArduCopter/mode.h 的 Mode::Number 枚举）
    switch (customMode) {
    case 0:  return QStringLiteral("STABILIZE");
    case 1:  return QStringLiteral("ACRO");
    case 2:  return QStringLiteral("ALT_HOLD");
    case 3:  return QStringLiteral("AUTO");
    case 4:  return QStringLiteral("GUIDED");
    case 5:  return QStringLiteral("LOITER");
    case 6:  return QStringLiteral("RTL");
    case 7:  return QStringLiteral("CIRCLE");
    case 9:  return QStringLiteral("LAND");
    case 16: return QStringLiteral("POSHOLD");
    case 17: return QStringLiteral("BRAKE");
    case 18: return QStringLiteral("THROW");
    case 19: return QStringLiteral("AVOID_ADSB");
    case 20: return QStringLiteral("GUIDED_NOGPS");
    case 21: return QStringLiteral("SMART_RTL");
    case 22: return QStringLiteral("FLOWHOLD");
    case 23: return QStringLiteral("FOLLOW");
    case 24: return QStringLiteral("ZIGZAG");
    case 25: return QStringLiteral("SYSTEMID");
    case 26: return QStringLiteral("AUTOTUNE");
    default: break;
    }
    return QStringLiteral("MODE %1").arg(customMode);
}

void VehicleState::setStaleTimeout(int ms)
{
    m_staleTimeoutMs = qMax(100, ms);
}

void VehicleState::handleMessage(const mavlink_message_t &msg)
{
    switch (msg.msgid) {
    case MAVLINK_MSG_ID_HEARTBEAT: {
        mavlink_heartbeat_t hb;
        mavlink_msg_heartbeat_decode(&msg, &hb);
        m_armed = (hb.base_mode & MAV_MODE_FLAG_SAFETY_ARMED) != 0;
        m_customMode = hb.custom_mode;
        m_flightMode = flightModeName(hb.custom_mode);
        m_vehicleType = hb.type;
        m_autopilotType = hb.autopilot;
        m_heartbeatAge.start();
        if (!m_heartbeatValid) {
            m_heartbeatValid = true;
            emit heartbeatValidChanged();
        }
        emit heartbeatChanged();
        break;
    }
    case MAVLINK_MSG_ID_ATTITUDE: {
        mavlink_attitude_t a;
        mavlink_msg_attitude_decode(&msg, &a);
        m_roll = a.roll;
        m_pitch = a.pitch;
        m_yaw = a.yaw;
        m_attitudeAge.start();
        if (!m_attitudeValid) {
            m_attitudeValid = true;
            emit attitudeValidChanged();
        }
        emit attitudeChanged();
        break;
    }
    case MAVLINK_MSG_ID_VFR_HUD: {
        mavlink_vfr_hud_t h;
        mavlink_msg_vfr_hud_decode(&msg, &h);
        m_heading = h.heading;
        m_groundSpeed = h.groundspeed;
        m_altitude = h.alt;
        m_climbRate = h.climb;
        emit hudChanged();
        break;
    }
    case MAVLINK_MSG_ID_GLOBAL_POSITION_INT: {
        mavlink_global_position_int_t p;
        mavlink_msg_global_position_int_decode(&msg, &p);
        m_lat = p.lat / 1.0e7;
        m_lon = p.lon / 1.0e7;
        m_altRel = p.relative_alt / 1000.0;
        m_altMsl = p.alt / 1000.0;
        m_positionAge.start();
        if (!m_positionValid) {
            m_positionValid = true;
            emit positionValidChanged();
        }
        emit positionChanged();
        break;
    }
    case MAVLINK_MSG_ID_SYS_STATUS: {
        // 整机电压与剩余电量来自 SYS_STATUS（BATTERY_STATUS 只有分格电压）
        mavlink_sys_status_t s;
        mavlink_msg_sys_status_decode(&msg, &s);
        if (s.voltage_battery != UINT16_MAX) {
            m_batteryVoltage = s.voltage_battery / 1000.0;
        }
        if (s.battery_remaining >= 0) {
            m_batteryRemaining = s.battery_remaining;
        }
        emit batteryChanged();
        break;
    }
    case MAVLINK_MSG_ID_BATTERY_STATUS: {
        mavlink_battery_status_t b;
        mavlink_msg_battery_status_decode(&msg, &b);
        int cells = 0;
        double millivolts = 0.0;
        for (int i = 0; i < 10; ++i) {
            if (b.voltages[i] != UINT16_MAX && b.voltages[i] != 0) {
                ++cells;
                millivolts += b.voltages[i];
            }
        }
        if (cells > 0) {
            m_batteryCellCount = cells;
            m_batteryVoltage = millivolts / 1000.0;
        }
        if (b.battery_remaining >= 0) {
            m_batteryRemaining = b.battery_remaining;
        }
        emit batteryChanged();
        break;
    }
    case MAVLINK_MSG_ID_GPS_RAW_INT: {
        mavlink_gps_raw_int_t g;
        mavlink_msg_gps_raw_int_decode(&msg, &g);
        m_gpsFixType = g.fix_type;
        m_satellitesVisible = g.satellites_visible;
        m_hdop = g.eph == UINT16_MAX ? 0.0 : g.eph / 100.0;
        const bool valid = (g.fix_type >= 2);
        if (valid != m_gpsValid) {
            m_gpsValid = valid;
            emit gpsValidChanged();
        }
        emit gpsChanged();
        break;
    }
    case MAVLINK_MSG_ID_HOME_POSITION: {
        mavlink_home_position_t h;
        mavlink_msg_home_position_decode(&msg, &h);
        m_homeLat = h.latitude / 1.0e7;
        m_homeLon = h.longitude / 1.0e7;
        m_homeValid = true;
        emit homeChanged();
        break;
    }
    case MAVLINK_MSG_ID_STATUSTEXT: {
        mavlink_statustext_t t;
        mavlink_msg_statustext_decode(&msg, &t);
        // text 是定长 50 字节，未必以 NUL 结尾，必须限定长度
        char buf[MAVLINK_MSG_STATUSTEXT_FIELD_TEXT_LEN + 1] = { 0 };
        std::memcpy(buf, t.text, MAVLINK_MSG_STATUSTEXT_FIELD_TEXT_LEN);
        m_lastStatustext = QString::fromUtf8(buf).trimmed();
        m_statustextSeverity = t.severity;
        emit statustextChanged();
        break;
    }
    case MAVLINK_MSG_ID_AUTOPILOT_VERSION: {
        mavlink_autopilot_version_t v;
        mavlink_msg_autopilot_version_decode(&msg, &v);
        // ArduPilot 把版本编码进 flight_sw_version：major<<24 | minor<<16 | patch<<8 | type
        const uint32_t fw = v.flight_sw_version;
        m_firmwareVersion = QStringLiteral("%1.%2.%3")
                                .arg((fw >> 24) & 0xFF)
                                .arg((fw >> 16) & 0xFF)
                                .arg((fw >> 8) & 0xFF);
        emit firmwareChanged();
        break;
    }
    default:
        break;
    }
}

void VehicleState::markAttitudeStale()
{
    if (!m_attitudeValid) {
        return;
    }
    m_attitudeValid = false;
    emit attitudeValidChanged();
    emit attitudeChanged();
}

void VehicleState::markPositionStale()
{
    if (!m_positionValid) {
        return;
    }
    m_positionValid = false;
    emit positionValidChanged();
}

void VehicleState::markHeartbeatStale()
{
    if (!m_heartbeatValid) {
        return;
    }
    m_heartbeatValid = false;
    m_flightMode = QStringLiteral("—");
    emit heartbeatValidChanged();
    emit heartbeatChanged();
}

void VehicleState::checkStale()
{
    if (m_attitudeValid && m_attitudeAge.isValid()
        && m_attitudeAge.elapsed() > m_staleTimeoutMs) {
        markAttitudeStale();
    }
    if (m_positionValid && m_positionAge.isValid()
        && m_positionAge.elapsed() > m_staleTimeoutMs) {
        markPositionStale();
    }
    if (m_heartbeatValid && m_heartbeatAge.isValid()
        && m_heartbeatAge.elapsed() > m_staleTimeoutMs) {
        markHeartbeatStale();
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected:
```
PASS   : TestVehicleState::attitudeUpdatesRollPitchYaw()
PASS   : TestVehicleState::heartbeatUpdatesArmedModeAndType()
PASS   : TestVehicleState::vfrHudUpdatesHeadingAndSpeed()
PASS   : TestVehicleState::globalPositionUpdatesLatLonAlt()
PASS   : TestVehicleState::batteryUpdatesRemaining()
PASS   : TestVehicleState::flightModeNameCoversArduCopter()
Totals: 21 passed, 0 failed, 0 skipped
```

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/core PlanMap/tests
git commit -m "feat(core): VehicleState 遥测状态聚合"
```

---

## Task 8: VehicleRegistry — 按 sysid 路由

**Files:**
- Create: `PlanMap/src/core/vehicleregistry.{h,cpp}`
- Create: `PlanMap/tests/tst_vehicleregistry.{h,cpp}`
- Modify: `PlanMap/tests/tests.pro`、`PlanMap/tests/main.cpp`

- [ ] **Step 1: 写失败的测试**

创建 `D:\UAVControl\PlanMap\tests\tst_vehicleregistry.h`：
```cpp
#pragma once

#include <QObject>

class TestVehicleRegistry : public QObject
{
    Q_OBJECT
private slots:
    void createsStateForAllowedSysid();
    void ignoresNonAllowedSysid();
    void currentPointsAtTheOnlyVehicle();
};
```

创建 `D:\UAVControl\PlanMap\tests\tst_vehicleregistry.cpp`：
```cpp
#include "tst_vehicleregistry.h"
#include "mavlinkchannel.h"
#include "vehicleregistry.h"
#include "vehiclestate.h"

#include <QtTest>

namespace {

mavlink_message_t heartbeatFrom(uint8_t sysid)
{
    mavlink_message_t m;
    mavlink_msg_heartbeat_pack(sysid, 1, &m, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 0, 4);
    return m;
}

} // namespace

void TestVehicleRegistry::createsStateForAllowedSysid()
{
    VehicleRegistry reg({ 1 });
    const mavlink_message_t m = heartbeatFrom(1);
    reg.handleMessage(m);

    QCOMPARE(reg.vehicleCount(), 1);
    QVERIFY(reg.current() != nullptr);
    QCOMPARE(reg.current()->sysid(), quint8(1));
    QVERIFY(reg.current()->heartbeatValid());
}

void TestVehicleRegistry::ignoresNonAllowedSysid()
{
    VehicleRegistry reg({ 1 });
    const mavlink_message_t m = heartbeatFrom(2);
    reg.handleMessage(m);

    QCOMPARE(reg.vehicleCount(), 0);
    QCOMPARE(reg.current(), nullptr);
}

void TestVehicleRegistry::currentPointsAtTheOnlyVehicle()
{
    VehicleRegistry reg({ 1 });
    const mavlink_message_t m = heartbeatFrom(1);
    reg.handleMessage(m);

    // 重复同一 sysid 不应新建第二个状态对象
    reg.handleMessage(m);
    QCOMPARE(reg.vehicleCount(), 1);
    QCOMPARE(reg.current(), reg.vehicleForSysid(1));
}
```

- [ ] **Step 2: 挂进工程并确认失败**

修改 `tests.pro` 与 `main.cpp`（模式同前：`HEADERS`/`SOURCES` 加
`tst_vehicleregistry.h/.cpp` 与 `../src/core/vehicleregistry.h/.cpp`；
`main.cpp` 增加一个 `TestVehicleRegistry` 块）。

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`fatal error: vehicleregistry.h: No such file or directory`

- [ ] **Step 3: 实现 VehicleRegistry**

创建 `D:\UAVControl\PlanMap\src\core\vehicleregistry.h`：
```cpp
#pragma once

#include "../link/mavlinkchannel.h"

#include <QHash>
#include <QList>
#include <QObject>

class VehicleState;

// 机队路由：按 sysid 维护 VehicleState，并暴露"当前机"。
// 本阶段只有一架（默认只接受 sysid 1），但接口按多机设计，
// 日后放开 allowedSysIds 即可支持多机而无需改动上层。
class VehicleRegistry : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QObject *current READ currentObject NOTIFY currentChanged)
    Q_PROPERTY(int vehicleCount READ vehicleCount NOTIFY vehiclesChanged)

public:
    explicit VehicleRegistry(const QList<quint8> &allowedSysIds = { 1 },
                             QObject *parent = nullptr);

    void handleMessage(const mavlink_message_t &msg);

    VehicleState *current() const { return m_current; }
    QObject *currentObject() const;
    int vehicleCount() const { return m_vehicles.size(); }
    VehicleState *vehicleForSysid(quint8 sysid) const;

signals:
    void currentChanged();
    void vehiclesChanged();

private:
    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    VehicleState *m_current = nullptr;
};
```

创建 `D:\UAVControl\PlanMap\src\core\vehicleregistry.cpp`：
```cpp
#include "vehicleregistry.h"
#include "vehiclestate.h"

#include <QDebug>

VehicleRegistry::VehicleRegistry(const QList<quint8> &allowedSysIds, QObject *parent)
    : QObject(parent)
    , m_allowedSysIds(allowedSysIds)
{
}

QObject *VehicleRegistry::currentObject() const
{
    return m_current;
}

VehicleState *VehicleRegistry::vehicleForSysid(quint8 sysid) const
{
    return m_vehicles.value(sysid, nullptr);
}

void VehicleRegistry::handleMessage(const mavlink_message_t &msg)
{
    if (!m_allowedSysIds.contains(msg.sysid)) {
        return;   // 单机模式：忽略无关 sysid
    }

    VehicleState *vs = m_vehicles.value(msg.sysid, nullptr);
    if (!vs) {
        vs = new VehicleState(msg.sysid, this);
        m_vehicles.insert(msg.sysid, vs);
        qInfo() << "[Registry] new vehicle sysid" << msg.sysid;
        emit vehiclesChanged();
    }

    vs->handleMessage(msg);

    if (!m_current) {
        m_current = vs;
        qInfo() << "[Registry] current vehicle -> sysid" << vs->sysid();
        emit currentChanged();
    }
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected:
```
PASS   : TestVehicleRegistry::createsStateForAllowedSysid()
PASS   : TestVehicleRegistry::ignoresNonAllowedSysid()
PASS   : TestVehicleRegistry::currentPointsAtTheOnlyVehicle()
Totals: 24 passed, 0 failed, 0 skipped
```

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/core PlanMap/tests
git commit -m "feat(core): VehicleRegistry 按 sysid 路由"
```

---

## Task 9: 接线到 PlanMap 并绑定 QML

**Files:**
- Modify: `PlanMap/PlanMap.pro`
- Modify: `PlanMap/src/main.cpp`
- Modify: `PlanMap/qml/main.qml`
- Modify: `PlanMap/qml/components/AttitudeIndicator.qml`
- Modify: `PlanMap/qml/components/CompassGauge.qml`

- [ ] **Step 1: 把新文件加入应用工程**

修改 `D:\UAVControl\PlanMap\PlanMap.pro` 的 `HEADERS` 与 `SOURCES`：
```pro
HEADERS += \
    src/link/mavlinkchannel.h \
    src/link/mavlinklink.h \
    src/core/vehiclestate.h \
    src/core/vehicleregistry.h \
    src/mission/geometryfilehandler.h \
    src/mission/missionfile.h

SOURCES += \
    src/main.cpp \
    src/link/mavlinklink.cpp \
    src/core/vehiclestate.cpp \
    src/core/vehicleregistry.cpp \
    src/mission/geometryfilehandler.cpp \
    src/mission/missionfile.cpp
```

- [ ] **Step 2: 在 main.cpp 接线**

修改 `D:\UAVControl\PlanMap\src\main.cpp`：在 include 区加入
```cpp
#include "link/mavlinklink.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
```

在 `engine.setNetworkAccessManagerFactory(...)` 之后、`engine.load(...)` 之前插入：
```cpp
    // ---- MAVLink 遥测链路 ----
    // 本地端口默认 14550（SITL 的 mavproxy --out 目标），可用 MAVLINK_PORT 覆盖。
    // peer 不写死：mavproxy 用临时源端口，链路层会从入站数据报学习。
    bool portOk = false;
    const quint16 mavPort = static_cast<quint16>(
        qEnvironmentVariableIntValue("MAVLINK_PORT", &portOk));
    auto *mavlink = new MavlinkLink(&app);
    auto *registry = new VehicleRegistry({ 1 }, &app);

    QObject::connect(mavlink, &MavlinkLink::messageReceived,
                     registry, &VehicleRegistry::handleMessage);

    // 状态失效判定：3 秒无对应报文则把该组属性置为无效
    auto *staleTimer = new QTimer(&app);
    staleTimer->setInterval(1000);
    QObject::connect(staleTimer, &QTimer::timeout, &app, [registry]() {
        if (registry->current()) {
            registry->current()->checkStale();
        }
    });
    staleTimer->start();

    engine.rootContext()->setContextProperty("mavlink", mavlink);
    engine.rootContext()->setContextProperty("vehicleRegistry", registry);
    engine.rootContext()->setContextProperty("vehicle", registry->current());

    // current 建立后（第一帧遥测到达时）再刷新一次 QML 绑定
    QObject::connect(registry, &VehicleRegistry::currentChanged, &engine,
                     [&engine, registry]() {
        engine.rootContext()->setContextProperty("vehicle", registry->current());
    });

    if (!mavlink->start(portOk ? mavPort : 14550)) {
        qWarning() << "[MAVLink] 监听失败：在线遥测不可用（其余功能不受影响）";
    }
```

在 `main.cpp` 的 include 区补
```cpp
#include <QTimer>
```

> `vehicle` 这个 context property 在第一帧遥测到达前是 `nullptr`。QML 侧所有绑定都要
> 写成 `vehicle ? vehicle.xxx : "—"` 的形式容错（下一步的 QML 改法即如此）。

- [ ] **Step 3: 构建，确认能编译**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\build.ps1
```
Expected: `构建成功：D:\UAVControl\build-release\release\PlanMap.exe`，
且日志中不含 `MAVLink headers not found`。

- [ ] **Step 4: 删除演示驱动**

修改 `D:\UAVControl\PlanMap\qml\components\AttitudeIndicator.qml`：
删除第 23–40 行附近的 `demoDrive` 声明与两个 `Timer`（注释写着
"临时：无遥测期间的演示驱动"）。删除后确认文件中不再出现 `demoDrive`。

修改 `D:\UAVControl\PlanMap\qml\components\CompassGauge.qml`：
同样删除 `demoDrive` 属性与其 `Timer`（第 27–33 行附近）。

Run（在 `D:\UAVControl`）:
```powershell
Select-String -Path PlanMap\qml\components\*.qml,PlanMap\qml\main.qml -Pattern 'demoDrive'
```
Expected: 无输出（全部清除）。

- [ ] **Step 5: 绑定 QML 遥测**

修改 `D:\UAVControl\PlanMap\qml\main.qml`。

**(a) HUD 属性（第 70–72 行附近）** 改为：
```qml
    // HUD 数值：绑定 C++ 侧 VehicleState（带 NOTIFY，具备响应性）。
    // 注意：context property 本身名为 vehicle，这里另取 veh 以免遮蔽。
    // 第一帧遥测到达前 registry.current 为 null，故一律做空值容错。
    readonly property var veh: (typeof vehicleRegistry !== "undefined"
                                && vehicleRegistry.current) ? vehicleRegistry.current : null
    property string hudHeading: veh ? String(veh.heading) : "—"
    property string hudAltitude: (veh && veh.positionValid) ? veh.altRel.toFixed(1) : "—"
    property string hudSpeed: veh ? veh.groundSpeed.toFixed(1) : "—"
```

> `registry.current` 变化本身不带信号到 `veh` 这个绑定上（`current` 是 Q_PROPERTY，有
> `currentChanged` 通知，因此会刷新）。Task 9 Step 2 里另外把 `vehicle` 也重新设为
> context property，双保险。

**(b) 姿态仪与罗盘（第 537–552 行附近）** 改为：
```qml
                        // 姿态仪/罗盘：由 MAVLink ATTITUDE / VFR_HUD 驱动
                        AttitudeIndicator {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                            pitch: root.veh ? root.veh.pitch : 0
                            roll:  root.veh ? root.veh.roll  : 0
                        }

                        CompassGauge {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                            heading: root.veh ? root.veh.heading : 0
                        }
```

**(c) 连接状态指示**：在控制区顶部的那一行（第 500 行附近，`RowLayout` 内、退出按钮旁）
插入：
```qml
                        RowLayout {
                            spacing: 6
                            Rectangle {
                                width: 10; height: 10; radius: 5
                                color: !mavlink ? "#616161"
                                     : mavlink.linkState === 2 ? "#4CAF50"   // Connected
                                     : mavlink.linkState === 3 ? "#E53935"   // Lost
                                     : mavlink.linkState === 1 ? "#FFB300"   // Bound
                                     : "#616161"
                            }
                            Text {
                                font.pixelSize: 11
                                color: "#ECEFF1"
                                text: {
                                    if (!mavlink) return "未监听"
                                    switch (mavlink.linkState) {
                                    case 0: return "未监听"
                                    case 1: return "等待心跳"
                                    case 2: return "已连接" + (root.veh
                                               ? "  " + root.veh.flightMode : "")
                                    default: return "链路丢失"
                                    }
                                }
                            }
                        }
```

**(d) 遥测面板**：`keyTelemetryModel` 现为纯占位 `ListElement`。**保留 ListModel 结构**
但给每个元素加 `role` 名，并在 delegate 内按 role 取值改为响应式：
把 `keyTelemetryModel` 的每个 `ListElement { label: ...; value: ...; unit: ... }`
保留不变，但在使用它的 delegate 中，把 `value` 的显示改为调用一个函数：
```qml
    // 遥测取值：按 label 映射到 VehicleState 属性。
    // 说明：ListModel 用 get(i) 读不会建立依赖、值变了不刷新（见本文件既有注释），
    // 因此这里改为函数取值 + 在 delegate 内引用 veh 的属性来建立依赖。
    function telemetryValue(label) {
        if (!root.veh) return "—"
        switch (label) {
        case "相对高度":     return root.veh.positionValid ? root.veh.altRel.toFixed(1) : "—"
        case "绝对高度":     return root.veh.positionValid ? root.veh.altMsl.toFixed(1) : "—"
        case "地速":        return root.veh.groundSpeed.toFixed(1)
        case "爬升率":      return root.veh.climbRate.toFixed(1)
        case "航向":        return String(root.veh.heading)
        case "飞行模式":    return root.veh.flightMode
        case "解锁状态":    return root.veh.armed ? "已解锁" : "已上锁"
        case "电池电压":    return root.veh.batteryVoltage.toFixed(2)
        case "剩余电量":    return String(root.veh.batteryRemaining)
        default:            return "—"
        }
    }
```
并在该 delegate 的 value 处直接用 `root.telemetryValue(model.label)`。

> **为什么这样就够了**：QML 的绑定依赖是在**求值过程中动态捕获**的——求值时实际读到的
> 属性都会被登记，**函数调用内部读取的属性同样会被登记**。因此 `telemetryValue()` 里读
> `veh.altRel` 就会建立对 `altRel` 的依赖，属性变化会触发该绑定重算。
>
> 本文件既有的"ListModel 用 `get(i)` 不刷新"注释讲的是另一件事：`get()` 返回的是值拷贝，
> 而且它本身不是可通知属性，所以**不会**登记依赖。结论：**结构用 ListModel，
> 取值走 `model.label` + 读 `veh` 的属性**。

- [ ] **Step 6: 重新构建并冒烟启动**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\build.ps1
```
Expected: 构建成功。

Run（确认能启动、无 QML 报错；**先不要起仿真**）:
```powershell
Start-Process D:\UAVControl\build-release\release\PlanMap.exe -RedirectStandardOutput D:\UAVControl\build-release\smoke.log -RedirectStandardError D:\UAVControl\build-release\smoke.err
Start-Sleep -Seconds 8
Stop-Process -Name PlanMap -ErrorAction SilentlyContinue
Get-Content D:\UAVControl\build-release\smoke.err
```
Expected: 出现 `[MAVLink] listening on udp:0.0.0.0: 14550`；
**不出现** `qrc:/qml/main.qml:` 开头的 `ReferenceError` / `TypeError`。

- [ ] **Step 7: 提交**

Run:
```powershell
git add PlanMap/PlanMap.pro PlanMap/src/main.cpp PlanMap/qml
git commit -m "feat(ui): 遥测驱动仪表/HUD/面板并显示连接状态"
```

---

## Task 10: 诊断日志与端到端验收

**Files:**
- Modify: `PlanMap/src/main.cpp`
- Create: `tools/acceptance-telemetry.ps1`

- [ ] **Step 1: 加 5 秒诊断日志**

在 `D:\UAVControl\PlanMap\src\main.cpp` 的 `staleTimer->start();` 之后插入：
```cpp
    // 每 5 秒一条诊断日志：不看 GUI 也能从日志确认链路是否活着。
    // 输出一律 ASCII（见本文件顶部关于 GBK 控制台的约定）。
    auto *diagTimer = new QTimer(&app);
    diagTimer->setInterval(5000);
    QObject::connect(diagTimer, &QTimer::timeout, &app, [mavlink, registry]() {
        const VehicleState *vs = registry->current();
        qInfo("[MAVLink] state=%d rx=%llu drop=%llu last=%u peer=%s sysid=%d mode=%s armed=%d",
              static_cast<int>(mavlink->linkState()),
              static_cast<unsigned long long>(mavlink->packetsReceived()),
              static_cast<unsigned long long>(mavlink->packetsDropped()),
              mavlink->lastMessageId(),
              qPrintable(mavlink->peerText()),
              vs ? vs->sysid() : -1,
              vs ? qPrintable(vs->flightMode()) : "-",
              vs ? (vs->armed() ? 1 : 0) : -1);
    });
    diagTimer->start();
```

- [ ] **Step 2: 写验收脚本**

创建 `D:\UAVControl\tools\acceptance-telemetry.ps1`：
```powershell
<#
.SYNOPSIS
    遥测链路端到端验收。

.DESCRIPTION
    1) 在仿真机上启动 SITL
    2) 用 udp_probe.py 独立确认 MAVLink 到达宿主机
    3) 启动 PlanMap 并抓取其日志
    4) 断言：收到报文、链路状态进入 Connected、HUD 有非占位值

.EXAMPLE
    .\acceptance-telemetry.ps1
#>
[CmdletBinding()]
param(
    [string]$Vm = 'yxh@192.168.150.101',
    [int]$ProbeSeconds = 15,
    [int]$AppSeconds = 25
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$logs = Join-Path $root 'tools\sim\logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null

Write-Host "[1/5] 启动 SITL"
& ssh $Vm '~/start_sim.sh sitl'
if ($LASTEXITCODE -ne 0) { throw "SITL 启动失败（退出码 $LASTEXITCODE）" }

Write-Host "[2/5] 探针独立确认链路（${ProbeSeconds}s）"
$probeLog = Join-Path $logs 'verify.log'
& python (Join-Path $root 'tools\udp_probe.py') --seconds $ProbeSeconds --log $probeLog
if ($LASTEXITCODE -ne 0) { throw "探针未收到 MAVLink —— 先查 ~/check_sim.sh 第 2 节" }

Write-Host "[3/5] 启动 PlanMap（${AppSeconds}s）"
$appOut = Join-Path $logs 'planmap-stdout.log'
$appErr = Join-Path $logs 'planmap-stderr.log'
Remove-Item $appOut, $appErr -Force -ErrorAction SilentlyContinue
$exe = Join-Path $root 'build-release\release\PlanMap.exe'
$p = Start-Process -FilePath $exe -PassThru -RedirectStandardOutput $appOut -RedirectStandardError $appErr
Start-Sleep -Seconds $AppSeconds
if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }
Start-Sleep -Seconds 1

Write-Host "[4/5] 断言日志"
$text = ''
foreach ($f in @($appErr, $appOut)) {
    if (Test-Path $f) { $text += (Get-Content $f -Raw) }
}
if ($text -match 'MAVLink headers not found') { throw "HAVE_MAVLINK 未生效" }
if ($text -notmatch '\[MAVLink\] listening on udp:0\.0\.0\.0: 14550') { throw "PlanMap 未监听 14550" }

$rx = [regex]::Matches($text, 'rx=(\d+)') | ForEach-Object { [int]$_.Groups[1].Value }
if ($rx.Count -eq 0) { throw "没有诊断日志（diagTimer 未生效？）" }
$maxRx = ($rx | Measure-Object -Maximum).Maximum
if ($maxRx -le 0) { throw "PlanMap 收到 0 个报文" }
Write-Host "      PlanMap 最大收包数：$maxRx"

if ($text -notmatch 'state=2') { throw "链路未进入 Connected（state=2）" }
if ($text -notmatch 'sysid=1') { throw "未识别到 sysid=1 的飞机" }
Write-Host "      链路状态：Connected，飞机 sysid=1 已识别"

Write-Host "[5/5] 停止 SITL"
& ssh $Vm '~/stop_sim.sh'

Write-Host ""
Write-Host "验收通过。日志：$logs"
```

- [ ] **Step 3: 运行验收**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\build.ps1
.\acceptance-telemetry.ps1
```
Expected（末尾）:
```
      PlanMap 最大收包数：<三位数以上>
      链路状态：Connected，飞机 sysid=1 已识别
验收通过。日志：D:\UAVControl\tools\sim\logs
```

- [ ] **Step 4: 人工确认仪表真的在动**

启动 SITL 与 PlanMap 后，目视确认：
- 左上角连接指示灯为**绿色**，文字为 `已连接  STABILIZE`；
- 姿态仪的 pitch/roll 有微小抖动（SITL 悬停时并非精确为 0）；
- 罗盘指针指向 0° 附近（北京默认朝北）；
- 遥测面板不再全部是 `—`（至少"飞行模式""解锁状态""电池电压"有值）。

Run（确认后停止）:
```powershell
Stop-Process -Name PlanMap -ErrorAction SilentlyContinue
ssh yxh@192.168.150.101 '~/stop_sim.sh'
```

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/main.cpp tools/acceptance-telemetry.ps1 tools/sim/logs
git commit -m "feat: 遥测诊断日志与端到端验收脚本"
```

---

## Task 11: 报文流请求与 peer 覆盖

**为什么需要：** 实测飞控经 mavproxy 已在主动推流（109 包/秒），不请求也能收；那是
mavproxy 的默认流配置。若日后换 `--no-mavproxy` 直连 SITL，就必须自己请求。另外
mavproxy 重启后源端口会变，`MAVLINK_PEER` 用于 peer 固定的部署（如直连 `udpclient`）。

**Files:**
- Modify: `PlanMap/src/link/mavlinklink.{h,cpp}`
- Modify: `PlanMap/tests/tst_mavlinklink.{h,cpp}`

- [ ] **Step 1: 写失败的测试**

在 `tst_mavlinklink.h` 的 `private slots:` 追加：
```cpp
    void sendsStreamRequestsAfterConnect();
    void peerOverrideIsHonoured();
```

在 `tst_mavlinklink.cpp` 追加：
```cpp
void TestMavlinkLink::sendsStreamRequestsAfterConnect()
{
    QUdpSocket peer;
    QVERIFY(peer.bind(QHostAddress::LocalHost, 0));

    MavlinkLink link;
    link.setRequestStreamsOnConnect(true);
    QVERIFY(link.start(0));

    peer.writeDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, link.localPort());
    QTRY_COMPARE_WITH_TIMEOUT(link.linkState(), MavlinkLink::Connected, 3000);

    QElapsedTimer t; t.start();
    int setIntervalCount = 0;
    while (t.elapsed() < 4000 && setIntervalCount < 2) {
        if (!peer.waitForReadyRead(500)) { continue; }
        while (peer.hasPendingDatagrams()) {
            const QNetworkDatagram dg = peer.receiveDatagram();
            mavlink_message_t rx; mavlink_status_t st;
            for (int i = 0; i < dg.data().size(); ++i) {
                if (mavlink_parse_char(MAVLINK_COMM_1,
                        static_cast<uint8_t>(dg.data().at(i)), &rx, &st)
                    && rx.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
                    mavlink_command_long_t c;
                    mavlink_msg_command_long_decode(&rx, &c);
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL) { ++setIntervalCount; }
                }
            }
        }
    }
    QVERIFY2(setIntervalCount >= 2, "连接后未发出 SET_MESSAGE_INTERVAL 请求");
}

void TestMavlinkLink::peerOverrideIsHonoured()
{
    MavlinkLink link;
    QVERIFY(link.setPeerOverride(QStringLiteral("127.0.0.1:41234")));
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:41234"));
    QVERIFY(link.hasPeer());

    // 非法格式必须被拒绝，且不改变已有状态
    QVERIFY(!link.setPeerOverride(QStringLiteral("no-port-here")));
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:41234"));
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`has no member named 'setRequestStreamsOnConnect'`

- [ ] **Step 3: 实现**

在 `mavlinklink.h` 的 `public:` 区追加：
```cpp
    // 连接建立后主动请求所需报文频率（默认开；排查时关掉可观察飞控默认流）
    void setRequestStreamsOnConnect(bool on) { m_requestStreams = on; }

    // 形如 "192.168.150.101:44912"；解析成功返回 true
    bool setPeerOverride(const QString &hostPort);
    bool hasPeer() const { return m_hasPeer; }
```

在 `private slots:` 区无新增；在 `private:` 区追加：
```cpp
    void requestStreams();
    bool m_requestStreams = true;
    bool m_streamsRequested = false;
```

在 `mavlinklink.cpp` 末尾追加：
```cpp
bool MavlinkLink::setPeerOverride(const QString &hostPort)
{
    const int colon = hostPort.lastIndexOf(QLatin1Char(':'));
    if (colon <= 0) {
        return false;
    }
    QHostAddress addr;
    if (!addr.setAddress(hostPort.left(colon))) {
        return false;
    }
    bool ok = false;
    const uint port = hostPort.mid(colon + 1).toUInt(&ok);
    if (!ok || port == 0 || port > 65535) {
        return false;
    }
    m_peerAddress = addr;
    m_peerPort = static_cast<quint16>(port);
    m_hasPeer = true;
    qInfo() << "[MAVLink] peer override:" << peerText();
    emit peerChanged();
    return true;
}

void MavlinkLink::requestStreams()
{
    // 只请求界面真正需要的报文（规格 §4.3）
    struct Req { uint32_t msgid; float intervalUs; };
    static const Req kRequests[] = {
        { MAVLINK_MSG_ID_ATTITUDE,              100000.0f },  // 10 Hz
        { MAVLINK_MSG_ID_VFR_HUD,               200000.0f },  //  5 Hz
        { MAVLINK_MSG_ID_GLOBAL_POSITION_INT,   200000.0f },  //  5 Hz
        { MAVLINK_MSG_ID_GPS_RAW_INT,           500000.0f },  //  2 Hz
        { MAVLINK_MSG_ID_SYS_STATUS,            500000.0f },  //  2 Hz
        { MAVLINK_MSG_ID_BATTERY_STATUS,       1000000.0f },  //  1 Hz
        { MAVLINK_MSG_ID_HOME_POSITION,        1000000.0f },  //  1 Hz
    };

    for (const Req &r : kRequests) {
        mavlink_message_t m;
        mavlink_msg_command_long_pack(
            255, MAV_COMP_ID_MISSIONPLANNER, &m,
            1 /*target_system*/, 1 /*target_component*/,
            MAV_CMD_SET_MESSAGE_INTERVAL, 0,
            static_cast<float>(r.msgid), r.intervalUs,
            0.0f, 0.0f, 0.0f, 0.0f, 0.0f);
        sendMessage(m);
    }
    m_streamsRequested = true;
    qInfo() << "[MAVLink] requested"
            << int(sizeof(kRequests) / sizeof(kRequests[0])) << "message intervals";
}
```

在 `handleDatagram` 的 HEARTBEAT 分支里，`setLinkState(Connected);` 之后追加：
```cpp
                if (m_requestStreams && !m_streamsRequested) {
                    requestStreams();
                }
```

在 `start()` 的 `setLinkState(Bound);` 之前追加（使每次启动都能重新请求）：
```cpp
    m_streamsRequested = false;
```

> 关于回退：若飞控对 `SET_MESSAGE_INTERVAL` 返回 `MAV_RESULT_UNSUPPORTED`，规格 §4.3 约定
> 回退 `REQUEST_DATA_STREAM`。本任务只实现请求与记录；**回退逻辑随 Plan 2 的
> `CommandSender` 一起做**，因为它需要统一处理 `COMMAND_ACK` 匹配，放在链路层会重复实现。
> 在此之前，请求失败不影响可用性——实测飞控默认流本就够用。

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected: `Totals: 26 passed, 0 failed, 0 skipped`

- [ ] **Step 5: 提交**

Run:
```powershell
git add PlanMap/src/link PlanMap/tests
git commit -m "feat(link): 连接后请求报文流并支持 peer 覆盖"
```

---

## Task 12: 告警条与机队模型接线

**Files:**
- Modify: `PlanMap/src/core/vehiclestate.{h,cpp}`
- Modify: `PlanMap/src/main.cpp`
- Modify: `PlanMap/qml/main.qml`
- Modify: `PlanMap/tests/tst_vehiclestate.{h,cpp}`

- [ ] **Step 1: 写失败的测试**

在 `tst_vehiclestate.h` 的 `private slots:` 追加：
```cpp
    void alarmTextReflectsSeverity();
```

在 `tst_vehiclestate.cpp` 追加：
```cpp
void TestVehicleState::alarmTextReflectsSeverity()
{
    VehicleState vs;
    mavlink_message_t m;
    char info[50] = { 0 };
    const char *s1 = "EKF3 IMU0 is using GPS";
    std::memcpy(info, s1, std::strlen(s1));
    mavlink_msg_statustext_pack(1, 1, &m, MAV_SEVERITY_INFO, info, 0, 0);
    vs.handleMessage(m);
    QCOMPARE(vs.alarmText(), QString());   // INFO 不打扰操作员

    char warn[50] = { 0 };
    const char *s2 = "GPS Glitch";
    std::memcpy(warn, s2, std::strlen(s2));
    mavlink_msg_statustext_pack(1, 1, &m, MAV_SEVERITY_WARNING, warn, 0, 0);
    vs.handleMessage(m);
    QCOMPARE(vs.alarmText(), QStringLiteral("GPS Glitch"));
}
```

- [ ] **Step 2: 运行测试，确认失败**

Run:
```powershell
.\run-tests.ps1
```
Expected: 构建失败，`has no member named 'alarmText'`

- [ ] **Step 3: 实现 alarmText**

在 `vehiclestate.h` 的属性区追加：
```cpp
    Q_PROPERTY(QString alarmText READ alarmText NOTIFY statustextChanged)
```
在 getter 区追加：
```cpp
    // 只有 WARNING(4) 及以上才作为告警展示；INFO/DEBUG/NOTICE 不打扰操作员
    QString alarmText() const;
```
在 `vehiclestate.cpp` 末尾追加：
```cpp
QString VehicleState::alarmText() const
{
    // MAV_SEVERITY: EMERGENCY=0 ALERT=1 CRITICAL=2 ERROR=3 WARNING=4 NOTICE=5 INFO=6 DEBUG=7
    if (m_statustextSeverity <= MAV_SEVERITY_WARNING) {
        return m_lastStatustext;
    }
    return QString();
}
```

- [ ] **Step 4: 运行测试，确认通过**

Run:
```powershell
.\run-tests.ps1
```
Expected: `Totals: 27 passed, 0 failed, 0 skipped`

- [ ] **Step 5: 接线 QML**

在 `main.qml` 的 `alarmText` 计算处，改为优先显示 `veh.alarmText`：
```qml
    readonly property string alarmText: {
        if (root.veh && root.veh.alarmText.length > 0) return root.veh.alarmText
        var parts = []
        for (var i = 0; i < alarmModel.count; ++i)
            parts.push(alarmModel.get(i).text)
        return parts.join("   ·   ")
    }
```

在 `droneModel` 附近注入机队行（本阶段只有一架）：
```qml
    // 机队列表：由 VehicleRegistry 驱动；属性变化会触发重算。
    readonly property var droneRows: {
        if (typeof vehicleRegistry === "undefined" || !vehicleRegistry.current) return []
        var v = vehicleRegistry.current
        return [{ key: "sysid-" + v.sysid,
                  name: "ArduCopter #" + v.sysid,
                  mode: v.flightMode,
                  armed: v.armed }]
    }
```
把原本读 `droneModel` 的控件改为 `model: root.droneRows`。

- [ ] **Step 6: 支持 MAVLINK_PEER 环境变量**

在 `main.cpp` 的 `mavlink->start(...)` 之前插入：
```cpp
    const QByteArray peerOverride = qgetenv("MAVLINK_PEER");
    if (!peerOverride.isEmpty()) {
        const QString spec = QString::fromLatin1(peerOverride);
        if (mavlink->setPeerOverride(spec)) {
            qInfo() << "[MAVLink] peer override from MAVLINK_PEER:" << spec;
        } else {
            qWarning() << "[MAVLink] MAVLINK_PEER 格式非法（应为 host:port），已忽略:" << spec;
        }
    }
```

- [ ] **Step 7: 重新构建并跑完整验收**

Run（在 `D:\UAVControl\tools`）:
```powershell
.\build.ps1
.\acceptance-telemetry.ps1
```
Expected: `验收通过。日志：D:\UAVControl\tools\sim\logs`

- [ ] **Step 8: 提交**

Run:
```powershell
git add PlanMap/src PlanMap/qml PlanMap/tests
git commit -m "feat: 告警条与机队模型接线，支持 MAVLINK_PEER"
```

---

## 完成标准

- [ ] `tools\run-tests.ps1` 全部通过（27 个测试）
- [ ] `tools\build.ps1` 构建产物中不再出现 `MAVLink headers not found`
- [ ] `tools\acceptance-telemetry.ps1` 通过（收包 > 0、`state=2`、`sysid=1`）
- [ ] 目视确认仪表与遥测面板由真实数据驱动，`demoDrive` 已从两个组件中移除
- [ ] 无仿真运行时 PlanMap 能正常启动（链路不可用不致命）

## 后续（Plan 2，不在本计划内）

`CommandSender`（解锁/上锁、切模式、起飞、返航）与 `MissionTransfer`（航线上传/下载）
及其 UI 动作，见规格第 5、6.3 节。其接口依赖本计划定稿的
`MavlinkLink::sendMessage()` 与 `VehicleState`（`customMode`/`armed`/`sysid()`）。
