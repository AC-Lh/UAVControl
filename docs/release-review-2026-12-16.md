# PlanMap 上线前代码审查报告

- **审查对象**：UAVControl / PlanMap，HEAD = `b721c44`（`git rev-list --all --count` = 2，当前分支 `main`，`feature/draw-control-refactor` 未合入本沙箱）
- **审查方式**：纯静态阅读（源码 + 构建脚本 + 测试 + 资源文件），沙箱内无 Qt 工具链，**未构建、未运行、未跑测试**
- **审查日期**：2026-12-16
- **改动范围**：仅新增本报告，未修改任何业务代码

---

## 1. 总体结论

**不可上线（当前 HEAD）**。修复下列 7 个阻断项（B1-B7，其中 B1/B2/B3/B6 为 S1/S2 级安全与数据缺陷）后可转为「有条件上线」。

三条独立理由，任一条单独成立即不可发：

1. **切机不切航线**：多机作业时把 A 机航线显式留给 B 机，且会被自动草稿写入 B 机目录——这是能导致"给错误的飞机上传错误航线"的安全缺陷（B1）。
2. **全局 Delete/Backspace 在任意文本框内都会删除选中航点**，且 2 秒后自动落盘草稿——静默数据丢失（B2）。
3. **图传 AAC 拆包存在越界读**，输入来自外部媒体流（B3）；叠加**发布不可复现**（无 CI、Qt 路径硬编码、exe 无版本信息、OpenSSL 默认取本机第三方应用副本，B5），不具备可发布的质量门槛。

整体评价：**C++ 核心层（链路/状态/控制/文件 IO）工程质量明显高于 QML 层**。链路解析边界检查、控制类门禁与超时收口、文件守卫（尺寸上限、路径消毒、写后查错、CSV 公式注入）都做得扎实；主要缺陷集中在 `qml/main.qml` 这一个 6219 行文件里，源于"视图层持有业务规则 + 缺少跨机隔离的状态生命周期"。

---

## 2. 阻断项清单

> 严重度：**S1** = 可致人身/财产后果或不可逆数据丢失；**S2** = 可致崩溃/功能不可用；**S3** = 发布流程缺口。

### B1. 切换机队成员不切换航线模型，且草稿跨机污染（S1，安全 + 数据）

**位置**

- `PlanMap/qml/main.qml:515-527`（`onCurrentChanged` 只做 4 件事：`root.vehicle`、`clearChartSamples()`、`refreshTelemetryModels()`、清 SITL 勾选）
- `PlanMap/qml/main.qml:1229-1245`（`saveDraft()` / `restoreDraft()` 已实现，但**只在启动时**调用一次：`main.qml:1316`）
- `PlanMap/qml/main.qml:204-205`（`currentDroneKey` 随当前机变化，草稿目录随之变化）

**影响**

1. 从机群面板切到 B 机后，`missionModel` 仍是 A 机的航点，但 `root.currentDroneLabel` 已显示"飞机 B"，航线文件对话框（`main.qml:5297-5302`）也写着"当前飞机 B"。操作员点「上传任务」（`main.qml:3067-3069`）即把 A 机航线写进 B 机飞控。
2. 更隐蔽的一层：切机后只要编辑任一航点，`onMissionRevisionChanged`（`main.qml:1254`）启动 2 秒防抖，`saveDraft()` 会把 A 机航点写进 `missions/<B机sysid>/_draft.waypoints`。下次启动 `restoreDraft()` 把这份错误的草稿当成 B 机航线静默载入——**污染是持久的**。
3. 代码注释 `main.qml:1234` 已经写明"只需：切走前 saveDraft()、切入后 restoreDraft()"，说明这是**已知未接线**，不是设计选择。

**最小修复**

推荐做法：把"保存旧机草稿"提到切换动作本身（`switchToFleetVehicle`，`main.qml:5477`），在 `setCurrentSysid()` **之前** 落盘，`currentChanged` 里只做载入：

```qml
// main.qml:5477 switchToFleetVehicle
function switchToFleetVehicle(sysid) {
    if (sysid === root.activeDroneSysid) return
    root.saveDraft()                     // 旧机的编辑内容落到旧机目录（此时 key 仍是旧机）
    if (!vehicleRegistry.setCurrentSysid(sysid)) return
    root.restoreDraft()                  // 新机草稿（若有）载入；无草稿则清空编辑器
    ...
}

// main.qml:517 onCurrentChanged —— 兜底：非面板路径的切换（首心跳自动选定）也要清空
onCurrentChanged: {
    root.vehicle = vehicleRegistry.current
    if (!root.missionModel.count) root.restoreDraft()
    ...
}
```

