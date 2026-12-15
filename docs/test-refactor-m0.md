# M0 执行记录（测试侧：用例拆分 / 负向守卫全库扫描 / 计数参数化）

> 对应 P0-2 的 M0 阶段，方案来源 [test-baseline-b0.md](test-baseline-b0.md) §5.2。
> 本轮**未进入 M1**：不动 C++ 接口、不动 QML 业务代码。
> 等价性口径：**断言判定的真值不变**；变化的只有"断言放在哪个用例里""扫描哪些文件""计数由谁承载"。

---

## 0. 结果摘要

| 项 | 改造前 | 改造后 | 说明 |
|---|---|---|---|
| 用例数（`TestMapQml`） | 21 | **88**（+3 基础设施用例，共 91 个定义） | 每个用例只覆盖一个界面能力 |
| 断言条目 | 624 | **684** | 净增 60 条全部是"各用例自带的文件可读前置"，无新增语义断言 |
| 锚 `main.qml` 的正向 `contains` | 467 | 467（逐条核对为 0 不一致） | 文本原样搬运 |
| 负向/归零守卫 | 33 条（`!source.contains` 25 + `count==0` 8） | **32 条宏守卫**（27 全库 + 5 main 系）+ 1 条循环内联（8 个禁用色） | 判定范围只扩不缩 |
| 组件域负向断言 | 19 | 19（原样保留） | 它们本就扫自己的组件文件，不受拆分影响 |
| main 域计数断言 | 29 | **28 行数据表**（`DetailTabButton {` 有一条同值重复，合并） | 改成数据驱动 + main 系求和 |
| 文件规模 | 1574 行 | 2212 行（cpp）+ 106 行（h） | 增量主要来自前置与注释归位 |

---

## 1. 改动文件清单

| 文件 | 类型 | 改动 |
|---|---|---|
| `PlanMap/tests/tst_mapqml.cpp` | 重写 | 用例拆分 + 守卫/计数改造；新增 `qmlSource/mainLineagePaths/allQmlPaths/countOccurrences/lineageCount/lineageBreakdown/occurrenceReport` 与 `PLANMAP_NO_OCCURRENCE` 宏、`kLineageCounts` 表 |
| `PlanMap/tests/tst_mapqml.h` | 重写 | 21 个槽 → 91 个槽（按新用例顺序声明） |
| `tools/verify-m0.ps1` | 新增 | 静态自检 + 构建 + 全量 + 逐类 Totals + 可选反向验证 |
| `docs/test-refactor-m0.md` | 新增 | 本文件（拆分/替换记录） |
| `m0-tests.patch` | 新增 | 本次改动的 git patch（根目录，未入库） |

未改：`tests/tests.pro`、`tests/main.cpp`、任何 `qml/`、任何 `src/`。

---

## 2. M0.1 用例拆分（21 → 88）

拆分规则：按 `main.qml` 的界面块（B1-B15）与既有注释里的能力名切，**同一能力的断言留在同一个用例**；不跨块合并、不调整断言顺序。原用例的文档注释（"为什么这么断言"）整块搬到该组第一个新用例上方。

