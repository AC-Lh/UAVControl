import QtQuick 2.12
import QtQuick.Layouts 1.12

// 右栏第一行：图传视频（左）| 主飞行显示 PFD（右）
//（2026-11-17 三行改版；2026-12-14 自 main.qml 拆出，巨石拆分第六批）。
//
// 本行是右栏唯一参与「动态换父」的区块，两个方向的换父目标都必须能被
// main.qml 引用：
//   - mapContainer 互换态换父到组件根（main.qml 仍写实例 id rightTopArea）；
//   - videoContainer 停靠态换父到视频宿主 → 经 property alias videoHost
//     暴露给 main.qml（内部 id 跨文件不可见）。
// 换父语义与几何算式一行未改：换的是同一个 Item，父项宽度/高度锚定照旧。
//
// 拆分约定：本组件不持有业务状态，图传画幅/仪表高度/互换态/投放高亮与
// 飞机遥测全部经 host（main.qml 根对象）读取；布局量（videoCollapsed /
// colAvailH）与断点输入（controlPanel.width）按值注入——组件内看不到
// main.qml 的 rightPanel / controlPanel 两个 id。
Item {
    id: rightTopArea

    // main.qml 根对象（host 注入）：本组件不出现 main.qml 的 root id。
    property var host: null
    // 布局注入（原 rightPanel.videoCollapsed / rightPanel.colAvailH）
    property bool videoCollapsed: false
    property real colAvailH: 0
    // 断点注入（原 controlPanel.width）：PFD 驻泊判据用，同旧仪表列断点 600
    property real controlPanelWidth: 0
    // 视频宿主挂载点（videoContainer.parent 的停靠目标）
    property alias videoHost: videoHostItem

    Layout.fillWidth: true
    // 高度公式按 videoHost 宽算（2026-10-21 比例贴合收紧）：
    // 画面贴合画幅无上下黑边，画幅未知回退 16:9；非互换态上限
    // 0.42 栏高（2026-10-22 表盘加大档），下限 160。
    // 三行改版（2026-11-17）新增 PFD 下限：PFD 挂载时行高
    // ≥ PFD 高 + spaceLG 组内呼吸——PFD 竖向居中不被裁。
    // 无绑定环：videoHost 宽依赖本区宽度（横向）、行高依赖
    // videoHost 宽与 host.pfdHeight（后者只随 controlPanel 宽
    // 分档），全部输入互不依赖对方的高度。
    readonly property real videoAspectH:
        videoHostItem.width / (host && host.streamAspect > 0
                               ? host.streamAspect : (16 / 9))
    // PFD 挂载判据：互换态与窄栏（<600，同旧仪表列断点）隐藏，
    // videoHost 右缘回落本区右缘
    readonly property bool pfdDocked:
        !(host && host.contentSwapped) && controlPanelWidth >= 600
    // 驻泊态行高 = PFD 高 + spaceSM，并钳到可用高度的 30%
    //（2026-11-18 二次修复）：原公式是纯固定值，矮窗口里第一行
    // 与第三行各自"按内容取高"，两者之和超可用高度时中间行
    // 被压成 0、第三行溢出窗口底缘（真启动截图实证）。第一/
    // 第三行都改成随 colAvailH 收缩，中间信息行才有生存空间。
    // 1080p 下 248 < 314 不触发，主场景尺寸不变。
    readonly property real row1H: videoCollapsed ? 32
        : !(host && host.contentSwapped)
          ? (pfdDocked
             ? Math.min((host ? host.pfdHeight : 0) + Theme.spaceSM,
                        colAvailH * 0.30)
             : Math.min(colAvailH * 0.42, Math.max(160, videoAspectH)))
          : colAvailH / 4
    Layout.preferredHeight: row1H
    Layout.maximumHeight: row1H
    // 下限 132：PFD 收到该高度仍可读（仪表内部字号随直径自适应）
    Layout.minimumHeight: videoCollapsed ? 32 : Math.min(160, colAvailH * 0.30)

    // 中左：视频宿主（videoContainer 动态挂这里，见其 parent 绑定）。
    // PFD 隐藏（互换态/窄栏）时右缘回落本区右缘（spaceSM 呼吸）。
    Item {
        id: videoHostItem
        anchors {
            top: parent.top; bottom: parent.bottom
            topMargin: Theme.spaceSM
            left: parent.left; leftMargin: Theme.spaceSM
            right: rightTopArea.pfdDocked ? pfdInstrument.left : parent.right
            rightMargin: Theme.spaceSM
        }

        // 投放区高亮
        Rectangle {
            anchors.fill: parent
            visible: host ? host.videoDragOverDock : false
            radius: 4
            color: "transparent"
            border.width: 2
            border.color: Theme.accent
            Text {
                anchors.centerIn: parent
                text: "松手回停靠"
                font.pixelSize: Theme.fontEmphasis
                color: Theme.accent
            }
        }
    }

    // 右：主飞行显示（PFD，图二稿）——[THR][空速带][姿态仪][高度带][V/S]
    // 单组件承载（2026-10-22 移植），内含 valid 遮罩/Accessible/
    // 边缘淡出。高度 = host.pfdHeight（gaugeSize × 1.25），宽度由
    // 组件 implicitWidth 按 height 推导——不设 width（拉伸变形），
    // 锚右缘垂直居中。三行改版前 PFD 与罗盘同行排在第二行仪表区。
    DronePFD {
        id: pfdInstrument
        anchors {
            right: parent.right; rightMargin: Theme.spaceSM
            verticalCenter: parent.verticalCenter
        }
        visible: rightTopArea.pfdDocked
        // 高度跟随行高（2026-11-18 二次修复）：行高被 colAvailH
        // 收缩时固定 pfdHeight 会溢出第一行、压到第二行上。
        // 1080p 下行高 248 ≥ pfdHeight 不触发，尺寸不变。
        height: Math.min(host ? host.pfdHeight : 0, rightTopArea.row1H - Theme.spaceSM)
        attitudeValid: host && host.vehicle ? host.vehicle.attitudeValid : false
        navigationValid: host && host.vehicle ? host.vehicle.navigationValid : false
        throttleValid: host && host.vehicle ? host.vehicle.throttleValid : false
        positionValid: host && host.vehicle ? host.vehicle.positionValid : false
        roll: host && host.vehicle && host.vehicle.attitudeValid ? host.vehicle.roll : 0
        pitch: host && host.vehicle && host.vehicle.attitudeValid ? host.vehicle.pitch : 0
        throttle: host && host.vehicle && host.vehicle.throttleValid ? host.vehicle.throttle : 0
        speed: host && host.vehicle && host.vehicle.navigationValid ? host.vehicle.airspeed : 0
        altitude: host && host.vehicle && host.vehicle.positionValid ? host.vehicle.altMsl : 0
        climbRate: host && host.vehicle && host.vehicle.navigationValid ? host.vehicle.climbRate : 0
    }
}