注意两个坑：① 若在 `currentChanged` 里再调 `saveDraft()`，此时 `currentDroneKey` 已指向新机，会把 A 的航点写进 B 目录——顺序不能反；② `restoreDraft()` 在无草稿时不会清空 `missionModel`（`main.qml:1241` 提前 return），所以切到一架没有草稿的飞机时必须显式 `missionModel.clear()`，否则仍会残留上一架的航线。另外建议在 `missionModel` 非空且与目标机目录不一致时，给上传按钮加一条显式确认文案（机器不同名）。

---

### B2. 全局 Delete/Backspace 在输入框内仍会删除航点（S1，数据丢失）

**位置**：`PlanMap/qml/main.qml:5175-5183`

```qml
Shortcut {
    sequences: [StandardKey.Delete, "Backspace"]
    enabled: root.selectedWaypoint > 0 && !missionFileDialog.visible
    onActivated: root.deleteSelectedWaypoint()
}
```

**影响**

- 只排除了 `missionFileDialog`。仍暴露的文本输入点至少 6 处：`main.qml:5310`（航线名）、`main.qml:5562`（图传地址）、`main.qml:6120`（曲线配置名）、`components/SettingsPage.qml:693/825/948`（含监听端口 `portInput`）。
- `Shortcut` 默认 `Qt.WindowShortcut`，**先于焦点项拦截按键**（`main.qml:5177-5179` 注释已承认该机制）。因此在设置页端口框里按退格：字符不删、航点被删，而 `Delete` 键同理。
- 删除后 `missionRevision++` → 2 秒后 `saveDraft()` 把删除结果落盘，无法撤销、无提示。

**最小修复**

把"是否在文本输入中"做成可判定条件，而不是逐个枚举对话框：

```qml
enabled: root.selectedWaypoint > 0
         && !root.textInputActive          // 见下
         && !missionFileDialog.visible
// textInputActive 由各 ThemeField 的 activeFocus 汇总（或统一在 ThemeField 内
// 提供 readonly property bool editing: activeFocus || focus）
```

最省事的等价方案：在 `ThemeField.qml` 顶部声明 `property bool editing: activeFocus`，由 `SettingsPage` / 各 Dialog 汇总成一个 `root.textInputActive`。同时补一条契约断言（见 §5）。

---

### B3. 图传 AAC 拆包：AU header 越界读（S2，崩溃/UB，外部输入）

**位置**：`PlanMap/src/video/rtpdepacketizer.cpp:246-265`

```cpp
const int auCount = headerBits / 16;      // headerBits 来自线上 16 bit，最大 4095
if (auCount < 1) { ... return; }
int pos = 2 + auCount * 2;                // 没有校验 2 + auCount*2 <= p.size()
for (int i = 0; i < auCount; ++i) {
    const int hdrPos = 2 + i * 2;
    const int size = ((static_cast<quint8>(p.at(hdrPos)) << 8)   // ← 越界
        | static_cast<quint8>(p.at(hdrPos + 1))) >> 3;
```

`feedAac` 只校验了 `p.size() < 4`。当对端发送 `headerBits = 0xFFFF`（auCount=4095）而 payload 只有 4 字节时，`p.at(hdrPos)` 最大索引约 8192。`QByteArray::at()` 的 `Q_ASSERT` 在 release 下被编译掉（工程 `CONFIG += c++14` 且未定义 `QT_FORCE_ASSERTS`），表现为**堆越界读**：轻则 `p.mid(pos, size)` 越界判定失效、把堆内存当 PCM/帧数据发出去，重则随机崩溃。触发源是 RTSP 服务端/机载推流（外部输入），也可能是链路误码。

同文件 H.264/H.265 路径（`p.size() < 2` / `< 3`、STAP-A 与 AP 的 `pos + 2 + size > p.size()`）检查是完备的，**只有 AAC 这一条漏了**。

**最小修复**

`int pos = 2 + auCount * 2;` 之后补一行边界判定，`return` 前先 `emit malformed(...)`：

```cpp
if (pos > p.size()) {                    // AU-headers 区本身就越界
    emit malformed(QStringLiteral("AAC AU header 区越界"));
    return;
}
```

（`pos + size > p.size()` 的既有判定在 `pos` 合法后即可正确兜住后续数据段。）

