import QtQuick 2.12
import QtQuick.Layouts 1.12

// GPS 状态徽章（顶部状态栏）。
//
// 为什么值得加：GPS 定位质量（fix 类型）是"能不能飞"的判据之一，原先埋在
// 右栏遥测面板一行文本里（"24 / 3"），飞行中确认定位质量必须把视线移到右栏。
// 提升到全局状态栏后与链路状态同级，盯地图/视频时余光可读。
//
// 数据由 main.qml 从 VehicleState 直绑，本组件是纯显示件：
//   valid=false（未收到 GPS_RAW_INT 或超时）→ 显示"无数据"，
//   不把 fixType=0 伪装成实时读数；HDOP 只有在 eph 有估计值时显示
//   （hdopValid 的哨兵规则与详情页一致，缺失不显示而不是显示 0）。
//
// fix 质量用"文字 + 颜色"双重编码，不靠颜色单独表意（强光/色盲下也能读）。
// 颜色沿用项目的状态语义：绿=好、黄=降级、红=不可用；RTK 用青色区别于
// 普通 3D 定位（红色在本项目是保留告警色，不能用于 RTK 标记）。
Rectangle {
    id: root
    implicitWidth: contentRow.implicitWidth + 16
    implicitHeight: 22

    property bool valid: false
    property int fixType: 0            // GPS_RAW_INT.fix_type
    property int satellites: 0
    property bool hdopValid: false
    property real hdop: 0

    // 状态色 / 标签：单一定义在 Theme（gpsFixColor/gpsFixLabel），
    // UX-EM-07 起全屏安全条四态聚合与本品共用一张 fixType 表——
    // 本组件只做呈现，不再持有第二份映射。
    readonly property color qualityColor: Theme.gpsFixColor(valid, fixType)

    readonly property string fixLabel: Theme.gpsFixLabel(valid, fixType)

    // UX-MI-04：星数骤降/明显回升时单次闪（阈值 4 颗，低于此是正常抖动）。
    property int lastSatellites: -1
    onSatellitesChanged: {
        if (!valid || !root.visible) {
            lastSatellites = valid ? satellites : -1
            return
        }
        if (lastSatellites >= 0) {
            if (satellites <= lastSatellites - 4 && satsFlash)
                satsFlash.flash(Theme.warning)
            else if (satellites >= lastSatellites + 4 && satsFlash)
                satsFlash.flash(Theme.success)
        }
        lastSatellites = satellites
    }

    radius: Theme.radiusChip
    color: Theme.bgDeep
    // 边框颜色跟随定位质量：可飞=中性蓝灰、不可飞=暗红 —— 与告警语义一致，
    // 但只有 1px 细线，不与真正的告警条抢注意力；文字/颜色本身已承载信息。
    border.width: 1
    // 状态切换 150ms 过渡（与 BatteryBadge 同惯例）：定位质量降级/恢复
    // 的色变平滑传达，不延迟感知
    Behavior on border.color { ColorAnimation { duration: 150 } }
    border.color: !valid ? Theme.border
                  : fixType >= 3 ? Theme.selection
                  : Theme.alarmEdge

    RowLayout {
        id: contentRow
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        anchors.leftMargin: Theme.spaceSM; anchors.rightMargin: Theme.spaceSM
        spacing: Theme.spacePill

        // 信号图标（2026-10-21 去 Canvas）：卫星点 + 三根阶梯信号条——
        // 信号强度条与弧线同隐喻且更现代；颜色即定位质量编码（文字徽章
        // 是主编码，图标颜色辅助）
        Item {
            width: 14; height: 14
            Layout.alignment: Qt.AlignVCenter

            Rectangle {
                x: 1.5; y: 8.5; width: 4; height: 4
                radius: 2
                color: root.qualityColor
            }
            Repeater {
                model: [5, 9, 13]
                Rectangle {
                    x: 7 + index * 2.6
                    y: 13 - modelData
                    width: 1.8; height: modelData
                    radius: 0.9
                    color: root.qualityColor
                }
            }
        }

        Text {
            text: "GPS"
            font.pixelSize: Theme.fontLabel
            font.bold: true
            color: Theme.textSecondary
        }

        // fix 徽章：文字是主编码，颜色是辅助 —— 不认识颜色也能读出定位质量。
        Rectangle {
            implicitWidth: fixText.implicitWidth + 10
            implicitHeight: 15
            radius: 2
            color: Qt.rgba(root.qualityColor.r, root.qualityColor.g,
                           root.qualityColor.b, 0.18)
            border.width: 1
            border.color: root.qualityColor

            Text {
                id: fixText
                anchors.centerIn: parent
                text: root.fixLabel
                font.pixelSize: Theme.fontCaption
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: root.qualityColor
            }
        }

        Item {
            visible: root.valid
            implicitWidth: satsText.implicitWidth + 4
            implicitHeight: satsText.implicitHeight
            Layout.alignment: Qt.AlignVCenter

            ValueFlash {
                id: satsFlash
                anchors.fill: parent
            }
            Text {
                id: satsText
                anchors.centerIn: parent
                text: root.satellites + " 星"
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
            }
        }

        Text {
            visible: root.valid && root.hdopValid
            text: "HDOP " + root.hdop.toFixed(1)
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: Theme.textSecondary
        }
    }
}
