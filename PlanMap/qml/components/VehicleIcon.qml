import QtQuick 2.12
import QtQuick.Shapes 1.12

// 地图飞机图标（2026-10-27 用户参考图定稿：客机剪影——圆润机头 +
// 后掠主翼 + 尾翼，Font Awesome plane 式实心造型）。
//
// 渲染选型（2026-10-27 二次迭代）：Canvas → QtQuick.Shapes。
// Canvas 版实机截图暴露间歇性白板（当前机标记只剩标签、机形空白——
// 离屏纹理的重绘时机与 visible 切换竞态），且切色需 requestPaint
// 管理（2026-10-21"去 Canvas"否决的根因）。Shapes 是 SG 几何节点：
// 路径静态、颜色走属性绑定自动生效（零重绘管理、零纹理、零白板），
// 高 DPI 天然清晰（无光栅化缓冲）。双层结构与 CompassGauge 罗盘
// 箭头同款（该先例已解决 Shapes 部署问题）。
//
// 双层：底层白描边（同色填充+3.2px 描边 = 白底整体外扩 ~1.6px，
// 压任意影像可辨），顶层识别色填充（strokeColor transparent）。
//
// 朝向：机头朝上绘制（0°=正北语义），旋转由外层 Item 的 rotation
// =heading 承担（heading 高频变化零重绘——几何静态只动 transform）。
//
// Accessible 语义由挂载点承载（vehicleMarker / otherVehicleMarker
// 的 Accessible.name），本组件不产生第二个读屏节点。
Item {
    id: icon

    width: 40
    height: 40

    // 识别色剪影 + 白描边（默认值引 Theme 令牌，禁止组件内复制
    // 色值字面量；两处调用点均显式传色，默认值仅为独立可用兜底）
    property color fillColor: Theme.droneColors[0]
    property color strokeColor: Theme.markerWhite

    // 机头朝上的对称剪影（40×40 逻辑网格，机头在顶部中央）。
    // SVG path：M 机头尖 → C 机头右肩弧线 → L 机身/右翼/尾翼 →
    // 左半镜像 → Z 闭合。
    readonly property string _planePath:
        "M 20 3 "
        + "C 22.5 4.5 24 7.5 24 11 "
        + "L 24 15 L 37 25 L 37 28.5 L 23.5 21.5 L 22.5 30 "
        + "L 29 35.5 L 29 38.5 L 20 34.5 "
        + "L 11 38.5 L 11 35.5 L 17.5 30 L 16.5 21.5 "
        + "L 3 28.5 L 3 25 L 16 15 L 16 11 "
        + "C 16 7.5 17.5 4.5 20 3 Z"

    Shape {
        anchors.fill: parent
        antialiasing: true

        ShapePath {                       // 白色描边底（外扩形成白边）
            fillColor: icon.strokeColor
            strokeColor: icon.strokeColor
            strokeWidth: 3.2
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            PathSvg { path: icon._planePath }
        }
        ShapePath {                       // 识别色剪影
            fillColor: icon.fillColor
            strokeColor: "transparent"
            PathSvg { path: icon._planePath }
        }
    }
}