---

### B4. 航线「上传/下载/清除」置灰无原因，且只读的下载被 SITL 门禁挡住（S2，可操作性 + 安全旁证）

**位置**

- `PlanMap/qml/main.qml:3067`（上传）、`3079`（下载）、`3091`（清除）、`3460`（详情页下载入口）
- `PlanMap/src/control/missioncontrol.cpp:42-45`（`canDownload()` = `blockReason().isEmpty()`）、`47-51`（`blockReason()` 第一关就是 `!m_enabled`）
- QML 侧只暴露了 `flightControl.blockReason`（`main.qml:271/316`），**没有任何地方消费 `missionControl.blockReason`**（全文件搜索仅 2 处，均属 flightControl）

**影响**

1. 未设置 `PLANMAP_SITL_CONTROLS=1` 时（现场默认），「从飞控下载」永久灰掉且**不给任何原因**。下载是只读操作，却被用来阻塞写操作的开关**一并**挡掉——现场最常见的动作"核对飞控里当前是不是这条航线"直接不可用（`main.qml:504-506` 的注释也说明遥测/命令本应构成复盘证据链）。
2. 上传/清除被门禁挡住是合理的；但操作员看到的是三个灰按钮，无从判断"是链路断了""是没选飞机"还是"是没开 SITL 开关"，只能翻设置页/文档——这正是人因规范点名的"系统状态反馈不足"。
3. 对比：飞行控制按钮在 `main.qml:268-333` 有完整的 `controlActionDisabledReason` + `controlGateSummary` 文案链路，**航线侧完全缺失这套对应物**，属同仓实现不一致。

**最小修复**

- 门禁分层：`MissionControl` 增加 `bool canDownload` 的独立判据（`busy` / 链路 / 心跳 / 机型，不含 `m_enabled`），`m_enabled` 只拦 `uploadMission` / `clearMission` / `setCurrentItem`。下载不改变飞行器状态，无需 SITL 门禁。
- UI：给三个按钮加 `toolTip`/悬停原因行，复用 `missionControl.blockReason`；或在按钮下方渲染一行 10px 灰字（与 `portHint`、`videoUrlHint` 同一反馈层惯例）。

---

### B5. 发布不可复现 / 不可追溯（S3）

| 子项 | 位置 | 现状 |
|---|---|---|
| Qt/MinGW 路径硬编码 | `tools/build.ps1:36-37`、`tools/deploy.ps1:35-36`、`tools/run-tests.ps1:37-38` | 三处 `D:\Qt\5.12.12\mingw73_64\bin`，无法换机器/换版本 |
| 无 CI | 仓库根无 `.github/`、无任何 yml | 全量测试 202 个用例只在本机跑，"证据先于断言"靠人肉 |
| 无版本信息 | `PlanMap/PlanMap.rc:1-2`（只有 `RT_MANIFEST`），`grep VERSIONINFO` = 0 命中 | exe 属性页无文件版本/产品版本；无 `GIT_COMMIT` 注入；无"关于"页 |
| OpenSSL 来源 | `tools/deploy.ps1:29`（`$OpenSslSource = 'D:\BaiduNetdisk\module\ImageViewer'`） | 默认从本机某个第三方应用里取 DLL；脚本注释 `:18` 自己写着"发布版本必须换成可信来源并记录版本与 SHA256" |
| FFmpeg 版本未固定 | `PlanMap.pro:40-47`（只判断头文件存在）；`src/video/avdecoder.cpp:167` 使用 `impl.frame->ch_layout` | 该字段是 FFmpeg **5.1+** 的 API（4.x/5.0 是 `channels`）。仓库不记录所需 FFmpeg 版本与 SHA256，换一台机器拿 4.4 头文件即编译失败，且 `PlanMap.pro` 是"静默降级"——失败点会伪装成"视频不可用" |

**最小修复**（按性价比排序）

1. `PlanMap.pro` 加 `VERSION = 0.x.y` 与 `QMAKE_TARGET_*`，`PlanMap.rc` 补 `VERSIONINFO`；启动日志打一次版本号（`main.cpp:307` 那行旁边）。
2. 三个 ps1 的 Qt 路径改为 `param($QtRoot = $env:QT_ROOT)` + 校验，保留现有默认值作为回退。
3. 加一条最小的 CI（哪怕只是 `windows-latest` + `tools/run-tests.ps1` 的编译门禁）；没有 Windows runner 时至少加 `qmllint` + 现有 tests 的 Linux 子集（C++ 部分不依赖 Windows，`framelesshelper` 除外）。
4. `deploy.ps1` 增加 FFmpeg 版本断言（读 `LIBAVCODEC_VERSION` 或对 `third_party/ffmpeg` 记录的一个 version 文件），与 OpenSSL 的版本/SHA256 断言同规格。

