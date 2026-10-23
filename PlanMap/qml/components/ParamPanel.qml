import QtQuick 2.12
import QtQuick.Layouts 1.12
import QtQuick.Controls 2.12

// 飞控参数面板（2026-10-23 自 main.qml 详情区"参数"页签迁入系统设置页，
// 用户要求：飞控所有参数的管理归"系统设置"）。UI 与交互原样迁移：
//   · 读取全部参数（bulkState 驱动按钮文案）/ 名称过滤（大小写不敏感）/
//     行内编辑 + 写入（canControl 门禁）；
//   · paramList() 是 Q_INVOKABLE，不能直接当绑定源：面板持一份
//     paramModel，stateChanged / 过滤词变化时命令式刷新；
//   · 单条写入触发的模型刷新保存并恢复 ListView 浏览位置（不打断浏览）；
//   · SITL 门禁收在 C++ canControl 内（未启用时全部按钮禁用），真机受
//     同一门禁保护——迁移不改变任何门禁语义。
// 尺寸自持：设置页宿主没有 uiScale/touchMode 体系，统一按 Theme.screenScale
// 推导（与设置页其他内容一致）；touchMode 可由宿主注入加大命中区。
ColumnLayout {
    id: root

    // 触摸模式：宿主注入（大屏/触摸设备行内控件加大到 44 命中档）
    property bool touchMode: false

    readonly property int _btnHeight: Math.round(44 * Theme.screenScale)
    readonly property int _szSmall: touchMode ? 44
                                              : Math.round(22 * Theme.screenScale)
    readonly property int _gap: Math.round(10 * Theme.screenScale)

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: _gap

    property var paramModel: []
    function refreshParams() {
        // model 整体替换会把 ListView 拉回顶部：
        // 单条写入触发的刷新不能打断用户浏览，
        // 保存并恢复浏览位置（首次无内容时是 0，无副作用）
        const savedY = paramListView.contentY
        const savedIndex = paramListView.currentIndex
        paramModel = parameterControl.paramList(
            paramFilterField.text)
        paramListView.currentIndex = savedIndex
        paramListView.contentY = savedY
    }
    // MAV_PARAM_TYPE 数字 → 短标签（列表里只认这几种）
    function paramNameTypeLabel(type) {
        switch (type) {
            case 1: return "UINT8"
            case 2: return "INT8"
            case 3: return "UINT16"
            case 4: return "INT16"
            case 5: return "UINT32"
            case 6: return "INT32"
            case 9: return "REAL32"
            default: return "T" + type
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: paramHeaderCol.implicitHeight + 16
        radius: Theme.radiusCard
        color: Theme.surfaceRaised
        border.width: 1
        border.color: parameterControl.canControl
                     ? Theme.surfacePressed : Theme.border

        ColumnLayout {
            id: paramHeaderCol
            anchors { left: parent.left; right: parent.right; top: parent.top }
            anchors.margins: Theme.spaceSM
            spacing: Theme.spacePill

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "飞控参数"
                    font.pixelSize: Theme.fontEmphasis; font.bold: true
                    color: Theme.textSecondary
                    Layout.fillWidth: true
                }
                Text {
                    text: parameterControl.paramCount > 0
                          ? "已缓存 " + parameterControl.paramCount + " 项"
                          : ""
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacePill
                ActionButton {
                    // bulkState: 0 Idle / 1 Reading / 2 Ok / 3 Fail
                    text: parameterControl.bulkState === 1
                          ? "读取中 " + parameterControl.progressReceived + " 项…"
                          : "读取全部参数"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontEmphasis
                    Layout.fillWidth: true
                    enabled: parameterControl.canControl
                    onClicked: parameterControl.requestAll()
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "过滤"; font.pixelSize: Theme.fontBody; color: Theme.textSecondary }
                // ThemeField：统一表单词汇（含悬停边框态）
                ThemeField {
                    id: paramFilterField
                    Layout.fillWidth: true
                    placeholderText: "按名称过滤（大小写不敏感）"
                    onTextChanged: root.refreshParams()
                }
            }

            // 状态行：传输中 / 完成文案（失败红字）
            Text {
                visible: parameterControl.bulkState !== 0
                         || parameterControl.singleState !== 0
                text: parameterControl.statusText
                font.pixelSize: Theme.fontLabel
                color: (parameterControl.bulkState === 3
                        || parameterControl.singleState === 3)
                       ? Theme.danger : Theme.textSecondary
                Layout.fillWidth: true
                elide: Text.ElideRight
            }
        }
    }

    // 参数表：行内编辑 + 写入（ListView 自滚动）
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: Theme.radiusCard
        color: Theme.surface
        border.color: Theme.border; border.width: 1

        ListView {
            id: paramListView
            anchors.fill: parent; anchors.margins: Theme.spaceSM
            clip: true
            model: root.paramModel
            boundsBehavior: Flickable.StopAtBounds
            spacing: Theme.spaceTight
            ScrollBar.vertical: ScrollBar { }

            Text {
                anchors.centerIn: parent
                // 空态判定用 paramModel（refreshParams 同步刷新）
                // 而非 paramCount：bulk 完成瞬间 paramCount 先变、
                // 模型后到，用 count 判定会闪一帧"无匹配项"（实测）。
                // 且"无匹配项"只在确有过滤词时显示——
                // 读取完成的瞬时空模型不再误导。
                visible: root.paramModel.length === 0
                         && (parameterControl.paramCount === 0
                             || paramFilterField.text !== "")
                text: parameterControl.paramCount === 0
                      ? "尚未读取参数（点击“读取全部参数”）"
                      : "无匹配项"
                color: Theme.textSecondary; font.pixelSize: Theme.fontBody
            }

            delegate: RowLayout {
                width: paramListView.width
                spacing: Theme.spacePill

                Text {
                    text: modelData.name
                    font.pixelSize: Theme.fontLabel
                    color: Theme.textPrimary
                    Layout.preferredWidth: paramListView.width * 0.38
                    elide: Text.ElideMiddle
                }
                Text {
                    text: root.paramNameTypeLabel(modelData.type)
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                }
                // ThemeField：统一表单词汇；行内编辑高度
                // 用小尺寸档（密集列表行不用默认 28×screenScale）
                ThemeField {
                    id: paramValueField
                    Layout.fillWidth: true
                    implicitHeight: root.touchMode ? 44 : root._szSmall
                    text: modelData.value
                    horizontalAlignment: Text.AlignRight
                }
                ActionButton {
                    text: "写入"
                    implicitHeight: root.touchMode ? 44 : root._szSmall
                    // 2 汉字 + 16px 内边距：宽度复用按钮高数值，不截字
                    implicitWidth: root._btnHeight
                    font.pixelSize: Theme.fontCaption
                    enabled: parameterControl.canControl
                    onClicked: parameterControl.setParam(
                        modelData.name,
                        parseFloat(paramValueField.text))
                }
            }
        }
    }

    Component.onCompleted: refreshParams()
    Connections {
        target: parameterControl
        // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
        onStateChanged: root.refreshParams()
    }
}
