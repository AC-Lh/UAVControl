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
    // "仅显示已修改"（2026-11-06）：只列与最近一次读取全部时的基线不同的
    // 参数；基线来自 C++（paramList 的 modified 角色），切机后自动清空。
    property bool modifiedOnly: false
    // 参数备份文件列表（恢复对话框数据源；Q_INVOKABLE，打开时手动刷新）
    property var paramFileModel: []
    function refreshParamFiles() {
        paramFileModel = parameterControl.listParamFiles()
    }
    function refreshParams() {
        // model 整体替换会把 ListView 拉回顶部：
        // 单条写入触发的刷新不能打断用户浏览，
        // 保存并恢复浏览位置（首次无内容时是 0，无副作用）
        const savedY = paramListView.contentY
        const savedIndex = paramListView.currentIndex
        var list = parameterControl.paramList(paramFilterField.text)
        if (modifiedOnly) {
            var filtered = []
            for (var i = 0; i < list.length; ++i) {
                if (list[i].modified === true)
                    filtered.push(list[i])
            }
            list = filtered
        }
        paramModel = list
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

            // 参数备份/恢复（2026-11-06）：导出仅需本地缓存（离线可用）；
            // 恢复走逐条 PARAM_SET + 回读确认，受同一 canControl 门禁
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacePill
                ActionButton {
                    text: "导出到文件"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontEmphasis
                    Layout.fillWidth: true
                    enabled: parameterControl.paramCount > 0
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    onClicked: exportDialog.open()
                }
                ActionButton {
                    text: "从文件恢复"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontEmphasis
                    Layout.fillWidth: true
                    enabled: parameterControl.canControl
                              && parameterControl.paramCount > 0
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    onClicked: {
                        root.refreshParamFiles()
                        restoreDialog.open()
                    }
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
                ThemeCheckBox {
                    text: "仅显示已修改"
                    checked: root.modifiedOnly
                    onToggled: {
                        root.modifiedOnly = checked
                        root.refreshParams()
                    }
                }
            }

            // 状态行：传输中 / 完成文案（失败红字）
            Text {
                visible: parameterControl.bulkState !== 0
                         || parameterControl.singleState !== 0
                         || parameterControl.restoreState !== 0
                text: parameterControl.statusText
                font.pixelSize: Theme.fontLabel
                color: (parameterControl.bulkState === 3
                        || parameterControl.singleState === 3
                        || parameterControl.restoreState === 3)
                       ? Theme.danger : Theme.textSecondary
                Layout.fillWidth: true
                elide: Text.ElideRight
            }
        }
    }

    // ---- 导出对话框：只填文件名，文件落在 params 目录（与任务同惯例）----
    Dialog {
        id: exportDialog
        anchors.centerIn: parent
        modal: true
        width: Math.round(420 * Theme.screenScale)
        // 显式高度：Dialog 自适应高度会与 contentItem 的 wrap 文本
        // 构成 implicitHeight 绑定环（探针实测加载即报），固定高度规避
        height: Math.round(228 * Theme.screenScale)
        padding: Theme.spaceMD
        enter: PopupEnterTransition { }
        exit: PopupExitTransition { }
        background: Rectangle {
            color: Theme.surfaceRaised
            radius: Theme.radiusCard
            border.width: 1
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            spacing: Theme.spaceSM
            Text {
                text: "导出参数备份"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                text: "保存为文本文件（每行 NAME,VALUE），目录："
                      + parameterControl.paramsRoot()
                font.pixelSize: Theme.fontLabel
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            ThemeField {
                id: exportNameField
                Layout.fillWidth: true
                placeholderText: "备份名称（如 机型-日期）"
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "取消"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    onClicked: exportDialog.close()
                }
                ActionButton {
                    text: "导出"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                    baseColor: Theme.accentDeep
                    pressedColor: Theme.accent
                    onClicked: {
                        if (parameterControl.exportParams(exportNameField.text))
                            exportDialog.close()
                    }
                }
            }
        }
        onOpened: exportNameField.text = ""
    }

    // ---- 恢复对话框：选文件 → 逐条写入（失败即停，文案含进度）----
    Dialog {
        id: restoreDialog
        anchors.centerIn: parent
        modal: true
        width: Math.round(480 * Theme.screenScale)
        height: Math.round(420 * Theme.screenScale)
        padding: Theme.spaceMD
        enter: PopupEnterTransition { }
        exit: PopupExitTransition { }
        background: Rectangle {
            color: Theme.surfaceRaised
            radius: Theme.radiusCard
            border.width: 1
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            spacing: Theme.spaceSM
            Text {
                text: "从文件恢复参数"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                text: "逐条写入飞控并等待回读确认；与飞控现值一致或不在参数表中的行会跳过。"
                      + "中途失败会立即停下并显示已写入数量。"
                font.pixelSize: Theme.fontLabel
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            Text {
                visible: root.paramFileModel.length === 0
                text: "params 目录下暂无 .param 备份文件"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
                Layout.fillWidth: true
            }
            // 文件列表自滚动（备份多时不撑高对话框）
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                model: root.paramFileModel
                boundsBehavior: Flickable.StopAtBounds
                spacing: Theme.spacePill
                ScrollBar.vertical: ScrollBar { }

                delegate: RowLayout {
                    width: ListView.view.width
                    spacing: Theme.spaceSM
                    Text {
                        text: modelData.name
                        font.pixelSize: Theme.fontLabel
                        font.family: Theme.fontFamilyMono
                        color: Theme.textPrimary
                        elide: Text.ElideMiddle
                        Layout.fillWidth: true
                    }
                    Text {
                        text: modelData.sizeText + " · " + modelData.modifiedText
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                    }
                    ActionButton {
                        text: "恢复"
                        implicitHeight: root._szSmall
                        font.pixelSize: Theme.fontCaption
                        Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                        baseColor: Theme.cautionDeep
                        pressedColor: Theme.cautionDeepPressed
                        onClicked: {
                            parameterControl.startRestore(modelData.name)
                            restoreDialog.close()
                        }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "关闭"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    onClicked: restoreDialog.close()
                }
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