---

### B6. 致命告警"知悉"后二次发生不再脉冲提示（S1，安全告警失效）

**位置**：`PlanMap/qml/main.qml:5239-5250`

```qml
property var ackedFatalKeys: []
function ackFatalAlarms() {
    root.ackedFatalKeys = root.fatalAlarmKeys.slice()   // 只加不减，永不清理
}
```

**影响**

`fatalAlarmPulse`（`main.qml:5241-5247`）判据是"活跃致命键中是否存在未被知悉的键"。`ackedFatalKeys` 只做整体覆盖、从不剔除已恢复的键。因此：低电 → 知悉 → 电量恢复 → 再次进入低电，**第二次不再有任何视觉提示**（文案仍在条上，但呼吸脉冲——即"未读"信号——永久失效）。链路丢失、姿态超时同理。注释 `main.qml:5238` 声称"告警恢复后键自然失效"，与实现不符。

对续航末段最关键的告警而言，这等于把"最严重的告警只提示一次"。

**最小修复**

在 `refreshTelemetryModels()` 里维护 `ackedFatalKeys` 与 `fatalAlarmKeys` 的交集（`main.qml:490-494` 旁边）：

```qml
// 恢复即失效：已恢复的键从知悉集合中移除，再次出现会重新脉冲
root.ackedFatalKeys = root.ackedFatalKeys.filter(function (k) {
    return root.fatalAlarmKeys.indexOf(k) >= 0
})
```

（QML 的 `Array.prototype.filter` 在 Qt 5.12 的 V4 引擎可用；若担心兼容，用显式循环重建数组。）

---

### B7. 离线瓦片包 cancel→restart 竞态：旧回调作用于新队列（S2，越界/进度错乱）

**位置**：`PlanMap/src/map/tiledownloader.cpp:250-292`

`cancel()`（`:170-182`）只清 `m_queue`、置 `m_downloading=false`，**不解除在途 `QNetworkReply` 的 `finished` 连接**。旧 reply 的回调里只判断 `if (!m_downloading) return;`——若用户在旧请求返回前重新 `start()`（`m_downloading` 又变 true、`m_queue` 换成新队列、`m_index=0`），旧回调会继续往下走：

- 成功分支：`++m_index` → 新下载的第 0 块被无端跳过（漏下载，且用户看不到原因）；
- 失败分支：`m_queue.at(m_index)` 在 `m_index` 已超出新队列长度时越界（release 下 `QVector::at()` 无断言保护），日志行里读到的是越界内存；同一路径还会 `++m_failed`，污染新会话统计。

触发条件现实存在：离线包对话框「取消」与「开始下载」都是普通按钮（`main.qml:5811` 附近），节流 120ms + 重试 500ms 窗口足够长。

**最小修复**

给每次下载会话加一个自增 `quint64 m_sessionId`，`start()`/`cancel()` 时 `++m_sessionId`，回调 lambda 捕获启动时的 id，入口处 `if (id != m_sessionId) return;`。同时把 `m_queue.at(m_index)` 换成带边界判断的访问（`if (m_index >= m_queue.size()) return;`）。

---

## 3. 已知 P0 复核表