| 旧用例 | 新用例数 | 新用例 | 断言条目 |
|---|---|---|---|
| `vehicleMarkerContractIsPresent` | 1 | `vehicleMarkerContractIsPresent` | 6 |
| `flightControlUiContractIsPresent` | 3 | `controlRequestRoutingContract`<br>`controlGateContract`<br>`controlStatusUiContract` | 42 |
| `confirmedModeIsDistinctFromRequestedMode` | 1 | `confirmedModeIsDistinctFromRequestedMode` | 5 |
| `telemetryDataBindingsContractIsPresent` | 3 | `telemetryNavigationBindingContract`<br>`telemetryHealthFlightTimeBindingContract`<br>`telemetryBadgeBindingContract` | 23 |
| `instrumentValidityContractIsPresent` | 5 | `attitudeCompassValidityContract`<br>`verticalBarGaugeContract`<br>`ringZoneGaugeContract`<br>`ringShaderContract`<br>`attitudeStyleContract` | 38 |
| `detailPaneLayoutContractIsPresent` | 10 | `detailScrollAndCardsContract`<br>`pfdRowLayoutContract`<br>`rightAreaChromeContract`<br>`videoCollapseContract`<br>`alarmPopupAndLegendContract`<br>`compactButtonSizingContract`<br>`mapTileFailureContract`<br>`alarmRulesContract`<br>`telemetryChartContract`<br>`batteryBadgeContract` | 92 |
| `visualizationShortTermContractsPresent` | 4 | `chartWindowContract`<br>`batteryDrainContract`<br>`ekfMatrixContract`<br>`homeMarkerContract` | 26 |
| `visualizationMidTermContractsPresent` | 5 | `altitudeTapeContract`<br>`missionProgressContract`<br>`alarmTimelineContract`<br>`chartExportContract`<br>`linkChartContract` | 31 |
| `visualizationDashboardContractsPresent` | 6 | `retiredDashboardContract`<br>`batteryBarsEkfCellsContract`<br>`pieBarChartContract`<br>`chartConfigPersistenceContract`<br>`chartProfileIoContract`<br>`chartDecimateContract` | 42 |
| `duplicateDesignGuardsContract` | 4 | `bannedColorLiteralsContract`<br>`themeAlarmTokenContract`<br>`timeFmtSingleSourceContract`<br>`retiredQmlFilesContract` | 12 |
| `videoStreamContractIsPresent` | 4 | `videoDisplayContract`<br>`videoDialogContract`<br>`videoDecoderEmptyStateContract`<br>`videoConfigPersistenceContract` | 24 |
| `videoFloatContractIsPresent` | 5 | `videoFloatStateContract`<br>`videoFloatDragContract`<br>`videoFloatSafetyGuardContract`<br>`videoFloatDockHintContract`<br>`videoFloatClampContract` | 27 |
| `themeSingletonLoadsAndSwitches` | 1 | `themeSingletonLoadsAndSwitches` | 7 |
| `settingsPageContractIsPresent` | 7 | `settingsEntryContract`<br>`settingsPersistenceKeysContract`<br>`videoPresetsSingleSourceContract`<br>`settingsImmediateApplyContract`<br>`mapViewMemoryContract`<br>`settingsCategoryContract`<br>`settingsDetailPrefsContract` | 63 |
| `settingsPageLoadsAndApplies` | 1 | `settingsPageLoadsAndApplies` | 14 |
| `p1SafetyPresentationContractIsPresent` | 6 | `fatalAlarmLevelsContract`<br>`fatalAlarmAckContract`<br>`alarmBarCaptionContract`<br>`fullscreenSafetyBarContract`<br>`videoOverlayHintContract`<br>`canvasAccessibilityContract` | 47 |
| `p2UxPolishContractIsPresent` | 4 | `chartToolbarContract`<br>`chartFlickContract`<br>`confirmSemanticColorContract`<br>`armDisabledReasonContract` | 17 |
| `typesetTokenContractIsPresent` | 4 | `themeTypesetTokensContract`<br>`mainTypesetWiringContract`<br>`settingsDataTextScaleContract`<br>`componentTypesetConsumptionContract` | 49 |
| `fleetDrawerContractIsPresent` | 5 | `fleetPanelComponentContract`<br>`fleetPanelWiringContract`<br>`fleetSwitchWiringContract`<br>`fleetVideoMemoryContract`<br>`mapSplitLayoutContract` | 31 |
| `motionContractIsPresent` | 4 | `modalTransitionContract`<br>`tabFadeContract`<br>`settingsMotionContract`<br>`componentMotionContract` | 22 |
| `tokenDriftContractIsPresent` | 5 | `themeNewTokenContract`<br>`formControlContract`<br>`mainTokenDriftContract`<br>`componentTokenDriftContract`<br>`spacingTokenContract` | 57 |

---

## 3. M0.2 负向守卫改全库扫描

### 3.1 两档扫描范围（为什么不统一成全库）

