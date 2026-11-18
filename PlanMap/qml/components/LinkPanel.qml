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

    // ---- 两张信号环卡（两列并排；窄栏 1 列回流）----
    GridLayout {
        Layout.fillWidth: true
        // 两列阈值 460（2026-11-18 去滚动修复）：原 620 在右栏内容卡
        // （~490 宽）恒走 1 列 → 两卡竖向堆叠 2×300=600，链路页总高 643，
        // 超出第二行视口 268 被裁掉六成（真启动探针实测）。两列并排后
        // 总高 = 头部 24 + 间距 12 + 卡 232 ≈ 268，一屏直览无滚动。
        columns: width >= 460 ? 2 : 1
        columnSpacing: Theme.spaceMD
        rowSpacing: Theme.spaceMD

        // ===== 卡 1：链路质量（本地 RSSI）=====
        Rectangle {
            Layout.fillWidth: true
            // 卡高 300→210（2026-11-18 截图审查）：卡内实际渲染高度高于
            // 布局声明（ColumnLayout 挤出余量），232 时末行指标被卡底裁掉。
            // 收到 210 后内容 194 > 需要 183，三小指标完整可见。
            Layout.preferredHeight: 232
            Layout.maximumHeight: 232
            clip: true
            radius: Theme.radiusCard
            color: Theme.surfaceRaised
            border.width: 1
            border.color: Theme.border

            Accessible.role: Accessible.Graphic
            Accessible.name: "链路质量：" + qualityText(localPct)
                + (localPct >= 0 ? "，" + localPct + " %" : "")

            ColumnLayout {
                anchors.fill: parent
                // 卡内边距 12→8（2026-11-18 去滚动修复）：配合卡高 232
                anchors.margins: Theme.spaceSM
                // 行距 4→0（2026-11-18）：4 个间距共 16px，正好补上
                // 卡底三小指标被裁的缺口；标题/图形/指标各有视觉分隔
                spacing: 0

                Text {
                    text: "链路质量"
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                    color: Theme.textPrimary
                }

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
                    Accessible.name: "链路质量：" + qualityText(localPct)
                        + (localPct >= 0 ? "，" + localPct + " %" : "")

                    // 百分比大读数
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        text: localPct >= 0 ? localPct + "%" : "—"
                        font.pixelSize: Theme.fontRingValue
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: localPct >= 0 ? levelColor(localPct) : Theme.gaugeTickSec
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
            // 卡高 300→210（2026-11-18 截图审查）：卡内实际渲染高度高于
            // 布局声明（ColumnLayout 挤出余量），232 时末行指标被卡底裁掉。
            // 收到 210 后内容 194 > 需要 183，三小指标完整可见。
            Layout.preferredHeight: 232
            Layout.maximumHeight: 232
            clip: true
            radius: Theme.radiusCard
            color: Theme.surfaceRaised
            border.width: 1
            border.color: Theme.border

            Accessible.role: Accessible.Graphic
            Accessible.name: "远端信号：" + qualityText(remotePct)
                + (remotePct >= 0 ? "，" + remotePct + " %" : "")

            ColumnLayout {
                anchors.fill: parent
                // 卡内边距 12→8（2026-11-18 去滚动修复）：配合卡高 232
                anchors.margins: Theme.spaceSM
                // 行距 4→0（2026-11-18）：4 个间距共 16px，正好补上
                // 卡底三小指标被裁的缺口；标题/图形/指标各有视觉分隔
                spacing: 0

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

                // 远端信号：格条 + 百分比读数（同卡 1，2026-11-18 截图审查）
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 96
                    Layout.minimumHeight: 96
                    Layout.maximumHeight: 96
                    clip: true

                    Accessible.role: Accessible.Graphic
                    Accessible.name: "远端信号：" + qualityText(remotePct)
                        + (remotePct >= 0 ? "，" + remotePct + " %" : "")

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        text: remotePct >= 0 ? remotePct + "%" : "—"
                        font.pixelSize: Theme.fontRingValue
                        font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: remotePct >= 0 ? levelColor(remotePct) : Theme.gaugeTickSec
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
}