| # | 原判据 | HEAD 上状态 | 证据 | 说明 |
|---|---|---|---|---|
| 1 | `main.qml` 约 6219 行单体，92 property、62 function | **仍存在** | `wc -l qml/main.qml` = 6219；`^    property` = 55（全缩进口径 90），`^    function` = **62**（精确吻合） | 行数与函数数完全一致；property 实测 55 顶层 / 90 总声明，"92"略高于实测 |
| 2 | `tst_mapqml.cpp` 大量 `source.contains` 断言锚定源码文本 | **仍存在（且更严重）** | `grep -c contains tests/tst_mapqml.cpp` = **513**；21 个测试槽中 19 个是文本契约，仅 `themeSingletonLoadsAndSwitches` / `settingsPageLoadsAndApplies` 是真加载探针 | 原估"约 320 处"，实测 513，比预期更重 |
| 3 | 低电阈值 20% 在 `main.qml` 两处重复硬编码 | **仍存在（实际 4 处）** | `main.qml:454`、`main.qml:459`（同函数内两次字面量）；`components/BatteryBadge.qml:36`、`:50` | 同一阈值散在 2 个文件 4 处，改一处必漏三处 |
| 3b | 控制门禁与告警分级在 QML | **仍存在** | 门禁 `main.qml:245-309`；告警分级 `main.qml:438-494`（fatal/warn 字符串字面量） | 见 §4 的 N2 建议 |
| 4a | Qt 路径硬编码 | **仍存在** | `build.ps1:36-37`、`deploy.ps1:35-36`、`run-tests.ps1:37-38` | 三份副本，改版本要改三处 |
| 4b | `-ldwmapi` 缺少 platform 守卫 | **仍存在** | `PlanMap.pro:108` 无条件 `LIBS += -ldwmapi`；`src/core/framelesshelper.cpp:7-9` 无条件 `#include <dwmapi.h>/<windows.h>` | 与 `win32:RC_FILE`（`:110`）形成"一半有守卫一半没有"的不一致；非 Windows 构建必挂 |
| 4c | 无 CI | **仍存在** | 无 `.github/`，全仓无 yml | — |
| 4d | FFmpeg/OpenSSL 缺失时静默降级 | **部分修复** | FFmpeg：仍静默降级（`PlanMap.pro:45-47` 只 `message()`）；OpenSSL：**已显式化**（`main.cpp:221-228` 启动打印 supportsSsl + 明确指引；`deploy.ps1:128-133` 把 `supportsSsl` 作为部署断言） | OpenSSL 侧已可接受；FFmpeg 侧仍会在 `.pro` 阶段静默，且缺少版本断言（见 B5） |
| 5 | 切换机队只换 current 不换航线模型 | **仍存在** | `main.qml:515-527` vs `main.qml:1235-1245`、`:1316` | 见 **B1** |
| 6 | `ackedFatalKeys` 永不清理导致二次致命告警不提示 | **仍存在** | `main.qml:5239-5250` | 见 **B6** |
| 7 | 全局退格快捷键在输入框内仍会删航点 | **部分修复** | `main.qml:5181` 仅排除 `missionFileDialog.visible`；其余 6 个输入点（含设置页端口框）未防护 | 见 **B2** |
| 8 | 航线上传/下载置灰无原因；只读下载被 SITL 门禁挡住 | **仍存在** | `main.qml:3067/3079/3091/3460` 无任何原因文案；`missioncontrol.cpp:42-51` | 见 **B4** |
| 9 | 顶栏挤压告警条 | **部分修复** | 告警条已迁入顶栏并常驻（`main.qml:1575-1600`），文字 `elide`（`:1653`），不再下推内容布局——**原"有告警即重排、控件从光标下挪走"的问题已解决** | 残余风险：`alarmBar` 只有 `Layout.fillWidth` + `Layout.maximumHeight`，**没有 `Layout.minimumWidth`**（`main.qml:1577-1579`）。顶栏同时容纳"当前飞机+链路""GPS 徽章""电池徽章""图传组""告警条""设置/退出"，窗口收到 `minimumWidth: 1024`（`main.qml:25`）时告警条会被压到接近 0 宽，文字 elide 成空串，只剩色块——告警**不可读**而非"被挤走"。建议给 `alarmBar` 设 `Layout.minimumWidth: 160`（或窄档把图传组折叠成图标） |
| 10 | `MissionControl::selectTargetVehicle` 只有声明无定义 | **仍存在（确认为死声明）** | 声明 `src/control/missioncontrol.h:162`；`grep -rn selectTargetVehicle` 在 `missioncontrol.cpp` 中 **0 命中**（仅 `parametercontrol.cpp:124` 有同名实现） | 因无调用点，不会引发链接错误；但头文件 `:157-162` 的注释（"四条入口共用：自带判空与失败收尾……每次入口调用都刷新"）描述的是一个**不存在**的机制，实际四个入口各自复制了 4 行取 `sysid/compid` 的代码（`missioncontrol.cpp:106-108/159-161/199-201/254-256`）。属于"注释与实现分叉"，会误导后续维护——见 §4 N6 |
| 11 | 瓦片 URL 模板 C++/QML 双写 | **仍存在** | QML `main.qml:3998-4001`；C++ `src/map/tiledownloader.cpp:101-104` | 两处的 `srv=(x+y)%4+1`、`style=6` / `style=8&lang=zh_cn` 参数必须手工保持一致；改图源必漏一处（表现为"显示层有图、离线包下的是另一套"） |
| 12 | 13 个无类型 context property | **仍存在（3 个零消费）** | `main.cpp:253/262/267/270/273/277/283/299-306`。QML 内引用计数：`systemTheme 5`、`framelessHelper 3`、`videoStream 38`、**`geometryFileHandler 0`**、`missionFile 9`、`chartExporter 13`、`tileDownloader 33`、`mavlinkLink 24`、`vehicleRegistry 10`、`flightControl 32`、`missionControl 30`、**`parameterControl 0`**、**`currentVehicle 0`** | 全部走 `setContextProperty`（无编译期类型检查，拼错只在运行时 `ReferenceError`）。`parameterControl` 完整实现 21 个测试却**未被 QML 消费**（团队知识中已记录），`geometryFileHandler` 与 `currentVehicle` 属纯死代码 |
| 13 | 视频状态机隐式 | **仍存在** | `src/video/videocontroller.h:33-51`：对外只有 `bool streaming` + `QString statusText`（中文自由文本），无状态枚举 | 对比 `MissionControl` 已有 `UploadState/DownloadState/CommandState` 三个 `Q_ENUM`（`missioncontrol.h:56-80`）——同仓两套风格。表现为：QML 只能靠 `streaming` 布尔与字符串前缀判断状态（`main.qml:725`、`1528`、`1541`），"重连中"与"失败"在 UI 上无法可靠区分 |

