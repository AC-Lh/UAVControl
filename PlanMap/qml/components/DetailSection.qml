import QtQuick 2.12
import QtQuick.Layouts 1.12

// 详情页分节框：标题 + 边框方卡（2026-10-16 用户要求"方框区分增加对比度"）。
// 六个分节（导航/动力/状态/机队/传感器健康/链路详情）统一收编：原来各节是
// 裸 ColumnLayout 流式排列，节与节之间只有间距没有边界，低对比主题（柔雾）
// 下糊成一片；框化后每节一眼可辨，浏览落点也更明确。
// 消费方式：default 属性直挂内容行（TelemetryRow/Repeater/Canvas 混排均可），
// visible 门控挂实例（GridLayout 跳过不可见项，后续节自动补位）。
// 底色透明 + 细边框：border 令牌对三个主题各自的 surface 都有可辨对比，
// 不引入新的底色层级（企业级简洁，不加灰底重装饰）。
Rectangle {
    id: section

    property string title: ""
    // 标题行右端状态灯（2026-11-10 用户要求：原"中文+EN"的英文缩写退役，
    // 彩色身份点改为红黄绿健康指示灯）。空 = 不显示；颜色由消费方按真实
    // 数据状态传 Theme 令牌（success/warning/danger；无数据用 borderStrong
    // 灰灯——无数据不伪装正常，PRODUCT.md 真实状态优先）。
    property string dotColor: ""
    // 行紧凑模式转发（2026-10-20 详情 5 列）：true 时遍历把 bodyCol 内
    // 所有 TelemetryRow.compact 置 true（caption 字号 + 窄列）。集中转发
    // 而非行内绑定宽度——Layout 层级里读布局输出必触发绑定环（实测）。
    // Repeater 动态创建的行经 onChildrenChanged 补挂。
    property bool compactRows: false
    // 行间分隔细线（2026-10-20 设计图"该框的就要框"）：true 时所有行
    // 底画 hairline，首行除外（线只出现在"行与行之间"）。同一转发机制。
    property bool dividers: false
    // 行均布撑高（设计稿详情高卡：行高随卡高均匀分布，分隔线等距）：
    // true 时给每行 Layout.fillHeight，bodyCol 撑满卡高。仪表行文本卡
    // 固定高不撑（保持 false）。
    property bool stretchRows: false
    // 撑高模式的单行高度上限（2026-11-05 impeccable layout）：
    // fillHeight 无上限时，高度富余会把 7 行摊到 50-70px 行距——数据散成
    // 一片、扫读变慢（density 与内容类型失配）。1080P 基准下实际行高约
    // 24px，本上限不触发；4K/竖向大窗口时封顶，多余空间留在卡片底部。
    property int maxRowHeight: 9999
    onCompactRowsChanged: _applyRowStyles()
    onDividersChanged: _applyRowStyles()
    onStretchRowsChanged: _applyRowStyles()
    onMaxRowHeightChanged: _applyRowStyles()
    // 动态行（Repeater delegate）加进的是 bodyCol.data，不是本组件的
    // children —— 监听根 children 永远不会触发（2026-12-02 审查 S-27）
    Connections {
        target: bodyCol
        onChildrenChanged: section._applyRowStyles()
    }
    Component.onCompleted: _applyRowStyles()
    function _applyRowStyles() {
        // 深度优先按声明序找到"首行"——首行不画线，其余行画线
        var state = { first: true }
        _setRowStyles(bodyCol.children, state)
    }
    // 递归下钻：TelemetryRow 可能嵌在 delegate 容器（ColumnLayout）里
    // 一层，直接 children 遍历够不到
    function _setRowStyles(kids, state) {
        for (var i = 0; i < kids.length; ++i) {
            var item = kids[i]
            if (item.hasOwnProperty("compact")) {
                item.compact = section.compactRows
                item.divider = section.dividers && !state.first
                state.first = false
                item.Layout.fillHeight = section.stretchRows
                item.Layout.maximumHeight = section.stretchRows
                                             ? section.maxRowHeight : -1
                // 行高下限**不在这里设**（2026-11-18 二次修复）：此处的
                // 命令式赋值执行时 item.implicitHeight 尚为 0（Text 未完成
                // 布局），写下限 = 0 等于没设，还会打断 TelemetryRow 内
                // 声明的 Layout.minimumHeight 绑定（首修无效的根因）。
                // 下限由 TelemetryRow.qml 的声明式绑定 `Layout.minimumHeight:
                // implicitHeight` 负责；Repeater 生产的非 TelemetryRow 行
                // 由消费方在 delegate 上自行声明同款绑定。
                continue
            }
            var sub = item.children
            if (sub && sub.length > 0)
                _setRowStyles(sub, state)
        }
    }
    // 内容承载列：实例子项（含 Repeater 等非可视对象）全部进这里
    default property alias content: bodyCol.data

    Layout.fillWidth: true
    // 非撑高模式贴顶（仪表行文本卡固定高）；stretchRows（详情高卡）交给
    // Layout.fillHeight 消费方决定实际高
    Layout.alignment: stretchRows ? 0 : Qt.AlignTop
    color: "transparent"
    border.color: Theme.border
    border.width: 1
    radius: Theme.radiusCard
    implicitWidth: 200
    // 高度 = 内容列首选高 + 上下内边距（frame.implicitHeight 不含锚定 margins）
    implicitHeight: frame.implicitHeight + Theme.spaceMD * 2
    // 大字档 + 大屏档下文本行放大，仪表簇消费方用显式 preferredHeight 钳制
    // 卡高（恒 = gaugeSize），内容超出卡框时裁底——不裁会把溢出文字画到
    // 卡外盖住相邻仪表（行序按重要性排布，完整数据详情页兜底）
    clip: true

    ColumnLayout {
        id: frame
        anchors.fill: parent
        // 卡内边距 12→8（2026-11-18 截图审查）：三列档卡宽 171，12px
        // 边距后内容仅 147，4 位小数经纬度（"39.9042" 55px）差 1px 被
        // elide 成 "39.90…"。收到 8 后内容 155，值列 63px 完整；同时
        // 给 9 行内容多留 8px 竖向余量。
        anchors.margins: Theme.spaceSM
        spacing: Theme.spaceSM

        // 标题行：中文名 + 右端状态灯（同排 RowLayout，不可见项自动跳位；
        // 禁止条件 margin/互相锚定）。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM

            Text {
                text: section.title
                font.pixelSize: Theme.fontHeading
                font.bold: true
                color: Theme.textSecondary
                Layout.fillWidth: true
            }
            // 状态灯（同锚点多元素收进 RowLayout，不可见自动跳位）：
            // 10px 圆灯比原 7px 身份点大一档，红黄绿一眼可判
            Rectangle {
                visible: section.dotColor !== ""
                Layout.alignment: Qt.AlignVCenter
                width: 10; height: 10; radius: 5
                color: section.dotColor
            }
        }
        ColumnLayout {
            id: bodyCol
            Layout.fillWidth: true
            Layout.fillHeight: section.stretchRows
            // 行距 0（2026-11-18 截图审查修复）：三列卡高 232 时
            // 9 行 × (行高 17 + spacing 4) 加标题超出卡底，末行
            // 「RC 接收机」被裁；divider 细线已承担行分隔，spacing 归零。
            spacing: 0
        }
    }
}
