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
//   · 参考件中无协议数据源的展示项（延迟/吞吐/速率/工作频点信道/
//     发射功率标签）一律删除——显示即编造；
//   · 接收错误是计数不是百分比，按计数呈现；三态色（success/warning/
//     danger）只用于真实可判读的分档。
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

    // ---- 多链路总览数据（2026-11-11 路线 B 架构实况，只读监视）----
    // linksSnapshot 的 QML 消费面（设置页链路卡同源快照）：每链路
    // {id, transport, state, primary, peerText, packetsReceived,
    //  packetsDropped, packetsRejected, lastMessageId}。main.qml 置脏 +
    // 1s 节流刷新（context property 信号不建绑定，照 SettingsPage 惯例）。
    property var linksData: []
    // 当前机绑定链路 id（vehicleRegistry.linkIdForSysid）：空串 = 未绑定
    //（含 SITL 探针链路未命名形态）。指令上行按"目标机所在链路"路由，
    // 当前机绑在哪条链路上是排查控制失联的第一现场。
    property string boundLinkId: ""

    // 状态刻度与设置页 linkStateText/linkStateColor 同源同义：
    // 0 未连接（灰）/ 1 监听中（黄，端口已开尚无心跳）/ 2 已连接（绿）/
    // 3 丢失（红）。"监听中"不得写成"已绑定"——会与"当前机绑定链路"
    // 标识撞语义（实测混淆）。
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

    // ---- 两张信号环卡（窄栏 1 列回流）----
    GridLayout {
        Layout.fillWidth: true
        columns: width > 620 ? 2 : 1
        columnSpacing: Theme.spaceMD
        rowSpacing: Theme.spaceMD

        // ===== 卡 1：链路质量（本地 RSSI）=====
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 300
            radius: Theme.radiusCard
            color: Theme.surfaceRaised
            border.width: 1
            border.color: Theme.border

            Accessible.role: Accessible.Graphic
            Accessible.name: "链路质量：" + qualityText(localPct)
                + (localPct >= 0 ? "，" + localPct + " %" : "")

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: Theme.spaceMD
                spacing: Theme.spaceXS

                Text {
                    text: "链路质量"
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                    color: Theme.textPrimary
                }

                // 链路质量分段环灯（2026-11-06 与视频区电池盘同一"健康度"
                // 语言：10 段离散灯，读数即亮了几段；不再是 3/4 连续弧+针）
                SegmentedRing {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 196
                    Layout.preferredHeight: 186
                    segments: 10
                    title: "质量"
                    unit: "%"
                    readout: localPct >= 0 ? localPct.toString() : "—"
                    arcColor: levelColor(localPct)
                    valid: localPct >= 0
                    percent: localPct / 100.0
                    semanticName: "链路质量"
                }

                // 状态行：圆点 + 分档文案（与环色同源双编码）
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: Theme.spaceXS

                    Rectangle {
                        width: 7; height: 7; radius: 3.5
                        Layout.alignment: Qt.AlignVCenter
                        color: levelColor(localPct)
                    }
                    Text {
                        text: qualityText(localPct)
                        font.pixelSize: Theme.fontCaption
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: levelColor(localPct)
                    }
                }

                // 分隔线 + 三小指标（RSSI 原值 / TX 缓冲 / 接收错误）
                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: Theme.border
                    opacity: 0.6
                }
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
                            text: rssiRaw >= 0 ? rssiRaw.toString() : "—"
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: levelColor(localPct)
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
                            text: txbufPercent >= 0 ? txbufPercent + " %" : "—"
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: txbufPercent >= 90 ? Theme.warning : Theme.textPrimary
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
                            text: rxErrors.toString()
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: rxErrors > 0 ? Theme.warning : Theme.textPrimary
                        }
                    }
                }
            }
        }

        // ===== 卡 2：远端信号（remoteRssi）+ 五格条 =====
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 300
            radius: Theme.radiusCard
            color: Theme.surfaceRaised
            border.width: 1
            border.color: Theme.border

            Accessible.role: Accessible.Graphic
            Accessible.name: "远端信号：" + qualityText(remotePct)
                + (remotePct >= 0 ? "，" + remotePct + " %" : "")

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: Theme.spaceMD
                spacing: Theme.spaceXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceXS
                    Text {
                        text: "远端信号"
                        font.pixelSize: Theme.fontBody
                        font.bold: true
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                    }
                    Text {
                        text: "飞控收到的 GCS 信号"
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                    }
                }

                // 远端信号分段环灯（同"健康度"语言）
                SegmentedRing {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 196
                    Layout.preferredHeight: 186
                    segments: 10
                    title: "远端"
                    unit: "%"
                    readout: remotePct >= 0 ? remotePct.toString() : "—"
                    arcColor: levelColor(remotePct)
                    valid: remotePct >= 0
                    percent: remotePct / 100.0
                    semanticName: "远端信号"
                }

                // 五格信号条（本地质量分档；同排行末格不齐时跳位收进 Row）
                Row {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: Theme.spacePill

                    Repeater {
                        model: 5
                        delegate: Rectangle {
                            width: 14
                            height: 10 + index * 6
                            anchors.bottom: parent.bottom
                            radius: 2
                            color: index < root.barCount(root.localPct)
                                   ? root.levelColor(root.localPct)
                                   : Theme.border
                        }
                    }
                }

                // 分隔线 + 噪声 / FEC 修复
                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: Theme.border
                    opacity: 0.6
                }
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
                            text: noiseRaw >= 0 ? noiseRaw.toString() : "—"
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
                            text: fixedErrors.toString()
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: fixedErrors > 0 ? Theme.warning : Theme.textPrimary
                        }
                    }
                }
            }
        }
    }

    // ---- 多链路总览（2026-11-11 路线 B 架构实况，只读监视）----
    // 与设置页链路卡同源快照、不同形态：监视语境不做断开/添加（配置归
    // 设置页），行密度更高，并增加"当前机绑定链路"标识——指令上行按
    // "目标机所在链路"路由（sendToSysid），当前机绑在哪条链路上是排查
    // 控制失联的第一现场。单链路时代语义（心跳来包即绑定）由 Registry
    // 自动维护，无需用户干预。
    Rectangle {
        Layout.fillWidth: true
        radius: Theme.radiusCard
        color: Theme.surfaceRaised
        border.width: 1
        border.color: Theme.border
        implicitHeight: linkOverviewCol.implicitHeight + Theme.spaceMD * 2

        Accessible.role: Accessible.List
        Accessible.name: "多链路总览，共 " + linksData.length + " 条链路"
            + (boundLinkId !== "" ? "，当前机绑定在 " + boundLinkId : "，当前机未绑定链路")

        ColumnLayout {
            id: linkOverviewCol
            x: Theme.spaceMD; y: Theme.spaceMD
            width: parent.width - Theme.spaceMD * 2
            spacing: Theme.spaceSM

            RowLayout {
                width: parent.width
                spacing: Theme.spaceXS
                Text {
                    text: "链路总览"
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                    color: Theme.textPrimary
                }
                Text {
                    // 数据源说明：RADIO_STATUS 只数传电台才发，本卡不依赖
                    // 它——链路状态/计数是通道层事实，任何链路都有
                    text: "通道层实况 · 当前机绑定标识"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
                Text {
                    text: boundLinkId !== "" ? "当前机 · " + boundLinkId : "当前机未绑定"
                    font.pixelSize: Theme.fontCaption
                    font.family: Theme.fontFamilyMono
                    color: boundLinkId !== "" ? Theme.textPrimary : Theme.textSecondary
                }
            }

            // 空态：无链路（setupUdpLinks 失败/全部断开）——明确说，不装正常
            Text {
                visible: linksData.length === 0
                text: "无链路：在设置页「数传链路」添加 UDP 端口或串口连接"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }

            Repeater {
                model: linksData
                delegate: ColumnLayout {
                    width: linkOverviewCol.width
                    spacing: Theme.spaceTight   // 行1/行2 紧贴（spaceTight=2 命名档，禁字面量）

                    // 行 1：状态点 + 类型 + 名 + [主]徽标 + [当前机]徽标 + 状态
                    RowLayout {
                        width: parent.width
                        spacing: Theme.spaceXS

                        Rectangle {
                            Layout.alignment: Qt.AlignVCenter
                            width: 6; height: 6; radius: 3
                            color: linkStateColor(modelData.state)
                        }
                        Text {
                            text: modelData.transport === "udp" ? "UDP" : "串口"
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: Theme.textSecondary
                        }
                        Text {
                            text: String(modelData.id).indexOf(":") >= 0
                                  ? String(modelData.id).slice(
                                        String(modelData.id).indexOf(":") + 1)
                                  : String(modelData.id)
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: Theme.textPrimary
                            elide: Text.ElideRight
                            Layout.maximumWidth: Math.round(140 * Theme.screenScale)
                        }
                        // 主链路徽标（primary 永不移除，兜底链路；样式同设置页）
                        Rectangle {
                            visible: modelData.primary
                            implicitWidth: Math.round(18 * Theme.screenScale)
                            implicitHeight: Math.round(16 * Theme.screenScale)
                            radius: Theme.radiusChip
                            color: Theme.accentDeep
                            Text {
                                anchors.centerIn: parent
                                text: "主"
                                font.pixelSize: Theme.fontLabel
                                color: Theme.overlayForeground
                            }
                        }
                        // 当前机绑定标识（本卡灵魂：指令上行路由的第一现场）
                        Rectangle {
                            visible: boundLinkId === String(modelData.id)
                            implicitWidth: boundChipText.implicitWidth + Theme.spaceSM
                            implicitHeight: Math.round(16 * Theme.screenScale)
                            radius: Theme.radiusChip
                            color: Theme.success
                            Text {
                                id: boundChipText
                                anchors.centerIn: parent
                                text: "当前机"
                                font.pixelSize: Theme.fontLabel
                                color: Theme.overlayForeground
                            }
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            text: linkStateLabel(modelData.state)
                            font.pixelSize: Theme.fontBody
                            color: linkStateColor(modelData.state)
                        }
                    }
                    // 行 2：对端 + 收/丢包计数（mono 弱色，监视密度）
                    Text {
                        width: parent.width
                        text: (modelData.peerText !== "" && modelData.peerText !== "—"
                               ? "对端 " + modelData.peerText + " · " : "")
                              + "收包 " + Number(modelData.packetsReceived)
                              + " · 丢包 " + Number(modelData.packetsDropped)
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
}