---

## 4. 非阻断改进项（按类别，均建议但不阻塞发布）

### 安全逻辑（飞控）

- **N1 低电阈值单一真相**：把 20%（以及 `BatteryBadge` 的 50% 分档）收进 `Theme` 或一个 `SafetyLimits.qml` 单例，并在 `AGENTS.md` 记一条"安全阈值禁止字面量"的约定。当前 `main.qml:454/459` + `BatteryBadge.qml:36/50` 四处的漂移风险是真实的。
- **N2 告警分级下沉 C++**：fatal/warn 的分级判据（`main.qml:442-470`）目前是 QML 字符串字面量，无法被 C++ 测试覆盖。建议 `VehicleState` 提供 `alarmLevel`/`alarms()`，QML 只渲染。这样"低电→fatal""GPS 无效→warn"这类判定能进 `tst_vehiclestate`（现有 35 个槽）。
- **N3 失控（failsafe）无专属呈现**：全仓未处理 `STATUSTEXT` 之外的失控信号，`main.qml:468-470` 把 severity≤4 的飞控文本统一归为 **warn**——ArduPilot 的 "Radio Failsafe"/"EKF variance"/"Battery failsafe" 都在这一档，与"GPS 数据无效"同级。建议对 `severity <= MAV_SEVERITY_CRITICAL(2)` 或包含 failsafe 关键字者提为 fatal。断链路径本身（`mavlinklink.cpp:230-238` → `linkState=3` → `main.qml:442-444` fatal）是正确的。
- **N4 Home 永不过期**：`vehiclestate.cpp:687-762` 的 `expireStaleData()` 覆盖了 12 类数据，**唯独没有 `m_homeAge`**，`m_homeValid` 一旦置真终身有效。RTL 门禁依赖它（`flightcontrol.cpp:234-237`、`main.qml:261`）。正常场景影响小（Home 的语义本就是持久的），但"飞控重启后旧 Home 仍参与返航门禁"应至少在注释里写明是有意为之。
- **N5 解锁（arm）前置条件**：`arm()` 只校验链路/心跳/机型（`flightcontrol.cpp:137-148`），不校验 GPS/电池/PreArm。这在 ArduPilot 侧会被拒绝（ACK DENIED → 有文案），可接受；但确认框（`main.qml:222-235`）里的"旁证信息"目前不含电池/GPS 快照，建议把 `controlGateSummary()` 里已算好的理由顺带显示在解锁确认框内。
- **N6 删除 `MissionControl::selectTargetVehicle` 声明**（`missioncontrol.h:162`）或真正实现并让四个入口复用，消除"注释描述了一个不存在的机制"。

### 崩溃 / UB / 生命周期

