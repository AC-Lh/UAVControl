import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 右栏第二行右列：遥测四格田字（2026-11-18 用户改版，2026-12-14 自
// main.qml 拆出）。
// 地速 / 电池余量 / Home 距离 / 罗盘 2×2 等分田字格——原三卡竖排加宽为
// 双列，电池卡拆分（余量与 Home 距离各占一格）。互换态保持可见（纯遥测，
// 不随视频去留）。凹陷仪表井沿用旧视频侧仪表列的立体语言（gaugePanel
// 井底 + gaugeBezel 外线 + 内亮环 + 上/左内影 下/右内光）。
// 2026-11-18 去滚动改版（信息界面禁止滑动）：列内滚动兜底退役，GridLayout
// 直挂吃满第二行——四格 fillHeight 等分（preferred 170，田字对齐），
// 窗口矮时格子收紧到 148 下限而不是滚动。
//
// 拆分约定：本组件只读，不持有业务状态。host 注入 main.qml 根对象只为
// 复用 telemetryValue()/fmtDistance() 两个展示格式化函数；几何输入
// （窗口宽/地图宽度比例）走显式属性，**不读父布局宽度**（绑定环教训见下）。
GridLayout {
    id: sideCardGrid

    // main.qml 根对象（只用于调用展示格式化函数与读 vehicle）
    property var host: null
    // 地图列宽占比（appSettings.mapWidthRatio），用于反算右栏可用宽
    property real mapWidthRatio: 0.66
    // 低电阈值单一真相注入（appSettings.fleetLowBatteryPct）
    property int lowBatteryPct: 20

    // 宽度必须双向锁死（2026-11-18 二次修复）：只写 preferredWidth
    // 时，四格内仪表的隐式宽度（DroneBattery 200 / DistanceBar 144
    // / SpeedArc 144）经 GridLayout 传导成 implicitWidth≈738，
    // RowLayout 的隐式下限压不住它——实测田字格吃走 738px，
    // 页签区只剩 205、内容卡 103，三卡被挤成窄条（真启动
    // DBG 实测 midArea=955 tabPage=205 side=738）。
    // maximumWidth 钳住隐式下限；四格显式 preferredWidth 使
    // GridLayout 隐式宽 = 2×180+8 = 368，与公式自洽。
    // 0.31 比例：955 宽档 → 296，让内容卡拿到 555（三列阈值
    // 528 + margins），三卡才能并排显示全部 7 行。
    // 宽度按"剩余可用"反算（S-40）：原 220 硬地板在 1024
    // 最小窗（地图优先 0.66 档右栏约 344）把内容卡挤到 ~30px。
    // 下限收到 170（单列仪表仍可读），上限 368（2×180+8）。
    readonly property int cardW: {
        // 可用宽度按右栏 preferredWidth 的同一算式推导，
        // **不读父布局宽度**——布局宽度经布局引擎重入本项
        // preferredWidth 求值，真启动实测报
        // "Binding loop detected for property cardW"。
        // 与 colAvailH 用 root.height 推导同一教训。
        var panelW = Math.max(340,
            Math.min(host ? host.width * (1 - mapWidthRatio) : 1000, 1100))
        var avail = panelW
                    - Math.round(70 * Theme.screenScale)
                    - 300 - Theme.spaceLG * 2
        return Math.round(Math.max(170, Math.min(368, avail)))
    }
    Layout.preferredWidth: cardW
    Layout.maximumWidth: cardW
    Layout.minimumWidth: 170
    Layout.fillHeight: true
    // 窄宽档单列（S-40）：两列时每格不足 85px，仪表降级失效
    columns: cardW < 300 ? 1 : 2
    columnSpacing: Theme.spaceSM
    rowSpacing: Theme.spaceSM

    // === 格 1（左上）：关键遥测——地速半圆表 ===
    // "关键遥测"标题（原第一行标题行迁入，契约锚定不得改名）
    // 相对高度 AltitudeStrip 已退役（2026-11-18 用户决策：
    // DronePFD 内高度带已覆盖同一数据，双处同显冗余）。
    // SpeedArc 给足高度：刻度数字按 R+14 极坐标定位，
    // 矮表时上刻度撞顶部注记（重叠实测），格高 ≥170。
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        // 显式首选宽（2026-11-18 二次修复）：让 GridLayout
        // 隐式宽 = 2×180+8 而不是被仪表隐式宽撑到 738
        Layout.preferredWidth: 180
        Layout.preferredHeight: 170
        // 不设最小值（2026-11-18 二次修复）：任何 minimum
        // 都会顶住父行预算，矮窗口下把整格网格挤出行外覆盖
        // 第三行。允许压扁 + clip，内部仪表尺寸已按格高
        // 自适应（CompassGauge/DistanceBar 的 min 公式）。
        radius: Theme.radiusControl
        color: Theme.gaugePanel
        border.width: 1
        border.color: Theme.gaugeBezel
        // 裁到格框内：极端矮格时仪表骨架不溢出盖邻居
        clip: true

        // ---- 立体边框（凹陷井；角部内缩防伸出圆角）----
        Rectangle {
            anchors { fill: parent; margins: 1 }
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1
            border.color: Theme.gaugeWellRim
        }
        Rectangle {
            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellShadowTop
        }
        Rectangle {
            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellShadowLeft
        }
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellLightBottom
        }
        Rectangle {
            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellLightRight
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Theme.spaceSM
            spacing: Theme.spaceXS

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceXS
                Text {
                    text: "关键遥测"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    color: Theme.gaugeTickSec
                }
                Item { Layout.fillWidth: true }
                // 顶部注记上移到标题行（与刻度数字分离，避免重叠）
                Text {
                    text: gsArc.title + (gsArc.unit !== "" ? " · " + gsArc.unit : "")
                          + (gsArc.valid ? "" : " · 等待数据")
                    font.pixelSize: Theme.fontGaugeTick
                    color: Theme.gaugeTickSec
                }
            }

            // 地速半圆表（0~30 m/s 量程，与 ASPD 竖条同量程）
            SpeedArc {
                id: gsArc
                Layout.fillWidth: true
                Layout.fillHeight: true
                title: "地速"
                semanticName: "地速"
                showHeader: false
                maxValue: 30
                tickInterval: 10
                arcColor: Theme.warning
                valid: host && host.vehicle ? host.vehicle.navigationValid : false
                value: host && host.vehicle && host.vehicle.navigationValid
                       ? host.vehicle.groundSpeed : 0
                readout: host ? host.telemetryValue(
                                    host.vehicle && host.vehicle.navigationValid,
                                    host.vehicle ? host.vehicle.groundSpeed : 0, 1) : "—"
                unit: "m/s"
            }
        }
    }

    // === 格 2（右上）：电池余量 ===
    // 电池条沿用详情卡同款 DroneBattery（2026-11-10 决策）。
    // DroneBattery 内部对余量 -1 已做"余量未报告"呈现
    //（壳体骨架 + "—" + 状态语），不需要再包判据。
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.preferredWidth: 180
        Layout.preferredHeight: 170
        radius: Theme.radiusControl
        color: Theme.gaugePanel
        border.width: 1
        border.color: Theme.gaugeBezel
        clip: true

        Rectangle {
            anchors { fill: parent; margins: 1 }
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1
            border.color: Theme.gaugeWellRim
        }
        Rectangle {
            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellShadowTop
        }
        Rectangle {
            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellShadowLeft
        }
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellLightBottom
        }
        Rectangle {
            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellLightRight
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Theme.spaceSM
            spacing: Theme.spaceXS

            Text {
                text: "电池余量"
                font.pixelSize: Theme.fontGaugeTick
                color: Theme.gaugeTickSec
            }
            DroneBattery {
                Layout.fillWidth: true
                valid: host && host.vehicle ? host.vehicle.batteryValid : false
                percent: host && host.vehicle ? host.vehicle.batteryRemaining : -1
                lowPct: sideCardGrid.lowBatteryPct
            }
        }
    }

    // === 格 3（左下）：Home 距离里程尺 ===
    // 0~5000m 量程，超量程游标满格钳制；刻度数字 ≥1000
    // 由组件缩写 k
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.preferredWidth: 180
        Layout.preferredHeight: 170
        radius: Theme.radiusControl
        color: Theme.gaugePanel
        border.width: 1
        border.color: Theme.gaugeBezel
        clip: true

        Rectangle {
            anchors { fill: parent; margins: 1 }
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1
            border.color: Theme.gaugeWellRim
        }
        Rectangle {
            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellShadowTop
        }
        Rectangle {
            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellShadowLeft
        }
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellLightBottom
        }
        Rectangle {
            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellLightRight
        }

        DistanceBar {
            anchors {
                left: parent.left; right: parent.right
                verticalCenter: parent.verticalCenter
                margins: Theme.spaceSM
            }
            // 高度跟随格子（2026-11-18 layout 修复）：矮窗口
            // 四格压缩到 <96 时固定 80 会溢出格框盖邻居
            height: Math.min(80, parent.height - Theme.spaceSM * 2)
            title: "Home 距离"
            semanticName: "Home 距离"
            maxDistance: 5000
            tickInterval: 2500
            valid: host && host.vehicle ? host.vehicle.homeNavigationValid : false
            distance: host && host.vehicle && host.vehicle.homeNavigationValid
                      ? host.vehicle.homeDistance : 0
            readout: host && host.vehicle && host.vehicle.homeNavigationValid
                     ? host.fmtDistance(host.vehicle.homeDistance) : "—"
        }
    }

    // === 格 4（右下）：罗盘卡——航向 + Home 方位 ===
    // 2026-11-17 三行改版：罗盘从 PFD 行左端迁入本列——
    // 航向与姿态/速度/高度分列两行，扫读动线 = PFD（第一行）
    // → 罗盘（第二行右列）；窄栏航向判读由地图 Home 标记
    // 与机标朝向兜底。
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.preferredWidth: 180
        Layout.preferredHeight: 170
        radius: Theme.radiusControl
        color: Theme.gaugePanel
        border.width: 1
        border.color: Theme.gaugeBezel
        clip: true

        Rectangle {
            anchors { fill: parent; margins: 1 }
            radius: parent.radius - 1
            color: "transparent"
            border.width: 1
            border.color: Theme.gaugeWellRim
        }
        Rectangle {
            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellShadowTop
        }
        Rectangle {
            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellShadowLeft
        }
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
            height: 1; color: Theme.gaugeWellLightBottom
        }
        Rectangle {
            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
            width: 1; color: Theme.gaugeWellLightRight
        }

        CompassGauge {
            anchors.centerIn: parent
            // 尺寸跟随格子（2026-11-18 layout 修复）：固定
            // 128 在矮格中上下溢出盖到相邻格；16 = 上下
            // spaceSM 呼吸合计
            width: Math.min(128, parent.height - Theme.spaceSM * 2)
            height: width
            valid: host && host.vehicle ? host.vehicle.navigationValid : false
            heading: host && host.vehicle && host.vehicle.navigationValid
                     ? host.vehicle.heading : 0
            homeBearing: host && host.vehicle && host.vehicle.homeNavigationValid
                         ? host.vehicle.homeBearing : -1
        }
    }
}