```
mainLineagePaths()  = main.qml + 拆分登记区（M0 阶段为空，M5 起登记拆出的文件）
allQmlPaths()       = qml.qrc 下所有 *.qml / *.js / *.frag / qmldir（QDirIterator 递归）
```

- **全库（27 条）**：意图本就是"全产品零残留"（退役组件、令牌字面量、间距/字号魔数、裸 CheckBox）。这些字面量当前全库命中 0，所以判定结果与改造前**完全相同**；拆分后新文件也被覆盖。
- **main 系（5 条）**：这些字面量在组件里有**合法**出现，全库扫描会误伤：

| 字面量 | 合法位置 | 为什么不能全库 |
|---|---|---|
| `"--"` | `AltitudeTape.qml` ×2、`SpeedTape.qml` ×2 | 仪表带空态用航空等宽惯例 `--` |
| `spacing: 2` | `AltitudeTape.qml`、`SpeedTape.qml`、`Theme.qml`(注释) | 仪表内部行距 |
| `subLabel:` | `TelemetryCard.qml` | 组件保留备用的属性名 |
| `#1F38BDF8` / `#FFFFFFFF` | `Theme.qml`（令牌定义处） | 令牌源头必须能写色值 |

> 另有两个色值 `#E60B1220` / `#E62B3A52`：原断言扫的是 `MapToolButton.qml` 本身（组件域），本轮**原样保留**；`LINEAGE_SCOPED` 里仍登记它们，供将来若把断言上移到 main 系时使用。

### 3.2 守卫实现

```cpp
QString occurrenceReport(const QString &needle, bool wholeLibrary, Qt::CaseSensitivity cs);
// 空串 = 通过；否则是"文件 (n 处)"清单
#define PLANMAP_NO_OCCURRENCE(needle, wholeLibrary, message)   // QVERIFY2 + 原说明文案
```

失败信息同时保留**原断言的说明文案**（如 `fleet tab must stay retired`）与**命中文件清单**，比改造前的布尔失败信息更可诊断。

### 3.3 新增扫描器自检

`sourceScannerContract()`：断言扫描器至少看到 30 个文件、必须包含 `main.qml`/`Theme.qml`/`qmldir`/`TimeFmt.js`/`ring.frag`，且 `lineageCount("MAVLink") > 0`。目的是防 M0.2 的**静默失效模式**——扫描器空集返回时，所有负向守卫都会"通过"。

### 3.4 组件域负向（19 条，未改）

`attitude:Canvas {`、`tape:font.pixelSize: 10`、`attitude:font.pixelSize: 11`、`matrix:font.pixelSize: 9`、`settings:Easing.OutQuad`、`checkBox:control.checked =`、`mapTool:#E60B1220/#E62B3A52`、`fleet:leftMargin: 10 / pixelSize: 13/12/10 / spacing: 6`、`health:#2934D399/#33F87171/#2494A3B8/spacing: 6`、`settings:spacing: 6`、`telemetryRow:spacing: 6`。
它们本来就扫自己的组件文件，语义与拆分无关，保持原样可避免无谓风险。

---

## 4. M0.3 计数参数化

### 4.1 为什么不能直接全库 count

实测（静态）：`enter: PopupEnterTransition` 全库 12 / `main.qml` 11（`SettingsPage.qml` 另有 1 处合法用例）；`font.pixelSize: Theme.fontBody` 全库 76 / main 37；`root.touchMode ? 72 :` 全库 2 / main 1。**全库计数会算错**，所以计数范围固定为"main 系"，随拆分同步扩张（拆分时把新文件加进 `mainLineagePaths()`）。

### 4.2 表结构与语义

```cpp
struct CountContract { const char *literal; int minCount; int maxCount; };
// maxCount < 0 → 无上限；maxCount == minCount → 精确等于
```