- **N7 帧跨线程共享**：`videocontroller.cpp:211` 在 GUI 线程 `m_frame = image`，`VideoImageProvider::requestImage` 在渲染线程读 `m_controller->frame()`（`videoimageprovider.cpp:14`）。`QImage` 隐式共享的引用计数是原子的，实践中广泛可用，但**没有互斥**属未定义行为的灰区。加一把 `QMutex`（仅这两个点）成本极低。
- **N8 下载路径缺 finite 检查**：`missioncontrol.cpp:509-511` 对 `MISSION_ITEM`（浮点经纬度）直接 `qRound64(raw.x * 1e7)`，未做 `qIsFinite`——同文件 `buildItems`（`:298-300`）已做，方向不对称。畸形浮点会得到未定义的 `int32_t` 并写进编辑器航点。
- **N9 `mavlinklink.cpp:160-166`**：`while (hasPendingDatagrams())` 无上限，UDP 洪水可长时间占住 GUI 线程。建议加每轮处理上限（如 64 包）后让出事件循环。
- **N10 `app.setFont(QFont("Microsoft YaHei"))`**（`main.cpp:213`）：绕过 `Theme.fontFamilyUi` 单一真相，与 `AGENTS.md` 的 G-typeset 约定冲突，且非 Windows 平台直接回退。至少在注释里标注为 Windows 专用回退。
- **N11 `QNetworkAccessManager::sslErrors` 全量忽略**（`main.cpp:188-193`、`tiledownloader.cpp:50-55`）：瓦片 CDN 场景可接受（有日志、有注释），但**同一条 NAM 若将来承载任何敏感请求，这个"忽略一切证书错误"会一并生效**。建议按 host 白名单限制。

### 数据 / 持久化

- **N12 退出不 flush 草稿**：`main.qml:51-57` 的 `onClosing` 只停 `lineRepaintTimer`、置 `appClosing`。若 `draftTimer`（2s 防抖，`main.qml:1248-1254`）正在计时，最后一次编辑会丢。修 B1 时顺手加 `if (draftTimer.running) { draftTimer.stop(); root.saveDraft() }`。
- **N13 地图视野防抖同理**：`mapViewSaveTimer`（1.2s，`main.qml:1326-1340`）在退出时不 flush，最后 1.2 秒的视野移动丢失。仅影响体验。
- **N14 图传凭据明文落盘**：`appSettings.videoLastUrl`（`main.qml:868`）与 `fleetVideoJson`（`:877`）经 `Qt.labs.settings` 写进 QSettings（Windows 下是注册表明文）。URL 支持 `rtsp://user:pass@host`（`rtspclient.cpp:129-133` 会用它做 Basic Auth），因此**密码会被明文持久化**。建议：拆分保存（只存 host/path，密码仅内存）或用 DPAPI 加密；至少在设置页文案里明确提示。
- **N15 `alarmModel` 10Hz 全清重填**：`refreshTelemetryModels()`（`main.qml:438-495`）由 `onPositionChanged`（10Hz+）驱动，每帧 `alarmModel.clear()` + 重新 `append`。告警条文字受影响不大（`elide`），但告警 Popup 打开时其 `Repeater`（`main.qml:1739-1760`）会每秒重建 10 次。建议对 `alarmModel` 也加指纹 diff 守卫（`_lastFleetKey` 模式，`main.qml:5213` 已有先例）。

### 结构 / 可维护性

- **N16 拆分 `main.qml` 的前置条件**：513 处 `source.contains` 断言与 `main.qml` 的行内文本强耦合，任何拆分（哪怕只是把对话框挪到 `components/`）都会大面积假红。**正确顺序是：先把契约测试从"读源码文本"改写成"加载组件 + 断言对象树/property"，再拆文件**——即团队知识里已记录的"先解耦测试，再拆文件"。这是一项独立、可验收的前置任务，建议在 B1/B2 修完后立刻排期。
- **N17 瓦片 URL 单一真相**：把模板移到 C++（`TileDownloader::tileUrl` 为唯一实现），QML 侧经 `contextProperty` 或 `qmlRegisterSingleton` 取用（`tileDownloader.tileUrl(z,x,y,satellite)` 已是现成的 `Q_INVOKABLE` 候选形态）。
- **N18 类型化 context property**：把真正被消费的 10 个对象改为注册类型，让 QML 侧获得编译期检查。注意 `qmlRegisterSingletonInstance` 是 Qt **5.14** 才有的 API，本工程 5.12 只能用 `qmlRegisterSingletonType` + 回调工厂（需保证单例对象不由引擎托管生命周期）。若不想动注册方式，最低成本是给每个类补 `QML_UNCREATABLE` 声明性注释，并先删掉 3 个零消费项。
- **N19 `ParameterControl` 的归属**：完整实现 + 21 个测试 + 零 UI 消费。要么排期接 UI，要么明确标注"预留/未接线"，避免维护者误以为参数功能已可用。

