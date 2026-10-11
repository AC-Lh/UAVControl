import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 看板页：全局态势一眼视图（右栏可选页签）。
//
// 设计取舍（PRODUCT.md"克制"原则）：只聚合既有真实数据源——
// 状态行 / 传感器健康占比（SYS_STATUS 四态）/ 电池对比（BATTERY_STATUS
// 多电池 + SYS_STATUS 聚合回退）/ EKF 矩阵 / 三条迷你趋势（与曲线页同源
// 采样）/ 告警摘要（瞬时 + 时间线最近 3 条）。不发明派生指标，
// 每个卡带显式空态（未连接/未上报不伪装成 0）。
//
// 数据下钻路径：看板（本页，全局）→ 曲线页（时间维）→ 详情页（逐项）；
// 占比/柱状图自带悬停明细（第一层钻取）。
Item {
    id: pageRoot

    property var vehicle: null          // VehicleState 或 null（未连接）
    property bool online: false         // 当前机在线（VehicleRegistry 判定）
    property var chartSamples: []       // 已切时间窗的样本（与曲线页同源）
    property int alarmCount: 0
    property var alarmHistory: null     // alarmHistoryModel（最近 50 条）
    property var ekfCells: []           // EKF 位定义（main.qml 根属性单一真相）

    readonly property bool compact: width < 560

    // 传感器健康四态计数 → 占比段。status 是 C++ 侧字符串（正常/故障/未启用/未安装）
    function _sensorSegments() {
        var list = pageRoot.vehicle ? pageRoot.vehicle.sensorHealth : []
        var ok = 0, bad = 0, off = 0, absent = 0
        for (var i = 0; i < list.length; ++i) {
            var st = list[i].status
            if (st === "正常") ok++
            else if (st === "故障") bad++
            else if (st === "未启用") off++
            else absent++
        }
        return [
            { label: "正常", value: ok, color: Theme.success },
            { label: "故障", value: bad, color: Theme.danger },
            { label: "未启用", value: off, color: Theme.warning },
            { label: "未安装", value: absent, color: Theme.border }
        ]
    }

    // 电池对比条：BATTERY_STATUS 多电池优先；未上报但 SYS_STATUS 聚合有效时
    // 回退"主电池"单条。remaining 哨兵 -1 → 空槽（不伪装 0%）。
    function _batteryBars() {
        var v = pageRoot.vehicle
        var list = v ? v.batteries : []
        var bars = []
        if (list.length === 0 && v && v.batteryValid) {
            bars.push({
                label: "主电池",
                value: v.batteryRemaining >= 0 ? v.batteryRemaining : 0,
                display: v.batteryRemaining >= 0
                         ? v.batteryRemaining + "%"
                         : (v.batteryVoltage > 0 ? v.batteryVoltage.toFixed(1) + "V" : "—"),
                color: Theme.info,
                valid: v.batteryRemaining >= 0
            })
        }
        for (var i = 0; i < list.length; ++i) {
            var b = list[i]
            bars.push({
                label: "BAT" + (b.id + 1),
                value: b.remainingValid ? b.remaining : 0,
                display: b.remainingValid
                         ? b.remaining + "%"
                         : (b.voltageValid ? b.voltage.toFixed(1) + "V" : "—"),
                color: Theme.info,
                valid: b.remainingValid
            })
        }
        return bars
    }

    function _fmtHms(sec) {
        if (!isFinite(sec) || sec < 0) return "—"
        var s = Math.floor(sec)
        var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60)
        var ss = s % 60
        var pad = function(x) { return x < 10 ? "0" + x : "" + x }
        return (h > 0 ? pad(h) + ":" : "") + pad(m) + ":" + pad(ss)
    }

    // 注：Qt 5.12 无 inline component 语法，卡片用 Rectangle 模板直写。

    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spaceSM

        // 未连接横幅（诚实空态的总说明）
        Rectangle {
            Layout.fillWidth: true
            visible: !pageRoot.online
            implicitHeight: 30
            radius: Theme.radiusControl
            color: Theme.surfaceRaised
            Text {
                anchors.centerIn: parent
                text: "未连接飞机 — 以下各卡将随遥测接入自动填充"
                font.pixelSize: 11; color: Theme.textSecondary
            }
        }

        Flickable {
            id: dashFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: dashGrid.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { }

            GridLayout {
                id: dashGrid
                width: dashFlick.width
                columns: pageRoot.compact ? 1 : 2
                columnSpacing: Theme.spaceSM
                rowSpacing: Theme.spaceSM

                // ---- 卡：飞行状态行（全宽）----
                Rectangle {
                    Layout.columnSpan: pageRoot.compact ? 1 : 2
                    Layout.fillWidth: true
                    implicitHeight: stateCol.implicitHeight + Theme.spaceMD * 2
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: Theme.border; border.width: 1

                    ColumnLayout {
                        id: stateCol
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS

                        Text { text: "飞行状态"; font.pixelSize: 11; color: Theme.textSecondary }

                        GridLayout {
                            Layout.fillWidth: true
                            columns: pageRoot.compact ? 2 : 3
                            columnSpacing: Theme.spaceMD; rowSpacing: Theme.spaceXS

                            Repeater {
                                model: [
                                    { label: "模式",
                                      value: pageRoot.vehicle ? pageRoot.vehicle.flightMode : null,
                                      valid: pageRoot.online && !!pageRoot.vehicle },
                                    { label: "解锁状态",
                                      value: pageRoot.vehicle
                                             ? (pageRoot.vehicle.armed ? "已解锁" : "已上锁") : null,
                                      valid: pageRoot.online && !!pageRoot.vehicle },
                                    { label: "数据链路",
                                      value: pageRoot.online ? "在线" : "离线",
                                      valid: true },
                                    { label: "GPS",
                                      value: pageRoot.vehicle && pageRoot.vehicle.gpsValid
                                             ? pageRoot.vehicle.satellitesVisible + " 星 · HDOP "
                                               + (pageRoot.vehicle.hdopValid
                                                  ? pageRoot.vehicle.hdop.toFixed(1) : "—") : null,
                                      valid: !!pageRoot.vehicle && pageRoot.vehicle.gpsValid },
                                    { label: "电池",
                                      value: pageRoot.vehicle && pageRoot.vehicle.batteryValid
                                             ? pageRoot.vehicle.batteryVoltage.toFixed(1) + "V · "
                                               + (pageRoot.vehicle.batteryRemaining >= 0
                                                  ? pageRoot.vehicle.batteryRemaining + "%" : "—%") : null,
                                      valid: !!pageRoot.vehicle && pageRoot.vehicle.batteryValid },
                                    { label: "飞行时间",
                                      value: pageRoot.vehicle && pageRoot.vehicle.flightTimeValid
                                             ? pageRoot._fmtHms(pageRoot.vehicle.flightTimeSeconds) : null,
                                      valid: !!pageRoot.vehicle && pageRoot.vehicle.flightTimeValid }
                                ]
                                delegate: ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    Text { text: modelData.label; font.pixelSize: 10; color: Theme.textSecondary }
                                    Text {
                                        text: modelData.valid ? String(modelData.value) : "—"
                                        font.pixelSize: 13
                                        color: modelData.valid ? Theme.textPrimary : Theme.textSecondary
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                }
                            }
                        }
                    }
                }

                // ---- 卡：传感器健康占比 ----
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 170
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: Theme.border; border.width: 1

                    ColumnLayout {
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS
                        Text {
                            text: "传感器健康占比（SYS_STATUS）"
                            font.pixelSize: 11; color: Theme.textSecondary
                        }
                        PieChart {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            segments: pageRoot._sensorSegments()
                            valid: !!pageRoot.vehicle && pageRoot.vehicle.sysStatusValid
                            centerTitle: "传感器"
                        }
                    }
                }

                // ---- 卡：电池电量对比 ----
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 170
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: Theme.border; border.width: 1

                    ColumnLayout {
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS
                        Text {
                            text: "电池电量对比（剩余 %）"
                            font.pixelSize: 11; color: Theme.textSecondary
                        }
                        BarChart {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            series: pageRoot._batteryBars()
                            maxValue: 100
                            valid: !!pageRoot.vehicle
                                   && (pageRoot.vehicle.batteryValid
                                       || pageRoot.vehicle.batteries.length > 0)
                        }
                    }
                }

                // ---- 卡：EKF 融合健康（全宽）----
                Rectangle {
                    Layout.columnSpan: pageRoot.compact ? 1 : 2
                    Layout.fillWidth: true
                    implicitHeight: 120
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: Theme.border; border.width: 1

                    ColumnLayout {
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS
                        Text {
                            text: "EKF 融合状态（EKF_STATUS_REPORT）"
                            font.pixelSize: 11; color: Theme.textSecondary
                        }
                        HealthMatrix {
                            Layout.fillWidth: true
                            valid: pageRoot.vehicle ? pageRoot.vehicle.ekfStatusValid : false
                            healthyMask: pageRoot.vehicle ? pageRoot.vehicle.ekfStatusFlags : -1
                            cells: pageRoot.ekfCells
                        }
                    }
                }

                // ---- 卡：迷你趋势（全宽，与曲线页同源采样）----
                Rectangle {
                    Layout.columnSpan: pageRoot.compact ? 1 : 2
                    Layout.fillWidth: true
                    implicitHeight: 180
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: Theme.border; border.width: 1

                    ColumnLayout {
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS
                        Text {
                            text: "趋势缩略（与曲线页同源 · 时间窗随曲线页设置）"
                            font.pixelSize: 11; color: Theme.textSecondary
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: Theme.spaceSM
                            Repeater {
                                model: [
                                    { label: "高度 m", key: "alt", color: "#38BDF8", unit: "m" },
                                    { label: "地速 m/s", key: "spd", color: "#FBBF24", unit: "m/s" },
                                    { label: "电压 V", key: "volt", color: "#F87171", unit: "V" }
                                ]
                                delegate: TelemetryChart {
                                    touchHints: false
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    samples: pageRoot.chartSamples
                                    windowLabel: modelData.label
                                    fields: [{ key: modelData.key, name: modelData.label,
                                               color: modelData.color, unit: modelData.unit,
                                               axis: "l" }]
                                }
                            }
                        }
                    }
                }

                // ---- 卡：告警摘要（全宽）----
                Rectangle {
                    Layout.columnSpan: pageRoot.compact ? 1 : 2
                    Layout.fillWidth: true
                    implicitHeight: alarmCol.implicitHeight + Theme.spaceMD * 2
                    radius: Theme.radiusCard
                    color: Theme.surface
                    border.color: pageRoot.alarmCount > 0 ? Theme.danger : Theme.border
                    border.width: 1

                    ColumnLayout {
                        id: alarmCol
                        anchors { fill: parent; margins: Theme.spaceMD }
                        spacing: Theme.spaceXS

                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: "告警"
                                font.pixelSize: 11; color: Theme.textSecondary
                                Layout.fillWidth: true
                            }
                            Text {
                                text: pageRoot.alarmCount > 0
                                      ? pageRoot.alarmCount + " 条当前告警" : "系统正常 · 无告警"
                                font.pixelSize: 11
                                color: pageRoot.alarmCount > 0 ? Theme.danger : Theme.success
                            }
                        }

                        // 最近 3 条时间线（最新在前，alarmHistoryModel 语义一致）。
                        // 不变量（排查轮 D5 记录）：条目 append 后内容不再原地改
                        // （diff 语义），行刷新完全由 count 变化驱动 Repeater 重建
                        // ——get() 的非响应式取值在此模型下是安全的。
                        Repeater {
                            model: pageRoot.alarmHistory ? Math.min(3, pageRoot.alarmHistory.count) : 0
                            // Qt 5.12：delegate 直接用上下文 index（required 是 5.15 语法）
                            delegate: Text {
                                Layout.fillWidth: true
                                text: (pageRoot.alarmHistory
                                       && pageRoot.alarmHistory.count > index)
                                      ? pageRoot.alarmHistory.get(index).text : ""
                                font.pixelSize: 10
                                color: pageRoot.alarmHistory && pageRoot.alarmHistory.count > index
                                       && pageRoot.alarmHistory.get(index).resolved
                                       ? Theme.success : Theme.textPrimary
                                elide: Text.ElideRight
                            }
                        }
                        Text {
                            visible: pageRoot.alarmHistory && pageRoot.alarmHistory.count === 0
                            text: "暂无历史事件"
                            font.pixelSize: 10; color: Theme.textSecondary
                        }
                    }
                }
            }
        }
    }
}
