# 构建与环境改动验收报告

- 日期：2026-12-15
- 范围：B0（构建参数化/依赖显式降级）、B1（构建门禁）、环境预检（check-env）三批改动的验证
- 结论一句话：**依赖判定、真实编译、真实测试、真实 qmllint 已在沙箱内跑通**（Wine + 官方 Windows
  Qt 5.12.12/MinGW 7.3）；`deploy.ps1` 的启动自检、OpenSSL 版本校验与 CI 实跑仍**未验证**，原因见第 6 节。

## 1. 结论总览

| # | 验证项 | 方式 | 结果 |
|---|---|---|---|
| 1 | `check-env.ps1` 九类场景判定 | 桩环境真实执行 | **9/9 PASS** |
| 2 | `verify-b1.ps1` 静态段（守卫/硬编码/qrc/依赖矩阵） | 真实 Linux qmake 5.12.12 + 桩工具链 | **12/12 PASS** |
| 3 | `verify-b1.ps1` 含构建段 | 桩工具链 | **15/15 PASS** |
| 4 | `gate.ps1` 编排（qmllint→构建→测试） | 桩工具链 | **通过**（exit 0，产出 gate-summary.txt）；失败路径 exit 1 且其余步骤仍执行 |
| 5 | 真实 qmake 解析两个 `.pro` | 官方 Windows Qt 5.12.12（Wine） | **成功**，依赖行与预期一致 |
| 6 | 真实编译（应用） | MinGW 7.3 + Wine | **成功**，39 个编译单元，`PlanMap.exe` 795 KB（无 FFmpeg）/807 KB（含 FFmpeg） |
| 7 | 真实编译（测试） | 同上 | **成功**，63 个编译单元，`planmap_tests.exe` 1.53/1.60 MB |
| 8 | 真实 QtTest 全量（无 FFmpeg） | Wine 运行 exe | **16 类 228 项全过** |
| 9 | 真实 QtTest 全量（含 FFmpeg） | 同上 + FFmpeg 9.1 DLL | **16 类 232 项全过** |
| 10 | 真实 `qmllint.exe` 5.12.12 | Wine 运行 | **29 个 QML 全绿**；故意写坏的语法文件 exit 255（负向对照成立） |
| 11 | 应用启动冒烟 | Wine 运行 PlanMap.exe | **不确定**：进程存活 25 s，但一次运行出现 Wine 层 page fault，且 Windows GUI 子系统的 Qt 日志抓不到（见 5.3） |
| 12 | `deploy.ps1`（windeployqt + OpenSSL + 启动自检） | — | **未验证**：需要真实 Windows 文件版本信息与 GUI 会话 |
| 13 | CI 工作流实跑 | — | **未验证**：GitHub Actions 环境不可在沙箱复现 |

## 2. 验证环境

| 组件 | 版本/来源 | 用途 |
|---|---|---|
| Wine | 10.0（Debian `wine64` 10.0~repack-6） | 运行 Windows 工具链 |
| Qt（Windows） | **官方 5.12.12 win64_mingw73**，aqt 安装 qtbase/qtdeclarative/qtquickcontrols2/qtlocation/qtlocation/qtserialport | 真实 qmake/moc/rcc/qmllint |
| MinGW | 官方 `qt.tools.win64_mingw730`（x86_64-7.3.0-release-posix-seh） | 真实 g++/mingw32-make |
| FFmpeg | gyan.dev `ffmpeg-9.1-full_build-shared`（win64 DLL + .def/.lib） | 验证 `HAVE_FFMPEG` 路径；用 `dlltool` 生成 `.dll.a` |
| Qt（Linux） | 官方 5.12.12 gcc_64 | `qmake -E` 静态评估 |
| PowerShell | pwsh 7.4.6（Linux） | 运行全部 .ps1 |
| 沙箱 | Debian 13（Linux x64），X display `:99` 可用 | — |

> 说明：Windows Qt/MinGW/FFmpeg 都是**真实的 Windows 二进制**，只是在 Wine 上执行；
> 因此"编译是否通过""测试是否通过"是真实验证，"Windows 原生行为（GUI/版本信息/自检）"不是。

## 3. 第 1 组：既有检查重跑

### 3.1 `check-env.ps1`（桩环境，9 个场景）

命令（节选）：`pwsh -NoProfile -File tools/check-env.ps1 -SkipHostCheck -QtRoot /tmp/envqt ...`

