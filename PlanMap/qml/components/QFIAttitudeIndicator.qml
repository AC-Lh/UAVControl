import QtQuick 2.12

// 姿态仪（QFlightInstruments 视觉规格的 QML 版）。
//
// 素材与变换逻辑来自 marek-cel/QFlightinstruments（MIT 许可）的 qfi_AI：
// 四层 SVG（back 底盘 / face 刻度面 / ring 横滚环 / case 外壳+载机符号），
// 原始尺寸 240×240，俯仰比例 1.7px/度。变换按 qfi_AI::updateView() 1:1 映射：
//   · back / ring 随横滚反向旋转（-roll）；
//   · face 除随横滚旋转外，还沿"横滚后的天地轴方向"平移 —— 位移按
//     (sin(roll), cos(roll)) 分解，这正是真实地平仪的物理结构
//     （俯仰面装在横滚球内，移动方向跟着横滚走）；
//   · case 固定在最上层（含固定载机符号与外框）。
//
// 限幅与 qfi_AI 一致：pitch ±25°，roll ±180°。
// valid 门禁语义与旧 AttitudeIndicator 相同：无数据时遮罩 + "等待姿态"，
// 不把 0°/0° 伪装成实时读数。
Item {
    id: root
    implicitWidth: 240
    implicitHeight: 240

    property real pitch: 0
    property real roll: 0
    property bool valid: true

    // qfi_AI 原始参数（勿改：SVG 素材按此规格绘制）
    readonly property int _origSize: 240
    readonly property real _pixPerDeg: 1.7
    readonly property real _scale: width / _origSize

    // 帧间平滑：ATTITUDE 约 10Hz 跳变，90ms 衔接帧间数据
    Behavior on pitch { NumberAnimation { duration: 90 } }
    Behavior on roll  { NumberAnimation { duration: 90 } }

    // face 的俯仰位移：按横滚角分解到场景坐标（updateView 的 delta 公式）
    readonly property real _rollRad: roll * Math.PI / 180.0
    readonly property real _faceDX: {
        var p = Math.max(-25.0, Math.min(25.0, pitch))
        return _scale * _pixPerDeg * p * Math.sin(_rollRad)
    }
    readonly property real _faceDY: {
        var p = Math.max(-25.0, Math.min(25.0, pitch))
        return _scale * _pixPerDeg * p * Math.cos(_rollRad)
    }

    // 圆形裁剪：face 平移/旋转后超出仪表范围的部分必须裁掉
    Item {
        anchors.fill: parent
        clip: true

        // 底盘：随横滚反向旋转
        Image {
            source: "qfi/ai_back.svg"
            sourceSize: Qt.size(root._origSize, root._origSize)
            width: root.width; height: root.height
            rotation: -root.roll
            transformOrigin: Item.Center
        }

        // 刻度面：随横滚旋转 + 沿横滚轴平移（物理正确性关键）
        Image {
            source: "qfi/ai_face.svg"
            sourceSize: Qt.size(root._origSize, root._origSize)
            width: root.width; height: root.height
            rotation: -root.roll
            transformOrigin: Item.Center
            // QGraphicsItem::moveBy 是父坐标平移 —— 用 Translate 放在
            // Rotation 之前，渲染序 = 平移 ∘ 旋转，与 C++ 语义一致
            transform: [
                Translate { x: root._faceDX; y: root._faceDY }
            ]
        }

        // 横滚环：随横滚反向旋转
        Image {
            source: "qfi/ai_ring.svg"
            sourceSize: Qt.size(root._origSize, root._origSize)
            width: root.width; height: root.height
            rotation: -root.roll
            transformOrigin: Item.Center
        }
    }

    // 外壳：固定在最上层（ai_case.svg 含固定载机符号）
    Image {
        source: "qfi/ai_case.svg"
        sourceSize: Qt.size(root._origSize, root._origSize)
        width: root.width; height: root.height
    }

    // 无效遮罩：压在所有图层之上 —— 无数据时读数全部不可信
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        visible: !root.valid
        color: "#b0000000"

        Text {
            anchors.centerIn: parent
            text: "等待姿态"
            font.pixelSize: 13
            font.bold: true
            color: Theme.textSoft
        }
    }
}