- 原来的 `== N` → `{lit, N, N}`；原来的 `>= N` → `{lit, N, -1}`，上下限语义与改造前逐条一致（没有把 `>=` 收紧成 `==`）。
- 数据驱动：一行一条契约，失败信息带 `main 系中 X 的出现次数 = 实际，期望 a~b`＋逐文件分布。
- 28 行清单见 `tst_mapqml.cpp` 的 `kLineageCounts`；其中 `DetailTabButton {` 在原文件里被两个用例各断言一次（同值 4），表里合并为 1 行，第二个用例仍保留显式断言位（现在由表覆盖，避免双份维护）。

### 4.3 保留在用例内的计数（7 条）

`theme.count("* screenScale * dataScale") == 6`、`row.count("Theme.fontBody") == 2`、`settings.count(240ms/120ms/150ms/Behavior)` 等——它们扫的是**单个组件文件**，不随 main.qml 拆分漂移，保持原样。

---

## 5. 等价性论证与自检证据

### 5.1 三类受控变换（其余一字未动）

| 变换 | 条数 | 旧 | 新 | 为什么等价 |
|---|---|---|---|---|
| 负向/归零 | 33 | `!source.contains(lit)` / `source.count(lit)==0` | `PLANMAP_NO_OCCURRENCE(lit, scope, msg)` | 判定条件仍是"该字面量不得出现"；范围从 main.qml 扩到"main 系/全库"，对现有代码逐条静态验证命中 0 |
| 计数 | 29 | `source.count(lit) ==/> = N` | `kLineageCounts` 行（main 系求和） | main 系 = main.qml（M0 阶段），求和值与原计数完全相同；上下限语义保留 |
| 变量名 | 5 | `mainSrc.contains(...)` | `source.contains(...)` | 两者在原文件里都是 `:/qml/main.qml` 的同一份文本 |
| 前置归一 | 3 | `QFile qml(...); QVERIFY2(qml.open(...))` | `qmlSource(":/qml/main.qml"); QVERIFY2(!source.isEmpty())` | 都是"文件可读且非空" |

### 5.2 自动化自检（在 Linux 沙箱执行，不依赖 Qt）

脚本对**真实 qml 源**求值，模拟 QtTest 的 `contains / count / isEmpty / 负向`语义：

```
[1] 字面量覆盖：旧 756 / 新 789，缺失 0
[2] 定义 91 / 声明 91；重复定义 0；定义未声明 []；声明未定义 []
[3] 计数契约 28 行
[4] 源文本断言求值 649 条，失败 0
```

额外三项人工核对（脚本化）：

- **正向断言逐条比对**：按"变量→文件"解析，467 条 `contains` 的 `(文件, 字面量)` 组合与改造前**完全一致，0 处不一致**。
- **负向迁移核对**：旧 main 域负向/归零 33 条，新宏守卫 32 条 + 1 条循环内联（8 个禁用色值），无遗漏（`旧有新无 = []`）。
- **结构自检**：去字符串后逐函数括号平衡；每函数用到的变量都在本函数声明。

### 5.3 已知的"非等价"点（只有范围，没有真值）

1. 27 条全库守卫在**未来**若把同一字面量写进组件，会红而改造前不会红——这是本轮的**目的**（补上拆分后的漏检），不是回归。
2. 每个新用例多 1 条 `!source.isEmpty()` 前置（共净增 61 条），只影响失败信息，不影响判定。
3. 表格式计数把 `DetailTabButton {` 的重复断言合并为 1 行，覆盖面不变。

---

## 6. 未改动 / 已知局限

- **391 条正向 `source.contains(...)` 仍锚 `main.qml` 文本**：按 B0 计划在真正拆分（M5）时做"锚点重定向"——那时把新文件登记进 `mainLineagePaths()`，并把正向断言从 `source.contains` 换成 `lineageContains`（本轮的 `lineageCount` 已具备该能力，未启用）。
- **M0.2 只覆盖"是否出现"，不覆盖"出现在哪个文件"**：例如 `spacing: Theme.spaceTight` 出现在 main 或组件都算通过。这是原有语义，未加严。
- **未跑 Qt**：本环境无 qmake/Qt5，`[4]` 是语义模拟而非 QtTest 实跑；实跑口径见 §7。
- `tst_mapqml.cpp` 里的 `qmldir` 也被纳入全库扫描（`ThemeCheckBox 1.0 ...` 断言依赖它），因此 `qmldir` 的登记变更会参与负向守卫。