| 场景 | 期望 | 实测 |
|---|---|---|
| 环境齐备 | exit 0 | exit 0，`[PASS] C2` |
| FFmpeg 未装 | WARN，exit 0 | `[WARN] C2`，exit 0 |
| 同上 + `-RequireFFmpeg` | FAIL | exit 1 |
| 同上 + `-Strict` | WARN 计入退出码 | exit 2 |
| FFmpeg 半装（ERROR 行） | FAIL | exit 1 |
| OpenSSL 目录缺失 | FAIL | `[FAIL] D1`，exit 1 |
| qrc 引用缺失文件 | FAIL | `[FAIL] E1`，exit 1 |
| qml 目录有未登记文件 | WARN，exit 0 | `[WARN] E2`，exit 0 |
| `-JsonPath` | 可解析 | `json ok` |

**9/9 PASS。**

### 3.2 `verify-b1.ps1`

```
[PASS] A1..A3  [PASS] B1（-ldwmapi win32 守卫）[PASS] B2/B3（无硬编码 Qt 路径，兜底恰 2 处）
[PASS] B4（OpenSSL 兜底唯一且有告警）[PASS] C1（qml.qrc == qml 目录，32 项）
[PASS] D1/D2/D3（两工程依赖状态一致）[PASS] E1（qmllint 退出码 0）
结果：PASS=12 FAIL=0            # -SkipBuild -SkipTests
结果：PASS=15 FAIL=0            # 含 F1-F3（桩构建 + build-info 一致性）
```

依赖矩阵实测（Linux 侧，真实 qmake 5.12.12）：
`应用 FFMPEG=DEGRADED MAVLINK=OK OPENSSL=DEGRADED PLATFORM=DEGRADED SERIALPORT=DEGRADED`，
`测试 FFMPEG=DEGRADED MAVLINK=OK OPENSSL=DEGRADED`（SERIALPORT/PLATFORM 属工程间正常差异，已排除比较）。

### 3.3 `gate.ps1`（桩工具链）

- 全绿路径：三行 `PASS`（qmllint/build/tests），`B1 门禁通过`，exit 0，
  产出 `build-release/gate-summary.txt` 与 `gate-1/2/3-*.log`。
- 失败路径（桩 qmllint 返回非 0）：`FAIL qmllint（exit=29）`，build/tests 仍执行并 PASS，整体 exit 1。

## 4. 第 2 组：Wine 下的真实构建

### 4.1 卡点与解决（按发生顺序）

| 现象 | 原因 | 处理 |
|---|---|---|
| `wine64` 不存在 | Debian 的 `wine64` 包只装 `/usr/lib/wine/wine64`，`/usr/bin` 包装器在 `wine` 包（拉 32 位多架构） | 直接调用 `/usr/lib/wine/wine64` |
| `cmd` 报 `syswow64\rundll32.exe` 缺失 | 无 wine32 | 忽略：目标是 64 位 Qt，不影响 |
| qmllint/qmake 启动即 `c0000135`（缺 DLL） | Windows Qt/MinGW 二进制需要 **libstdc++-6.dll / libgcc_s_seh-1.dll / libwinpthread-1.dll** | 把 `Tools\mingw730_64\bin` 也放进 `WINEPATH` |
| `Unknown module(s) in QT: positioning` | Qt 5.12 的 QtPositioning 打在 **qtlocation** 归档里，`--archives qtpositioning` 静默无产出 | 改 `--archives qtlocation` |
| FFmpeg 归档解压失败 | gyan 的 `.7z` 用了 BCJ2 滤镜，py7zr 不支持 | 装 `p7zip-full`，用 `7z x` |
| gyan 只提供 `.lib`/`.def`（MSVC 风格） | 不是 MinGW shared 包 | 用 `x86_64-w64-mingw32-dlltool -d <name>.def -l lib<name>.dll.a -D <dll>` 生成导入库 |

### 4.2 真实构建命令与结果

```bash
# 生成 Makefile（真实 Windows qmake）
WINEPATH='Z:\tmp\wineqt\Tools\mingw730_64\bin;Z:\tmp\wineqt\5.12.12\mingw73_64\bin' \
  wine64 Z:\\tmp\\wineqt\\5.12.12\\mingw73_64\\bin\\qmake.exe \
         Z:\\workspace\\UAVControl-sklyrx07\\PlanMap\\PlanMap.pro -spec win32-g++ CONFIG+=release
# 编译链接
wine64 Z:\\tmp\\wineqt\\Tools\\mingw730_64\\bin\\mingw32-make.exe -f Makefile.Release -j4
```

