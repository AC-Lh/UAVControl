import QtQuick 2.12

// 垂直高度带（M1）：右栏仪表簇滑尺（2026-10-16 自视频 HUD 迁入常驻化）。
// 为什么值得做：高度是飞行监控五要素之一，原先藏在曲线页/详情页要切页签；
// HUD 角标只有瞬时数值、没有趋势感。滑尺把"当前高度 + 升降方向"变成
// 余光可读的图形——刻度流动，一眼看出正在接近/远离哪个高度档。
//
// 2026-10-21 去 Canvas → 全声明式矢量：刻度 = Repeater 51 项（1m 一格，
// 窗 ±25m），每项 y 绑定 _dispAlt——遥测只改一个属性，GPU 合成零 CPU
// 光栅（原 Canvas 全画布重绘 + 纹理重传退役）；显示值走 120ms InOutQuad
// 平滑（与姿态仪/竖条同惯例），绑定重算收敛到动画帧率。
// 绘制与 PFD 暗盘族同语言：hudPanel 盘面 + hudBezel 描边 + hudPrimary
// 白刻度 + hudMinor 次级 + 中央读数窗（固定青锚点描边），与竖条/罗盘
// 同一固定色系（不随 UI 主题——同一行仪表混两种色族会在浅色主题下割裂）。
//
// 数据契约：valid=false 时显示 "ALT --" 遮罩，不拿 0m 伪装成在地面
// （全 UI 铁律：缺失值禁止伪装成 0）。climbRate 仅用于方向箭头。
Item {
    id: root
    implicitWidth: 54
    implicitHeight: 220

    property real altitude: 0           // m（海拔 MSL）
    property bool valid: false
    property real climbRate: 0          // m/s，navigationValid 门控下传入
    property real windowM: 25           // 可视窗 ±25m
    readonly property int majorStep: 5  // 主刻度 5m（±25m 窗内 11 条）

    // 显示值平滑（绑定重算收敛到动画帧率，遥测直灌也不抖）
    property real _dispAlt: valid ? altitude : 0
    Behavior on _dispAlt { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    readonly property real _pxPerM: height / (2 * windowM)

    // 刻度边缘淡出（2026-10-22 参考件细节）：离中心越远越淡，替代遮罩层
    //（纯声明式：每个刻度项按自身距中心距离算 opacity，零额外图元）
    function _edgeFade(yc) {
        var half = height / 2
        var d = Math.abs(yc - half) / Math.max(1, half - 20)
        return Math.max(0.15, 1 - d * d)
    }

    // 盘面（hudPanel 暗盘 + hudBezel 描边，圆角 6 与竖条同形）；clip 裁掉
    // 平滑动画期间滑出上下缘的刻度（矩形裁剪对纵向流带刚好够用）
    Rectangle {
        anchors.fill: parent
        radius: 6
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel
        clip: true

        // 刻度：1m 一格（右缘短线），majorStep 主刻度带数字。
        // m 从 ceil(alt-25) 起 51 项，覆盖 [alt-25, alt+25] 整窗
        Repeater {
            model: 51

            Item {
                readonly property int m: Math.ceil(root._dispAlt - root.windowM) + index
                readonly property bool major: m % root.majorStep === 0
                readonly property real yC: root.height / 2 - (m - root._dispAlt) * root._pxPerM
                width: root.width
                y: 0
                // 边缘淡出（与刻度自身的主/次档透明度相乘）
                opacity: root._edgeFade(yC)

                Rectangle {
                    x: parent.width - (parent.major ? 14 : 7)
                    y: parent.yC - 0.5
                    width: parent.major ? 14 : 7
                    height: 1
                    color: parent.major ? Theme.hudPrimary : Theme.hudMinor
                    opacity: parent.major ? 1.0 : 0.8
                }
                Text {
                    visible: parent.major
                    x: 4
                    y: parent.yC - height / 2
                    text: parent.m
                    font.pixelSize: Theme.fontGaugeTick
                    font.family: Theme.fontFamilyMono
                    color: Theme.hudMinor
                }
            }
        }

        // 中央指针：固定青横线（当前高度位置；固定青是"当前值在此"的
        // 视线锚点，原 Theme.accent 随主题翻转在固定暗盘上割裂）。
        // 三角指针改挂读数框右缘（2026-10-22 参考件：指针属于读数框，
        // 不再挂盘缘——同屏双三角重复）
        Rectangle {
            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
            height: 2
            color: Theme.hudCyan
        }

        // 顶部标签（盘面色盖住顶端流入的刻度，标签恒可辨）
        Rectangle {
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: 14
            color: Theme.hudPanel
            Text {
                anchors.centerIn: parent
                text: "ALT(MSL)"
                font.pixelSize: Theme.fontGaugeTick
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
        }

        // 无效态：不画刻度只画 ALT --（测试锚定文案；不拿 0m 伪装在地面）
        Column {
            anchors.centerIn: parent
            visible: !root.valid
            spacing: Theme.spaceTight
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "ALT"
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "--"
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
        }
    }

    // 中央读数框：盖住中段刻度（主流高度带做法——读数固定、刻度流动）。
    // hudPanel 暗底 + hudPrimary 白字（与竖条/罗盘读数窗同语言）；
    // 升降箭头只在 navigationValid 的 climbRate 显著非零时出现。
    // 2026-10-22 参考件：宽度铺满盘内（留 2px 边），右缘三角指向刻度
    //（窄盘放不下框外三角，收进框内右缘，内容随之中偏左 4px）。
    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - 4; height: 20
        radius: 4
        // 注意：QML color 字面量不支持 rgba() 函数语法（编译期 fatal，
        // "Invalid property assignment"），半透明一律用 Theme 令牌或 #AARRGGBB
        color: Theme.hudPanel
        border.width: 1
        border.color: root.valid ? Theme.hudCyan : Theme.hudBezel

        Row {
            anchors.centerIn: parent
            anchors.horizontalCenterOffset: -4
            spacing: Theme.spaceTight
            Text {
                text: root.valid ? root.altitude.toFixed(1) : "--"
                font.pixelSize: Theme.fontGaugeReadout; font.bold: true; font.family: Theme.fontFamilyMono
                color: root.valid ? Theme.hudPrimary : Theme.hudMinor
            }
            Text {
                visible: root.valid && Math.abs(root.climbRate) > 0.3
                text: root.climbRate > 0 ? "▲" : "▼"
                font.pixelSize: Theme.fontGaugeTick
                color: Theme.hudCyan
            }
        }
        Text {
            anchors { right: parent.right; rightMargin: 2; verticalCenter: parent.verticalCenter }
            text: "▶"
            font.pixelSize: Theme.fontGaugeTick
            font.family: Theme.fontFamilyMono
            color: root.valid ? Theme.hudCyan : Theme.hudMinor
        }
    }
}
