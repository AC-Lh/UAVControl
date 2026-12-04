import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 一行遥测读数：标签 / 数值 / 单位。
// 抽出成组件是因为详情页有 20 多行同样的三列结构，内联会重复上百行。
// 2026-10-20 设计图"该框的就要框"：外层从 RowLayout 改为 Item + 内层
// RowLayout——RowLayout 的所有可视子项都被布局接管，无法放不参与布局
// 的分隔线；外层 Item 承载 divider 底线，内层三列结构原样保留。
// 消费方无感知：Layout.fillWidth 等附加属性挂在外层 Item 上照常生效，
// implicitWidth/Height 透传自内层布局。
Item {
    id: row

    property string label: ""
    // 紧凑档短标签（2026-11-18 截图审查修复）：三列并排时卡内宽约
    // 147，双语标签（"纬度 LAT"）在 dataTextScale 1.15 下 4 汉字就
    // 到 55px，52px 列宽被 elide 成"纬度 L…"。短标签在 compact 档
    // 顶替 label，宽卡仍显示完整双语。空 = 不启用。
    property string labelCompact: ""
    readonly property string _effLabelText: (compact && labelCompact !== "")
                                            ? labelCompact : label
    property string value: "—"
    property string unit: ""
    // 空态隐藏（2026-10-21 改进）：true 时 value 为 "—" 整行不渲染，
    // 减少无 MAVLink 源时的视觉噪音。默认 false 保持向后兼容。
    property bool hideEmpty: false
    property int labelWidth: 88
    // 单位列宽可调（2026-10-19 顶部卡/仪表文本卡/详情 5 列等窄行复用：
    // 默认 40 的固定单位列在窄行里吃掉值空间）；unit 为空时整列零宽，
    // 值文本自带单位（"124.5 m"）的行不再留白
    property int unitWidth: 40
    // 悬停解释（impeccable critique 帮助项）：HDOP/EKF 等黑话缩写的
    // 内联教学，默认空 = 不显示，对既有 20+ 行消费零侵入
    property string hint: ""

    // 行底分隔细线（设计稿详情卡/WIND 卡行间横线）。由宿主 DetailSection
    // 的 dividers 统一转发（首行无线），不要在行内自行绑定宽度。
    property bool divider: false

    // 紧凑模式（2026-10-20 详情 5 列）：caption 档字号 + 窄标签/单位列，
    // 五列并排每列 ~145px 时 body 档双语标签放不下。由宿主 DetailSection
    // 的 compactRows 转发（遍历设置），**不要**在行内绑定自身/父级宽度——
    // Layout 层级里读布局输出（width/parent.width）必触发 QML 绑定环
    // 检测（实测告警），宽度→字号→implicitWidth→宽度的回流链无法静态
    // 断开，只能由外部显式驱动。
    property bool compact: false
    // 紧凑档列宽（2026-11-18 二次修复）：三列并排时每卡内容宽约 151px，
    // 原 label 60 + unit 28 + 间距 12 = 100 只剩 51 给值，8 字符经纬度
    //（~56px）被 elide 成"纬度 ..."。收 label 52 / unit 24 后值列 ~63px，
    // 8 字符读数完整；中文长标签（自检上报状态）仍会截尾，但值永远优先。
    // 紧凑档列宽（2026-11-18 三次修复）：label 52→64——dataTextScale
    // 1.15 下 4 汉字约 55px，52 会把"主陀螺仪""加速度计"截成省略号。
    // 64 配合短标签（labelCompact）保证三列卡内标签可读；值列剩
    // ~59px，经纬度精度同步降到 4 位小数（main.qml 侧）。
    readonly property int _effLabelWidth: compact ? 58 : labelWidth
    // 紧凑档单位列 16（2026-11-18 三次修复）：三列卡内值列只剩 ~55px，
    // "39.9042" 7 字符在 13.8px 等宽下需 56px，差 1px 被 elide。
    // 单位列多为单字符符号（°），24→16 后值列回 63px，8 字符读数完整；
    // 双字符单位（m/s）仍可容纳（2×8=16）。
    readonly property int _effUnitWidth: compact ? 16 : unitWidth

    // 迷你量级条（2026-10-21 typeset 可视化）：0~1 填充比，<0 不显示
    //（默认纯文字行零侵入）。条横跨行底、紧贴分隔线上方，量程由调用方
    // 换算钳制；详情页"电压负荷/电流/RSSI"等量纲行余光可读
    property real barFrac: -1
    readonly property real _barClamped: Math.max(0, Math.min(1, barFrac))

    // 空态隐藏：value 为 "—" 且 hideEmpty=true 时整行不可见，
    // GridLayout/ColumnLayout 自动跳过不可见项，不占空间
    visible: !hideEmpty || value !== "—"
    implicitWidth: layout.implicitWidth
    implicitHeight: layout.implicitHeight + (divider ? 1 : 0) + (barFrac >= 0 ? 4 : 0)
    // 行高下限 = 固有高（2026-11-18 layout 修复，声明式绑定）：
    // 宿主 DetailSection 的 stretchRows 会给行挂 Layout.fillHeight，
    // 视口矮于内容固有高时 Layouts 会把行压到 ~1px，三列 Text 全部
    // 叠印在卡顶（真启动截图实证）。这里用**声明式绑定**而不是在
    // DetailSection 里命令式赋值——命令式赋值执行时 implicitHeight
    // 尚为 0（Text 未完成布局），等于没设且打断绑定（本轮首修失败
    // 的原因）。绑定随 implicitHeight 变化持续生效，效果为溢出裁底：
    // 可见行可读、不重叠（宁可裁不可叠）。
    Layout.minimumHeight: implicitHeight

    RowLayout {
        id: layout
        anchors {
            left: parent.left; right: parent.right; top: parent.top
            bottom: parent.bottom; bottomMargin: row.divider ? 1 : 0
        }
        spacing: Theme.spacePill

        // 颜色走 Theme 令牌（对比度对深色 surface #1C1F22 计，WCAG）：
        //   数值 textPrimary → 15.0   标签/单位 textSecondary → 5.4
        // 原先单位用过的 #5c6b7a 只有 2.80，连大字标准的 3.0 都不到 —— 野外可读性不合格。
        // 注意在暗色底上"更暗的灰"很快就会跌破阈值，所以次要信息不能一味调暗。
        // （G-color 2026-10-17：底色换 #1C1F22 后 textSecondary 5.7→5.4，仍达标。）
        // 字号走排版令牌（P-typeset）：大字档/4K 随 Theme 双输入缩放。
        Text {
            text: row._effLabelText
            font.pixelSize: row.compact ? Theme.fontCaption : Theme.fontBody
            color: Theme.textSecondary
            Layout.preferredWidth: row._effLabelWidth
            elide: Text.ElideRight

            HoverHandler { id: labelHover }
            ToolTip.visible: row.hint !== "" && labelHover.hovered
            ToolTip.delay: 400
            ToolTip.text: row.hint
        }
        Text {
            text: row.value
            font.pixelSize: row.compact ? Theme.fontCaption : Theme.fontBody
            color: Theme.textPrimary
            font.family: Theme.fontFamilyMono
            Layout.fillWidth: true
            elide: Text.ElideRight
        }
        Text {
            text: row.unit
            font.pixelSize: row.compact ? Theme.fontCaption : Theme.fontLabel
            color: Theme.textSecondary
            Layout.preferredWidth: row.unit !== "" ? row._effUnitWidth : 0
        }
    }

    // 迷你量级条（barFrac >= 0 时显示；120ms 平滑，accent 低饱和档）
    Rectangle {
        anchors {
            left: parent.left; right: parent.right
            bottom: parent.bottom; bottomMargin: row.divider ? 1 : 0
        }
        visible: row.barFrac >= 0
        height: 2
        radius: 1
        color: Theme.border
        opacity: 0.6

        Rectangle {
            anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
            width: Math.max(2, parent.width * row._barClamped)
            radius: 1
            color: Theme.accent
            Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
        }
    }

    // 分隔细线（行与行之间；Theme.border 对三主题各自 surface 均可辨）
    Rectangle {
        anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
        height: 1
        color: Theme.border
        visible: row.divider
    }
}