| 工程 | 编译单元 | 结果 | 产物 |
|---|---|---|---|
| PlanMap.pro（无 FFmpeg） | 39 × `g++ -c` | `make exit=0` | `PlanMap.exe` 795 136 B |
| PlanMap.pro（含 FFmpeg 9.1） | 39 | `make exit=0` | `PlanMap.exe` 806 912 B |
| tests.pro（无 FFmpeg） | 63 | `make exit=0` | `planmap_tests.exe` 1 569 792 B |
| tests.pro（含 FFmpeg） | 63 | `make exit=0` | `planmap_tests.exe` 1 600 000 B |

链接行证据（截取自实际日志）：`g++ -Wl,-s -Wl,-subsystem,windows ... -o release\PlanMap.exe ... -ldwmapi
... release\PlanMap_res.o ... libQt5QuickControls2.a libQt5Quick.a ... libQt5SerialPort.a libQt5Core.a`
—— 说明 `win32: LIBS += -ldwmapi` 在 win32 下生效、`PlanMap.rc` 被 windres 编入、Qt 模块链接齐全。

qmake 依赖报告（真实 Windows kit）：
`FFMPEG|OK`（装了 FFmpeg 时）/`FFMPEG|DEGRADED`（未装时）、`MAVLINK|OK`、`SERIALPORT|OK`（真实 Windows Qt 自带）。

## 5. 第 3 组：真实测试与 QML 检查

### 5.1 QtTest 全量（逐类，`-o` 落盘）

| 测试类 | 无 FFmpeg | 含 FFmpeg |
|---|---|---|
| TestSmoke | 4 | 4 |
| TestMavlinkLink | 16 | 16 |
| TestVehicleState | 37 | 37 |
| TestVehicleRegistry | 13 | 13 |
| TestMapQml | 23 | 23 |
| TestFlightControl | 24 | 24 |
| TestMissionControl | 30 | 30 |
| TestParameterControl | 23 | 23 |
| TestTileDownloader | 6 | 6 |
| TestChartExporter | 8 | 8 |
| TestRtspClient | 9 | 9 |
| TestRtpSession | 11 | 11 |
| TestRtpDepacketizer | 12 | 12 |
| TestAvDecoder | 3 | **6** |
| TestVideoController | 6 | 6 |
| TestSrtReceiver | 3 | **4** |
| **合计** | **228 全过** | **232 全过** |

- 16 类全部 `exit=0`、`0 failed`、`0 skipped`。
- FFmpeg 就位时多 4 项（AvDecoder +3、SrtReceiver +1）——这修正了文档里"少 3 项"的旧说法。
- `TestMapQml` 23 项全过 = QML 组件在**真实 Qt 5.12.12 运行时**被实例化成功（比 qmllint 更强的证据）。

### 5.2 真实 `qmllint.exe`（5.12.12，Windows 版）

```
29 个 .qml 文件 → 全部 exit 0
负向对照：故意语法错误的 /tmp/bad.qml → exit 255
```

说明：退出码可用于门禁判定；**在 Wine 下 qmllint 的错误文本没有落到 stdout/stderr**
（`QT_ASSUME_STDERR_HAS_CONSOLE=1` 也不行），因此"失败时不显示具体原因"这一点无法在沙箱确认，
需要在原生 Windows 上复核（`tools/qmllint.ps1` 会把捕获到的输出原样打印，若为空则只报退出码）。

### 5.3 应用启动冒烟（不确定）

两次运行 `PlanMap.exe`（`QT_QPA_PLATFORM=offscreen` + `QML2_IMPORT_PATH` + `QT_PLUGIN_PATH`）：

- 第一次：存活 25 s 后被 timeout 杀掉，但 stderr 出现
  `wine: Unhandled page fault ... starting debugger`（Wine 层线程异常，可能来自 Win32 原生调用）。
- 第二次：存活至超时，stderr 为空。
- 两种情况下都抓不到 `[SSL] ...` 这类 Qt 日志（Windows GUI 子系统 + Wine 无控制台的已知限制）。

结论：**"能启动且不立即退出"成立；"QML 加载无报错"无法据此判定**。
QML 侧的可靠性由 5.2 与 TestMapQml 覆盖；正式启动冒烟仍需在原生 Windows 上跑 `tools\deploy.ps1`。

## 6. 未验证项与原因