---

## 5. 上线必需的测试缺口

现状：16 个测试类、202 个槽。**C++ 覆盖是够的**（`vehiclestate` 35 槽、`missioncontrol` 28 槽、`flightcontrol` 22 槽、`parametercontrol` 21 槽），**QML 覆盖不足以支撑上线**：21 个槽里 19 个是 `contains` 文本断言。

必须先补的（G1-G5 每条都直接对应一个阻断项，属上线门槛；G6-G8 对应非阻断项，可随后补）：

| 缺口 | 应覆盖的行为 | 能拦住 |
|---|---|---|
| G1 切机与航线隔离 | `restoreDraft`/`saveDraft` 在 `currentChanged` 时被调用；切机后 `missionModel` 与 `currentDroneKey` 一致；草稿只落本机目录 | B1 |
| G2 快捷键与焦点 | `selectedWaypoint>0` 且焦点在 `ThemeField` 时 `deleteSelectedWaypoint` 不被触发 | B2 |
| G3 畸形 AAC 包 | `feedAac` 对 `headerBits` 越界的 payload 只发 `malformed`、不越界读（可用 `QByteArray(4, 0xFF)` 直接构造） | B3 |
| G4 告警知悉生命周期 | 致命告警→知悉→恢复→再次发生，`fatalAlarmPulse` 重新为 true | B6 |
| G5 离线包 cancel/restart | 取消后立即重启，旧 reply 迟到回调不得推进 `m_index` / 越界 | B7 |
| G6 低电阈值单一真相 | 阈值只有一个来源（可用现有 `tokenDriftContract` 模式做静态守卫，或 C++ 侧单测） | N1 |
| G7 设置持久化往返 | `appSettings` 全部键写→重启→读回一致（`Qt.labs.settings` 无测试） | N12/N13 |
| G8 门禁矩阵 | `MissionControl::canDownload` 在 `!enabled` 且链路正常时应为 true | B4 |

另外两条流程性门槛：

- **G9** 把 `qmllint`、全量测试、`deploy.ps1` 启动自检串成一条可自动执行的门禁（当前 `deploy.ps1:104-133` 已有很好的启动断言，缺的只是"谁来跑、什么时候跑"）。
- **G10** 真机回归清单：至少"双机同时在线 → 切机 → 上传/下载/清除 → 断链 → 重连"这一条多机链路，现有测试无法模拟。

---

## 6. 附：审查假设与未验证项

**已核实（读代码即可判定）**：本报告所有 `file:line` 均直接来自 HEAD 源码；行号经 `grep -n` / `sed -n` 复核。

**未验证（沙箱限制，需在有 Qt 的机器上确认）**：

1. **未构建**——`PlanMap.pro` 的 `-ldwmapi` 无守卫（B5/4b）在 Windows 下不阻塞，仅影响跨平台构建能力；该项的严重度判断基于"平台守卫缺失"而非"当前构建失败"。
2. **未跑测试**——`tst_mapqml.cpp` 的 513 处断言在 HEAD 是否全绿未知；本报告只评估其**维护性风险**，不断言当前红绿。
3. **AAC 越界读（B3）的运行时表现**未实测：release 下 `Q_ASSERT` 关闭后的具体后果（读到垃圾 vs 崩溃）取决于堆布局；判定依据是 Qt 5.12 `QByteArray::at()` 的实现契约（debug 断言、release 直取 `d->data()[i]`）。
4. **FFmpeg 版本（B5）**：仓库不含 `third_party/ffmpeg`，无法确认工程实际使用的版本；`ch_layout` 的 API 下限（5.1）是按 FFmpeg 官方改动（`AVCodecParameters`/`AVFrame` 声道布局迁移）判定的。
5. **顶栏 1024px 折叠（复核表 #9）**：未做像素级实测，判断基于"`alarmBar` 无 `Layout.minimumWidth`、顶栏其余项均为固有宽度项"的布局语义推演。建议在 1024×640 下截图确认。
6. **`QSettings` 实际落盘位置**：`main.cpp:208-209` 设置 org/app 名为 `PlanMap`，Windows 下默认落注册表 `HKCU\Software\PlanMap\PlanMap`；未在实机验证，凭据明文（N14）的结论基于该默认行为。
