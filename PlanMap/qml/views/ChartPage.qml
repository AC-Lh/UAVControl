import QtQuick 2.12
import QtQuick.Layouts 1.12
import "../components"

// 曲线页：遥测趋势图（2026-12-16 B2 自 main.qml 拆出至 views/）
// 数据流：chartTimer(2Hz) 采样 VehicleState 当前值 →
// chartSamples 环形缓冲（main.qml 根层）→ chartSnapshot 浅拷贝触发重绘。
// 两图双轴：高度(m)/地速(m·s⁻¹) 与 电压(V)/剩余(%)，
// 量纲相近的序列同轴会互相压扁，必须分轴。
//
// P1 评审修复：工具拆两行。原实现 7 个按钮挤一行，
// 触摸档总宽 ~620px 超右栏最小宽 340 必然截断。
// 第一行 = 时间窗（高频切换，与采样状态文本同组）；
// 第二行 = 低频动作（清空/导出/配置），行宽 336 ≤ 340。
// 2026-10-22 图切换行（用户"尽量不要滑动查看"）：
// 多图一次一张占满视口，纵滚退役（工具行变三行，
// 每行独立语义：选图 / 选窗 / 操作）。
// host 注入（main.qml 根对象）：采样缓冲/序列定义/视图状态；
// chartIndex / chartSessionOnly 是 main 根层状态，读走只读快照、
// 写经 host.xxx 回主机（宿主仍是唯一真相）。chartExporter 是
// C++ 上下文属性，组件内直用。
ColumnLayout {
    property var host: null

    // 只读快照（host 注入前兜底，注入后实时跟随）
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property real uiScale: host ? host.uiScale : 1.0
    readonly property int szSmall: host ? host.szSmall : 22
    readonly property int chartIndex: host ? host.chartIndex : 0
    readonly property var chartWindowedSamples: host ? host.chartWindowedSamples : []
    readonly property int chartWindowSec: host ? host.chartWindowSec : 300
    readonly property bool chartSessionOnly: host ? host.chartSessionOnly : false
    readonly property double flightSessionStartMs: host ? host.flightSessionStartMs : 0
    readonly property var chartAltFields: host ? host.chartAltFields : []
    readonly property var chartVoltFields: host ? host.chartVoltFields : []
    readonly property var chartLinkFields: host ? host.chartLinkFields : []
    readonly property var chartVibFields: host ? host.chartVibFields : []

    function chartEvents() {
        return host ? host.chartEvents() : []
    }
    function clearChartSamples() {
        if (host) host.clearChartSamples()
    }
    function exportChartCsv() {
        if (host) host.exportChartCsv()
    }

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: Theme.spacePill

    // 图选择行：行首"图表"小标签把这一排与下面的
    // 状态/动作行区分开（2026-11-27 排版整改：
    // 原"视图"语义偏泛，这里选的是图表类型）。
    RowLayout {
        Layout.fillWidth: true
        Text {
            text: "图表"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            Layout.rightMargin: Theme.spaceXS
        }
        Repeater {
            model: [{ idx: 0, label: "飞行" },
                    { idx: 1, label: "电池" },
                    { idx: 2, label: "链路" },
                    { idx: 3, label: "振动" }]
            delegate: ActionButton {
                text: modelData.label
                implicitHeight: szSmall
                font.pixelSize: Theme.fontCaption
                Layout.preferredWidth: touchMode ? 76 : Math.round(56 * uiScale)
                baseColor: chartIndex === modelData.idx
                           ? Theme.accent : Theme.border
                pressedColor: chartIndex === modelData.idx
                              ? Theme.accentBright : Theme.surfacePressed
                onClicked: {
                    // 写经 host 回主机（VideoStage 同惯例）
                    if (host) host.chartIndex = modelData.idx
                }
            }
        }
        Item { Layout.fillWidth: true }
    }
    // 时间窗与序列配置已迁「系统设置 → 遥测曲线」
    //（2026-11-13 页签减负）：曲线页只留看图操作——
    // 时间窗读数仍在此显示，切换去设置页。
    // 2026-11-18 紧凑改版：采样状态与低频动作并一行
    //（原两行合并），省下的行高全部让给图。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill

        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceXS
            text: vehicleStatusText()
            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            elide: Text.ElideRight
        }
        // 低频动作：清空采样 / 导出 CSV（序列配置与
        // 方案存档已迁设置页「遥测曲线」，2026-11-13）。
        // 动作语义彼此独立 → 间距分开。导出结果跟随
        // 本行显示，不独占一行。
        // UX-EF-08：曲线只看本次飞行（会话起点之后）
        ActionButton {
            visible: flightSessionStartMs > 0
            text: chartSessionOnly ? "本次 ✓" : "本次"
            implicitHeight: szSmall
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: touchMode ? 76 : Math.round(64 * uiScale)
            baseColor: chartSessionOnly
                       ? Theme.accent : Theme.border
            pressedColor: chartSessionOnly
                          ? Theme.accentBright
                          : Theme.surfacePressed
            Accessible.name: "曲线只显示本次飞行采样"
            onClicked: {
                if (host) host.chartSessionOnly = !host.chartSessionOnly
            }
        }
        ActionButton {
            text: "清空采样"
            implicitHeight: szSmall
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: touchMode ? 88 : Math.round(84 * uiScale)
            baseColor: Theme.border
            onClicked: clearChartSamples()
        }
        // M4 CSV 导出：飞行数据留档/离线分析（roadmap M4）
        ActionButton {
            text: "导出 CSV"
            implicitHeight: szSmall
            font.pixelSize: Theme.fontCaption
            // 与"清空采样"同宽（2026-11-27 排版整改：
            // 两个相邻动作等宽，按钮右缘成一条线）
            Layout.preferredWidth: touchMode ? 88 : Math.round(84 * uiScale)
            baseColor: Theme.border
            onClicked: exportChartCsv()
        }
        // 导出结果反馈（成功/失败都走这里，与航线文件行同款模式）
        Text {
            Layout.leftMargin: Theme.spaceXS
            Layout.maximumWidth: 160
            visible: chartExporter.lastMessage !== ""
            text: chartExporter.lastMessage
            font.pixelSize: Theme.fontCaption
            color: chartExporter.lastOk ? Theme.success : Theme.danger
            elide: Text.ElideMiddle
        }
    }

    // 工具栏与绘图区的结构分界（2026-11-27 排版整改）：
    // 1px 结构线让"操作区 / 看图区"各成一块
    Rectangle {
        Layout.fillWidth: true
        height: 1
        color: Theme.border
    }

    // 多图切换查看（2026-10-22 用户"尽量不要滑动
    // 查看"，2026-10-23 L3 增振动第四图）：纵滚时
    // 右栏 ~500px 每图净绘图区仅
    // ~120px 双轴刻度挤成一团难判读，切换后单图
    // 占满全部可用高度。各图同位叠放 visible 切换，
    // 切入 150ms OutCubic 淡入（页签切换内容淡入
    // 同档，退场瞬时）；不可见图不重绘，采样在根层
    // 持续进行不丢数据。
    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true

        TelemetryChart {
            anchors.fill: parent
            touchHints: touchMode
            visible: chartIndex === 0
            opacity: visible ? 1 : 0
            Behavior on opacity {
                NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
            }
            samples: chartWindowedSamples
            events: chartEvents()
            windowLabel: "相对高度 / 地速"
            // 序列定义在 main 根层（指标配置弹窗
            // 与持久化共用；内联数组会让配置改了曲线不跟）
            fields: chartAltFields
            // 抽列与重绘由组件内置（samples 变化自动触发）；
            // 实例侧写 onSamplesChanged 会覆盖组件级 handler
            // 静默吞掉重绘链 —— 禁止添加
        }

        TelemetryChart {
            id: batteryChart
            anchors.fill: parent
            touchHints: touchMode
            visible: chartIndex === 1
            opacity: visible ? 1 : 0
            Behavior on opacity {
                NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
            }
            samples: chartWindowedSamples
            events: chartEvents()
            windowLabel: "电池电压 / 剩余电量"
            fields: chartVoltFields
        }

        // M5 链路质量趋势：RSSI 劣化提前于断链可见
        // （roadmap M5）。数传未上报时两条线全 null（空图），
        // 与"无无线电数据"详情行语义一致，不画 0% 假象。
        TelemetryChart {
            id: linkChart
            anchors.fill: parent
            touchHints: touchMode
            visible: chartIndex === 2
            opacity: visible ? 1 : 0
            Behavior on opacity {
                NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
            }
            samples: chartWindowedSamples
            events: chartEvents()
            windowLabel: "链路 RSSI"
            fields: chartLinkFields
        }

        // L3 机体振动趋势：三轴 VIBRATION 原值。飞控未发
        // 振动流/数据过期时三条线全 null（空图），与详情行
        // "—" 同语义，不画 0 假象（真实状态优先）
        TelemetryChart {
            id: vibrationChart
            anchors.fill: parent
            touchHints: touchMode
            visible: chartIndex === 3
            opacity: visible ? 1 : 0
            Behavior on opacity {
                NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
            }
            samples: chartWindowedSamples
            events: chartEvents()
            windowLabel: "机体振动 X/Y/Z"
            fields: chartVibFields
        }
    }

    // 采样状态文本（原 main.qml 内联三元表达式收拢成函数）：
    // 已连接显示窗口/积累进度，未连接明确说等待——不伪装读数
    function vehicleStatusText() {
        if (!host) return "未连接 · 等待连接"
        if (!host.vehicle) return "未连接 · 等待连接"
        return chartWindowedSamples.length
               ? "窗口 " + (chartWindowSec / 60) + " 分钟 · 最近 "
                 + (chartWindowedSamples.length / 2 / 60).toFixed(1)
                 + " 分钟 · " + (chartWindowedSamples.length >= chartWindowSec * 2
                                ? "采样已满窗" : "积累中")
               : "采样中 · 等待数据"
    }
}