| 项 | 原因 |
|---|---|
| `deploy.ps1`（windeployqt、OpenSSL 版本校验、启动自检） | 依赖 Windows `VersionInfo.ProductVersion`、真实 GUI 会话与 `windeployqt` 行为；Wine 下不可信 |
| 全部 PowerShell 脚本在**原生 Windows PowerShell** 下的端到端执行 | 沙箱是 Linux：`& qmake.exe` 不能直接执行 PE，脚本只能用桩或手工等价命令替代 |
| `build-info.txt` 含真实 Qt 版本（`qmake -query`）字段 | 同上：脚本未在真实 Windows 跑过；字段逻辑已用桩 qmake 验证 |
| CI 工作流（`.github/workflows/build-gate.yml`）实跑 | 需要 GitHub Actions Windows runner |
| GUI 视觉/无边框/DPI、告警脉冲等界面行为 | Wine 无法替代真实 Windows 渲染 |
| 真机/数传/图传联调 | 无硬件 |

## 7. 本轮发现的问题（已修 / 已记录）

| # | 问题 | 证据 | 处理 |
|---|---|---|---|
| 1 | **Windows 上 qmake 默认 `debug_and_release`，同一工程被评估多遍**，导致 `PLANMAP-DEP` 行重复，`build-info.txt` 与汇总会重复计数 | 真实 Windows qmake 日志中同一条依赖出现 2–3 次 | **已修**：`tools/common.ps1` 的 `Read-PlanMapDepReport` 按名字去重（并已加单测：3 行 → 2 条） |
| 2 | 用例基线过期：文档写"15 类 214/211、缺 FFmpeg 少 3 项" | 实测 16 类 232/228，缺 FFmpeg 少 4 项（AvDecoder -3、SrtReceiver -1） | **已更新** README、build-baseline、env-setup、check-env/common 的提示文案 |
| 3 | Wine 下 qmllint 报错文本缺失、GUI 应用日志抓不到 | 见 5.2/5.3 | 记录在案，待原生 Windows 复核；不影响退出码门禁 |
| 4 | QtPositioning 在 Qt 5.12 属 `qtlocation` 归档（aqt 传 `qtpositioning` 会静默无产出） | qmake 报 `Unknown module(s) in QT: positioning` | 已写入本报告；`docs/env-setup.md` 的获取方式未涉及 aqt 细节，暂不改 |

## 8. 复现命令（关键摘录）

```bash
# 1) 装 Wine 与 Windows 工具链（沙箱）
apt-get install -y --no-install-recommends wine64 p7zip-full binutils-mingw-w64-x86-64
pip install aqtinstall
aqt install-qt windows desktop 5.12.12 win64_mingw73 -O /tmp/wineqt --archives qtbase qtdeclarative qtquickcontrols2 qtlocation qtserialport
aqt install-tool windows desktop tools_mingw qt.tools.win64_mingw730 -O /tmp/wineqt

# 2) qmake + make（应用 / 测试）
WINEPATH='Z:\tmp\wineqt\Tools\mingw730_64\bin;Z:\tmp\wineqt\5.12.12\mingw73_64\bin' \
  /usr/lib/wine/wine64 /tmp/wineqt/5.12.12/mingw73_64/bin/qmake.exe <pro> -spec win32-g++ CONFIG+=release
/usr/lib/wine/wine64 /tmp/wineqt/Tools/mingw730_64/bin/mingw32-make.exe -f Makefile.Release -j4

# 3) 跑测试（逐类，结果落盘）
PLANMAP_TEST_CLASS=TestAvDecoder /usr/lib/wine/wine64 ./planmap_tests.exe -o 'Z:\tmp\logs\t.txt,txt'

# 4) 真实 qmllint
/usr/lib/wine/wine64 .../bin/qmllint.exe 'Z:\workspace\UAVControl-sklyrx07\PlanMap\qml\main.qml'
```

## 9. 遗留物与边界

- 临时安装均在仓库外：`/tmp/wineqt`（3.4 GB）、`/tmp/wineprefix`、`/tmp/wbuild*`、`/tmp/logs/*`。
- 为验证 FFmpeg 路径，`PlanMap/third_party/ffmpeg/`（238 MB）曾临时放入（`.gitignore` 已忽略、未提交），
  **验证完成后已删除**，仓库内不留二进制。
- 本轮只改了构建工具与文档（`tools/common.ps1` 去重与文案、`tools/check-env.ps1` 文案、
  README / docs 的用例数），**未改业务代码**。
