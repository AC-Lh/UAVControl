import QtQuick 2.12
import QtQuick.Layouts 1.12

// 数据链路面板（2026-10-22 参考件 DroneLink.qml 移植 + 合规改造，详情区
// "链路"页签专用）。
//
// 数据源（VehicleState RADIO_STATUS 组 + MavlinkLink 链路状态）：
//   · 链路质量环：本地 RSSI 归一 0~100%（rssi * 100 / 254，与详情页
//     通讯射频"链路质量"行同一算法单一真相）；
//   · 远端信号环：remoteRssi 同算法——飞控收到 GCS 信号的强度，与本地
//     环互补（单向质量 vs 双向质量）；
//   · 五格信号条：本地质量分档；TX 缓冲 / 接收错误 / FEC 修复为原始计数。
//
// 对参考件的数据合规改造（真实状态优先，不伪装读数）：
//   · 参考件的 RSSI dBm 表盘不引入——RADIO_STATUS.rssi 是 0~254 相对值
//     而非 dBm，标 dBm 即编造量纲，表盘回归归一百分比；
//   · 参考件中无协议数据源的展示项（射频缓冲/吞吐/信道/发射功率）
//     一律删除——显示即编造；网络 RTT 用 ICMP 实测，单独一行呈现；
//   · 接收错误是计数不是百分比，按计数呈现；三态色（success/warning/
//     danger）只用于真实可判读的分档。
//
// QUAL-03（2026-12-03）：四张卡的外壳收敛到 StatCard（标题 + 分隔 +
// 内容列），MAVLink/图传 10 组"标签—读数"行收敛到 StatRow。卡片高度
// 仍由本文件按第二行视口实算给定（信号卡 232 / 统计卡 168），组件不做
// 自适应——避免与外层兜底滚动互相影响。
ColumnLayout {
    id: root

    // ---- 数据接口（main.qml 绑 VehicleState + 链路状态）----
    property bool radioValid: false      // RADIO_STATUS 数据新鲜
    property int rssiRaw: -1             // 本地 RSSI 0~254（-1 = 未上报）
    property int remoteRssiRaw: -1       // 远端 RSSI 0~254（-1 = 未上报）
    property int txbufPercent: -1        // TX 缓冲占用 %（-1 = 未上报）
    property int noiseRaw: -1            // 噪声 0~254（-1 = 未上报）
    property int rxErrors: 0             // 接收错误计数
    property int fixedErrors: 0          // FEC 修复计数
    property bool linkUp: false          // MAVLink 链路已连接（linkState=2）
    property string linkStateText: "无链路"

    // ---- 链路统计（2026-12-03）----
    // RADIO_STATUS 只有 SiK 数传才上报；IP 电台链路用它呈现真实可测数据。
    property var mavlinkLinks: []        // LinkManager::linksSnapshot()
    property bool videoStreaming: false
    property string videoStatus: ""
    property string videoUrl: ""
    property string videoTransport: ""
    property int videoBitrateKbps: 0
    property real videoLossPct: -1
    property real videoJitterMs: -1
    property int videoDecodeFps: 0
    property bool videoRtpActive: false
    property double videoLatencyMeasuredMs: -1   // Pi 帧时间戳 + 时钟同步实测
    property int mavlinkRttMs: -1       // ICMP 网络往返（-1=未测到）

    function primaryLinkInfo() {
        return (mavlinkLinks && mavlinkLinks.length > 0) ? mavlinkLinks[0] : null
    }
    function linkField(name, fallback) {
        var row = primaryLinkInfo()
        return (row && row[name] !== undefined && row[name] !== null)
            ? row[name] : fallback
    }
    function videoRateText() {
        return (videoStreaming && videoBitrateKbps > 0)
            ? videoBitrateKbps + " kbps" : "—"
    }
    function videoLossText() {
        return videoRtpActive ? videoLossPct.toFixed(1) + " %" : "—"
    }
    function videoJitterText() {
        return videoRtpActive ? videoJitterMs.toFixed(1) + " ms" : "—"
    }
    function videoFpsText() {
        return videoStreaming ? videoDecodeFps + " fps" : "—"
    }
    // 图传延迟：优先用实测（Pi 帧内嵌采集时刻 + UDP 时钟同步）；
    // 没有时间戳（H.264 路A）或同步未就绪时回退到估算，估前加 "≈"。
    // 估算口径 = 网络单程(RTT/2) + 帧周期(1/解码帧率) + SRT 缓冲(120ms) + 抖动
    function videoLatencyEstMs() {
        if (!videoStreaming) return -1
        var oneWay = mavlinkRttMs >= 0 ? mavlinkRttMs / 2 : 0
        var cadence = videoDecodeFps > 0 ? 1000 / videoDecodeFps : 0
        var buffer = videoUrl.indexOf("srt://") === 0 ? 120 : 0
        var jitter = videoRtpActive ? videoJitterMs : 0
        return Math.round(oneWay + cadence + buffer + jitter)
    }
    function videoLatencyText() {
        if (videoLatencyMeasuredMs >= 0)
            return videoLatencyMeasuredMs.toFixed(0) + " ms"
        var est = videoLatencyEstMs()
        return est >= 0 ? "≈ " + est + " ms" : "—"
    }

    // 多链路总览卡已随恒单机化删除（2026-11-12）：单链路后状态行即全部实况。

    // 状态刻度与设置页 linkStateText/linkStateColor 同源同义：
    // 0 未连接（灰）/ 1 监听中（黄，端口已开尚无心跳）/ 2 已连接（绿）/
    // 3 丢失（红）。"监听中"不得写成"已绑定"——端口已开尚无心跳不等于
    // 链路可用（实测混淆）。
    function linkStateColor(s) {
        return s === 2 ? Theme.success
             : s === 3 ? Theme.danger
             : s === 1 ? Theme.warning
             :           Theme.textSecondary
    }
    function linkStateLabel(s) {
        return s === 2 ? "已连接"
             : s === 3 ? "链路丢失"
             : s === 1 ? "监听中"
             :           "未连接"
    }

    // 归一百分比（-1 未上报返回 -1，调用方显示 "—"）
    function pct(raw) {
        return raw < 0 ? -1 : Math.round(raw * 100 / 254)
    }
    // 三态色（≥60 稳 / ≥35 弱 / 更低危险；与 qualityText 分档一致）
    function levelColor(p) {
        if (p < 0) return Theme.border
        if (p >= 60) return Theme.success
        if (p >= 35) return Theme.warning
        return Theme.danger
    }
    function qualityText(p) {
        if (p < 0) return "等待数据"
        if (p >= 85) return "链路良好 · EXCELLENT"
        if (p >= 60) return "链路正常 · NOMINAL"
        if (p >= 35) return "链路较弱 · WEAK"
        return "链路中断 · LOST"
    }
    // 五格条档（≥85 5 格 / ≥70 4 / ≥55 3 / ≥40 2 / >0 1 格）
    function barCount(p) {
        if (p < 0) return 0
        if (p >= 85) return 5
        if (p >= 70) return 4
        if (p >= 55) return 3
        if (p >= 40) return 2
        return 1
    }

    readonly property int localPct: pct(rssiRaw)
    readonly property int remotePct: pct(remoteRssiRaw)

    spacing: Theme.spaceMD

    // ---- 头部：链路状态行（圆点 + 状态文案双编码）----
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceXS

        Rectangle {
            width: 8; height: 8; radius: 4
            Layout.alignment: Qt.AlignVCenter
            color: linkUp ? Theme.success
                : linkStateText === "链路丢失" ? Theme.danger : Theme.warning
        }
        Text {
            text: linkStateText
            font.pixelSize: Theme.fontBody
            font.bold: true
            font.family: Theme.fontFamilyMono
            color: linkUp ? Theme.success
                : linkStateText === "链路丢失" ? Theme.danger : Theme.warning
        }
        Text {
            text: radioValid ? "RADIO_STATUS" : "等待数据"
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: Theme.textSecondary
            Layout.fillWidth: true
        }
    }

    // ---- 两张信号卡（两列并排；窄栏 1 列回流）----
    GridLayout {
        Layout.fillWidth: true
        // RADIO_STATUS 无上报时（IP 电台）整组隐藏，改用下方链路统计区
        visible: root.radioValid
        // 两列阈值 460（2026-11-18 去滚动修复）：原 620 在右栏内容卡
        // （~490 宽）恒走 1 列 → 两卡竖向堆叠 2×300=600，链路页总高 643，
        // 超出第二行视口 268 被裁掉六成（真启动探针实测）。两列并排后
        // 总高 = 头部 24 + 间距 12 + 卡 232 ≈ 268，一屏直览无滚动。
        columns: width >= 460 ? 2 : 1
        columnSpacing: Theme.spaceMD
        rowSpacing: Theme.spaceMD

        // ===== 卡 1：链路质量（本地 RSSI）=====
        StatCard {
            Layout.preferredHeight: 232
            Layout.maximumHeight: 232
            title: "链路质量"

            Accessible.role: Accessible.Graphic
            Accessible.name: "链路质量：" + root.qualityText(root.localPct)
                + (root.localPct >= 0 ? "，" + root.localPct + " %" : "")

            // 链路质量：信号格条 + 百分比读数（2026-11-18 截图审查改版）
            // 原 SegmentedRing 的隐式高 130 在白盒测试里压得住、真机渲染
            // 却稳定占 ~150px（Item 布局 100、clip 无效，环内部绘制越界），
            // 把卡底三小指标挤出卡外。改用固定高度的格条 + 数字读数：
            // 图形表达强度分档（手机信号惯例），高度完全可控。
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 96
                Layout.minimumHeight: 96
                Layout.maximumHeight: 96
                clip: true

                Accessible.role: Accessible.Graphic
                Accessible.name: "链路质量：" + root.qualityText(root.localPct)
                    + (root.localPct >= 0 ? "，" + root.localPct + " %" : "")

                // 百分比大读数
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    text: root.localPct >= 0 ? root.localPct + "%" : "—"
                    font.pixelSize: Theme.fontRingValue
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: root.localPct >= 0 ? root.levelColor(root.localPct)
                                              : Theme.gaugeTickSec
                }
                // 五格信号条（亮格数 = 分档）
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    spacing: Theme.spacePill
                    Repeater {
                        model: 5
                        delegate: Rectangle {
                            width: 18
                            height: 12 + index * 8
                            anchors.bottom: parent.bottom
                            radius: 2
                            color: index < root.barCount(root.localPct)
                                   ? root.levelColor(root.localPct)
                                   : Theme.border
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Theme.border
                opacity: 0.6
            }

            // 三小指标（RSSI 原值 / TX 缓冲 / 接收错误）
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: "RSSI"
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                    Text {
                        text: root.rssiRaw >= 0 ? root.rssiRaw.toString() : "—"
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: root.levelColor(root.localPct)
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: "TX 缓冲"
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                    Text {
                        text: root.txbufPercent >= 0 ? root.txbufPercent + " %" : "—"
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: root.txbufPercent >= 90 ? Theme.warning
                                                       : Theme.textPrimary
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: "接收错误"
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                    Text {
                        text: root.rxErrors.toString()
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: root.rxErrors > 0 ? Theme.warning : Theme.textPrimary
                    }
                }
            }
        }

        // ===== 卡 2：远端信号（remoteRssi）+ 五格条 =====
        StatCard {
            Layout.preferredHeight: 232
            Layout.maximumHeight: 232
            title: "远端信号"
            headerRight: "飞控收到的 GCS 信号"
            headerRightMono: false

            Accessible.role: Accessible.Graphic
            Accessible.name: "远端信号：" + root.qualityText(root.remotePct)
                + (root.remotePct >= 0 ? "，" + root.remotePct + " %" : "")

            // 远端信号：格条 + 百分比读数（同卡 1，2026-11-18 截图审查）
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 96
                Layout.minimumHeight: 96
                Layout.maximumHeight: 96
                clip: true

                Accessible.role: Accessible.Graphic
                Accessible.name: "远端信号：" + root.qualityText(root.remotePct)
                    + (root.remotePct >= 0 ? "，" + root.remotePct + " %" : "")

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    text: root.remotePct >= 0 ? root.remotePct + "%" : "—"
                    font.pixelSize: Theme.fontRingValue
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: root.remotePct >= 0 ? root.levelColor(root.remotePct)
                                               : Theme.gaugeTickSec
                }
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    spacing: Theme.spacePill
                    Repeater {
                        model: 5
                        delegate: Rectangle {
                            width: 18
                            height: 12 + index * 8
                            anchors.bottom: parent.bottom
                            radius: 2
                            color: index < root.barCount(root.remotePct)
                                   ? root.levelColor(root.remotePct)
                                   : Theme.border
                        }
                    }
                }
            }

            // 旧格条已并入上方「远端/本地信号」Item（2026-11-18）
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Theme.border
                opacity: 0.6
            }

            // 噪声 / FEC 修复
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: "噪声"
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                    Text {
                        text: root.noiseRaw >= 0 ? root.noiseRaw.toString() : "—"
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: Theme.textPrimary
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: "FEC 修复"
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                    Text {
                        text: root.fixedErrors.toString()
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: root.fixedErrors > 0 ? Theme.warning : Theme.textPrimary
                    }
                }
            }
        }
    }

    // ===== 链路统计（MAVLink + 图传，2026-12-03）=====
    // 数据源全部可测：LinkManager 快照 + VideoController 统计；
    // RADIO_STATUS 缺失时（IP 电台常见）由本区承担链路可观测性。
    GridLayout {
        Layout.fillWidth: true
        // 窄栏（<460）改用下方单卡摘要，避免两卡竖排被视口裁切
        visible: root.width >= 460
        columns: width >= 460 ? 2 : 1
        columnSpacing: Theme.spaceMD
        rowSpacing: Theme.spaceMD

        // ---- MAVLink 链路 ----
        StatCard {
            Layout.preferredHeight: 168
            title: "MAVLink 链路"
            headerRight: root.linkStateText
            headerRightColor: root.linkUp ? Theme.success : Theme.warning

            StatRow { label: "对端"; value: root.linkField("peerText", "—") }
            StatRow { label: "收包"; value: String(root.linkField("packetsReceived", 0)) }
            StatRow { label: "拒包"; value: String(root.linkField("packetsRejected", 0)) }
            StatRow { label: "丢包"; value: String(root.linkField("packetsDropped", 0)) }
            StatRow {
                label: "延迟"
                value: root.mavlinkRttMs >= 0 ? root.mavlinkRttMs + " ms" : "—"
            }
            Item { Layout.fillHeight: true }
        }

        // ---- 图传链路 ----
        StatCard {
            Layout.preferredHeight: 168
            title: "图传链路"
            headerRight: root.videoStreaming
                        ? "已连接"
                        : (root.videoStatus !== "" ? root.videoStatus : "未连接")
            headerRightColor: root.videoStreaming ? Theme.success : Theme.textSecondary

            Text {
                text: root.videoUrl !== "" ? root.videoUrl : "—"
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
                elide: Text.ElideMiddle
                Layout.fillWidth: true
            }
            StatRow { label: "码率"; value: root.videoRateText() }
            StatRow { label: "解码"; value: root.videoFpsText() }
            StatRow { label: "丢包"; value: root.videoLossText() }
            StatRow { label: "抖动"; value: root.videoJitterText() }
            StatRow { label: "延迟"; value: root.videoLatencyText() }
            Item { Layout.fillHeight: true }
        }
    }

    // 窄栏摘要（2026-12-03）：单卡三行，避免两张 168 高卡竖排被视口裁切
    StatCard {
        Layout.preferredHeight: 116
        visible: root.width < 460
        title: "链路摘要"

        Text {
            text: "MAVLink " + root.linkStateText
                  + (root.mavlinkRttMs >= 0
                     ? " · " + root.mavlinkRttMs + " ms" : "")
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: root.linkUp ? Theme.success : Theme.warning
            elide: Text.ElideRight
            Layout.fillWidth: true
        }
        Text {
            text: root.videoStreaming
                  ? "图传 已连接 · " + root.videoRateText()
                    + " · " + root.videoFpsText()
                  : "图传 " + (root.videoStatus !== ""
                               ? root.videoStatus : "未连接")
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: root.videoStreaming ? Theme.success : Theme.textSecondary
            elide: Text.ElideRight
            Layout.fillWidth: true
        }
        Text {
            text: "延迟 " + root.videoLatencyText()
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: Theme.textPrimary
        }
    }
}