---

## 7. Windows 验证步骤

### 7.1 一条命令

```powershell
pwsh -NoProfile -File tools\verify-m0.ps1
```

运行前提：
- pwsh 7（`$PSVersionTable.PSVersion.Major -ge 7`）；
- `D:\Qt\5.12.12\mingw73_64\bin` 与 `D:\Qt\Tools\mingw730_64\bin`（可用 `-QtBin` / `-MingwBin` 覆盖）；
- 不要有以管理员身份跑过的 `PlanMap.exe` 占用 exe（会锁链接）。

预期输出：

```
=== M0 测试重构验收 ===
[1/5] 环境检查 ............ OK
[2/5] 静态自检 ............ OK（断言 652 / 守卫 32 / 计数 28 / 函数 91）
[3/5] 构建 ................ OK
[4/5] 全量运行 ............ exit=0
[5/5] 逐类 Totals ......... 16 类，failed=0
============================================
M0 验收：PASS
```

通过判据（脚本内置）：
1. 静态自检全 OK；
2. 全量退出码 0；
3. 逐类 `Totals` 的 `failed` 全为 0；
4. `TestMapQml` 项数与静态推导值 119（= 89 普通用例 + 28 数据行 + initTestCase/cleanupTestCase）一致——**不一致只告警不判失败**，因为 QtTest 的 Totals 口径需以首次实测为准。

### 7.2 可选：守卫有效性反向验证

```powershell
pwsh -NoProfile -File tools\verify-m0.ps1 -Incremental -NegativeControl
```

脚本会临时往 `ThemeComboBox.qml` 追加 `// spacing: 6`、重建、期望测试**变红**，然后还原并重建。若仍全绿，说明全库扫描没覆盖到组件文件（脚本判 FAIL）。中断时请手工检查是否有 `ThemeComboBox.qml.m0bak` 残留。

### 7.3 手工核对清单（脚本之外）

1. `build-tests-m0\results\TestMapQml.txt` 里应出现 `lineageCountContracts(…)` 的 28 行数据用例名与 `sourceScannerContract`；
2. 任取一条 GUI 侧改动（如把某 Dialog 搬到组件）做预演，确认负向守卫与计数**不变红**（正向 contains 仍会红，属预期，待 M5 重定向）；
3. 记录 `Totals` 到 `PlanMap\tests\baseline\`。

---

## 8. 回滚

```powershell
# 用 patch 回滚（若已应用）
git apply -R m0-tests.patch
# 或直接丢弃工作区改动（本轮未提交）
git checkout -- PlanMap/tests/tst_mapqml.cpp PlanMap/tests/tst_mapqml.h
Remove-Item tools\verify-m0.ps1, docs\test-refactor-m0.md
```

---

## 9. 交接

- 分支：`trae/agent-4dc7aaa3314faf71`（未提交，工作区改动 + 未跟踪新文件）。
- patch：`m0-tests.patch`（`git diff --cached --binary`，含 4 个文件）。
- 建议提交信息：

```
test(m0): 拆分 QML 契约用例并让守卫/计数与拆分解耦

- M0.1 tst_mapqml 21 个用例按界面能力拆成 88 个（断言文本原样搬运，
  467 条正向 contains 逐条核对 (文件, 字面量) 无差异）
- M0.2 33 条负向/归零守卫改为 occurrenceReport 扫描：27 条全库 +
  5 条 main 系（组件里有合法出现的 "--"/spacing: 2/subLabel/令牌色值），
  新增 sourceScannerContract 防扫描器空集导致的静默通过
- M0.3 29 条 main 域计数改为 kLineageCounts 数据表 + 数据驱动用例，
  范围固定为 main 系（全库会把组件里的合法实例算进来）
- 新增 tools/verify-m0.ps1（静态自检 + 构建 + 逐类 Totals + 可选反向验证）
```
