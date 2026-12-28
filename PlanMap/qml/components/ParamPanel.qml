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
    // 列宽基准：表头与行内共用一组，保证两处列线对齐。
    // 参数名列/值列用"fillWidth + 固定基数"（剩余空间均分）而非百分比——
    // 百分比要引用父 RowLayout 的 width，而父宽由子项 preferredWidth 总和
    // 决定，会形成 preferredWidth 绑定环（真启动实测报 Binding loop）
    readonly property int _colNameBase: Math.round(130 * Theme.screenScale)
    readonly property int _colTypeWidth: Math.round(56 * Theme.screenScale)
    // 值列定宽（2026-11-27 用户反馈"参数数字被遮盖"）：原先值列是
    // "fillWidth 吃余量"的弹性列——宽窗口下数字被推到最右、紧贴输入框
    // 边框与「写入」按钮，观感像被盖住；窄窗口下又被压到低于可读宽度。
    // 改为定宽 200（下限 150）：数字始终与右缘留出呼吸位，余量全部让给
    // 名称列（长参数名 elide）。
    readonly property int _colValueWidth: Math.round(200 * Theme.screenScale)
    readonly property int _colValueMinWidth: Math.round(150 * Theme.screenScale)
    // 名称列增长上限（2026-11-27 排版）：超宽窗口下名称列不再无限吃掉
    // 余量把类型/值/写入推到极右——封顶后多余宽度留在行尾，四列成组靠左。
    readonly property int _colNameMax: Math.round(520 * Theme.screenScale)

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: _gap

    property var paramModel: []
    // "仅显示已修改"（2026-11-06）：只列与最近一次读取全部时的基线不同的
    // 参数；基线来自 C++（paramList 的 modified 角色），切机后自动清空。
    property bool modifiedOnly: false
    // ---- UX-ER-04：写入前软校验 + 批量回执 ----
    // 飞控是参数范围的唯一权威（PARAM_VALUE 不带 min/max），这里只做两层
    // 提示，一律不阻断写入：
    //   ① 类型取值域：MAV_PARAM_TYPE 是事实（UINT8 写不进 300）；
    //   ② 名称规则区间：电压/电流/角度/百分比四类常见参数的保守区间。
    // 越界行输入框边框转警示色，卡片顶部一行说明原因；最终仍由飞控裁决。
    property string paramRangeHint: ""
    // 最近写入/恢复回执（最新在上，最多 3 条）：state 0=等待确认 1=成功 2=失败
    property var paramWriteReceipts: []
    property bool writeAwaiting: false
    property bool restoreAwaiting: false
    property int writeReceiptRev: 0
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

    // 参数值显示格式化（2026-11-27 用户反馈"数字在格子内显示不全"）：
    // 值经 float32 通道，完整 double 尾数（如 0.13500000536441803）在窄列
    // 里会把首尾挤出框外。这里保留最多 9 位有效数字（覆盖 float32 全部
    // 有效位）并去掉尾零：读数完整可辨，又不会撑破格子；悬停可看原始值。
    function paramValueText(value) {
        var n = Number(value)
        if (!isFinite(n))
            return String(value)
        var s = n.toPrecision(9)
        if (s.indexOf("e") < 0 && s.indexOf(".") >= 0) {
            s = s.replace(/0+$/, "")
            s = s.replace(/\.$/, "")
        }
        return s
    }

    // ---- 软校验规则（UX-ER-04）----
    // 类型取值域：MAV_PARAM_TYPE 的整数域是协议事实。
    function paramTypeDomain(type) {
        switch (type) {
        case 1: return { min: 0, max: 255, label: "UINT8" }
        case 2: return { min: -128, max: 127, label: "INT8" }
        case 3: return { min: 0, max: 65535, label: "UINT16" }
        case 4: return { min: -32768, max: 32767, label: "INT16" }
        case 5: return { min: 0, max: 4294967295, label: "UINT32" }
        case 6: return { min: -2147483648, max: 2147483647, label: "INT32" }
        default: return null
        }
    }
    // 名称规则区间：只覆盖四类高频安全参数，取保守上限（12S 电池 50.4 V
    // 留余量到 60；大电流机型 200 A）。规则宁宽勿窄——误报比漏报更伤信任。
    function paramNameDomain(name) {
        var n = String(name === undefined ? "" : name).toUpperCase()
        if (n.indexOf("VOLT") >= 0)
            return { min: 0, max: 60, unit: "V", label: "电压类" }
        if (n.indexOf("CURR") >= 0 || n.indexOf("AMPS") >= 0)
            return { min: 0, max: 200, unit: "A", label: "电流类" }
        if (n.indexOf("ANGLE") >= 0)
            return { min: -180, max: 180, unit: "°", label: "角度类" }
        if (n.indexOf("PCT") >= 0 || n.indexOf("PERCENT") >= 0)
            return { min: 0, max: 100, unit: "%", label: "百分比类" }
        return null
    }
    // 返回空串 = 无提示；否则为一行可读原因（写入不阻断）
    function paramRangeIssue(name, valueText, type) {
        var raw = String(valueText === undefined ? "" : valueText).trim()
        if (raw === "")
            return ""
        var n = Number(raw)
        if (!isFinite(n))
            return name + "：" + raw + " 不是数字"
        var td = paramTypeDomain(type)
        if (td && (n < td.min || n > td.max))
            return name + "：" + paramValueText(n) + " 超出 " + td.label
                   + " 取值域 " + td.min + "–" + td.max
        var nd = paramNameDomain(name)
        if (nd && (n < nd.min || n > nd.max))
            return name + "：" + paramValueText(n) + " 疑似超出" + nd.label
                   + "常见范围 " + nd.min + "–" + nd.max + " " + nd.unit
                   + "（飞控仍会校验）"
        return ""
    }
    function paramOutOfRange(name, valueText, type) {
        return paramRangeIssue(name, valueText, type) !== ""
    }
    // 回执：用户显式点「写入」/「恢复」时记一条，结果随 singleState/
    // restoreState 回来后就地更新（批量恢复的 x/共 y 由 C++ 进度给出）。
    function pushReceipt(label) {
        var list = paramWriteReceipts.slice(0, 2)
        list.unshift({ label: label, state: 0, result: "等待飞控确认…",
                       at: Qt.formatTime(new Date(), "hh:mm:ss") })
        paramWriteReceipts = list
        writeReceiptRev++
    }
    function updateTopReceipt(state, result) {
        if (paramWriteReceipts.length === 0)
            return
        var list = paramWriteReceipts.slice()
        if (list[0].state !== 0)
            return
        list[0] = { label: list[0].label, state: state, result: result,
                    at: list[0].at }
        paramWriteReceipts = list
        writeReceiptRev++
    }
    function noteParamWrite(name, value) {
        pushReceipt(name + " = " + paramValueText(value))
        writeAwaiting = true
    }
    function noteRestore(fileName) {
        pushReceipt("恢复 " + fileName)
        restoreAwaiting = true
    }
    function syncWriteReceipt() {
        // 读请求也会推进 singleState：只有"点了写入"后的结果才进回执
        if (!writeAwaiting)
            return
        var st = parameterControl.singleState
        if (st !== 2 && st !== 3)
            return
        updateTopReceipt(st === 2 ? 1 : 2, st === 2 ? "已写入并回读确认" : "失败/超时")
        writeAwaiting = false
    }
    function syncRestoreReceipt() {
        if (!restoreAwaiting)
            return
        var st = parameterControl.restoreState
        if (st !== 2 && st !== 3)
            return
        var done = parameterControl.restoreDone
        var total = parameterControl.restoreTotal
        var progress = total > 0 ? "（已写入 " + done + "/共 " + total + "）" : ""
        updateTopReceipt(st === 2 ? 1 : 2,
                         (st === 2 ? "恢复完成" : "恢复中止") + progress)
        restoreAwaiting = false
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

            // ---- 标题 + 缓存计数 ----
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

            // ---- 主操作：读取（本页最高频动作，显式主色）----
            ActionButton {
                font.bold: false
                // bulkState: 0 Idle / 1 Reading / 2 Ok / 3 Fail
                text: parameterControl.bulkState === 1
                      ? "读取中 " + parameterControl.progressReceived + " 项…"
                      : "读取全部参数"
                implicitHeight: root._btnHeight
                font.pixelSize: Theme.fontBody
                Layout.preferredWidth: Math.round(150 * Theme.screenScale)
                enabled: parameterControl.canControl
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                onClicked: parameterControl.requestAll()
            }

            // ---- 状态行：紧邻动作（结果与动作同组，不再隔着两行）----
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

            // ---- UX-ER-04 软校验提示行：越界不阻断，只说明原因 ----
            Text {
                visible: root.paramRangeHint !== ""
                text: root.paramRangeHint
                font.pixelSize: Theme.fontCaption
                color: Theme.warning
                Layout.fillWidth: true
                elide: Text.ElideRight
            }

            // ---- UX-ER-04 批量回执：最近 3 条写入/恢复的结果 ----
            ColumnLayout {
                visible: root.paramWriteReceipts.length > 0
                Layout.fillWidth: true
                spacing: 2
                Text {
                    text: "最近写入"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                }
                Repeater {
                    model: root.paramWriteReceipts
                    delegate: Text {
                        Layout.fillWidth: true
                        text: "· " + modelData.at + "  " + modelData.label
                              + " — " + modelData.result
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: modelData.state === 1 ? Theme.success
                             : modelData.state === 2 ? Theme.danger
                             : Theme.textSecondary
                        elide: Text.ElideRight
                    }
                }
            }

            // ---- 浏览：过滤 + 仅显示已修改（紧邻参数表）----
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "过滤"; font.pixelSize: Theme.fontBody; color: Theme.textSecondary }
                // ThemeField：统一表单词汇（含悬停边框态）
                ThemeField {
                    id: paramFilterField
                    Layout.fillWidth: true
                    Layout.maximumWidth: Math.round(420 * Theme.screenScale)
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
                Item { Layout.fillWidth: true }
            }

            // ---- 数据管理：低频且含写飞控的危险动作，细线分出独立组 ----
            Rectangle {
                Layout.fillWidth: true
                Layout.topMargin: Theme.spaceXS
                height: 1
                color: Theme.border
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    font.bold: false
                    text: "导出到文件"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                    enabled: parameterControl.paramCount > 0
                    baseColor: Theme.surfaceRaised
                    pressedColor: Theme.surfacePressed
                    Accessible.name: "把当前参数缓存导出为文本备份（不写飞控）"
                    onClicked: exportDialog.open()
                }
                ActionButton {
                    font.bold: false
                    text: "从文件恢复"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                    enabled: parameterControl.canControl
                              && parameterControl.paramCount > 0
                    baseColor: Theme.surfaceRaised
                    pressedColor: Theme.surfacePressed
                    Accessible.name: "从备份文件恢复参数到飞控，会逐条写入并回读确认"
                    onClicked: {
                        root.refreshParamFiles()
                        restoreDialog.open()
                    }
                }
                Item { Layout.fillWidth: true }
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
                text: "文本导出目录（每行 NAME,VALUE）："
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
                    font.bold: false
                    text: "取消"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                    baseColor: Theme.surfaceRaised
                    pressedColor: Theme.surfacePressed
                    onClicked: exportDialog.close()
                }
                ActionButton {
                    font.bold: false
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
                text: "仅写入修改项并等待回读确认，失败即停。"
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
                        font.bold: false
                        text: "恢复"
                        implicitHeight: root._szSmall
                        font.pixelSize: Theme.fontCaption
                        Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                        baseColor: Theme.cautionDeep
                        pressedColor: Theme.cautionDeepPressed
                        onClicked: {
                            root.noteRestore(modelData.name)
                            if (!parameterControl.startRestore(modelData.name))
                                root.updateTopReceipt(2, "未开始（门禁/文件不可用）")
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
                    font.bold: false
                    text: "关闭"
                    implicitHeight: root._btnHeight
                    font.pixelSize: Theme.fontBody
                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                    baseColor: Theme.surfaceRaised
                    pressedColor: Theme.surfacePressed
                    onClicked: restoreDialog.close()
                }
            }
        }
    }

    // 参数表：表头 + 行内编辑 + 写入（ListView 自滚动）
    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: Theme.radiusCard
        color: Theme.surface
        border.color: Theme.border; border.width: 1

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Theme.spaceSM
            spacing: Theme.spaceTight

            // 表头：与行内列宽一一对齐（名称/类型/值/操作共用同组基准）。
            // 原先无表头，类型列宽度随文字浮动，三列在长列表里参差。
            RowLayout {
                id: paramHeaderRow
                Layout.fillWidth: true
                spacing: Theme.spacePill
                Text {
                    text: "参数名"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    Layout.fillWidth: true
                    Layout.preferredWidth: root._colNameBase
                    Layout.maximumWidth: root._colNameMax
                    // 窄窗可与行内名称列同步收缩（否则表头/行按各自文字宽
                    // 收缩，列线错位）
                    Layout.minimumWidth: 0
                    elide: Text.ElideRight
                }
                Text {
                    text: "类型"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    Layout.preferredWidth: root._colTypeWidth
                    Layout.minimumWidth: root._colTypeWidth
                }
                Text {
                    text: "值"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    Layout.preferredWidth: root._colValueWidth
                    Layout.maximumWidth: root._colValueWidth
                    Layout.minimumWidth: root._colValueMinWidth
                }
                Item { Layout.preferredWidth: root._btnHeight }
                // 行尾余量（名称列封顶后多余宽度留在这里，四列靠左成组）
                Item { Layout.fillWidth: true }
            }
            Rectangle { Layout.fillWidth: true; height: 1; color: Theme.border }

            ListView {
                id: paramListView
                Layout.fillWidth: true
                Layout.fillHeight: true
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
                          ? "尚未读取参数（连接飞控后自动读取，也可点击上方按钮手动读取）"
                          : "无匹配项 — 换个关键词，或清空过滤后重试"
                    color: Theme.textSecondary; font.pixelSize: Theme.fontBody
                }

                delegate: RowLayout {
                    width: paramListView.width
                    spacing: Theme.spacePill

                    Text {
                        text: modelData.name
                        font.pixelSize: Theme.fontLabel
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                        Layout.preferredWidth: root._colNameBase
                        Layout.maximumWidth: root._colNameMax
                        Layout.minimumWidth: 0
                        elide: Text.ElideMiddle
                    }
                    Text {
                        text: root.paramNameTypeLabel(modelData.type)
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.preferredWidth: root._colTypeWidth
                        Layout.minimumWidth: root._colTypeWidth
                        elide: Text.ElideRight
                    }
                    // ThemeField：统一表单词汇；行内编辑高度
                    // 用小尺寸档（密集列表行不用默认 28×screenScale）
                    ThemeField {
                        id: paramValueField
                        // 定宽值列（2026-11-27）：与表头共用同一宽度基准，
                        // 数字右对齐且与右边框留出 padding，不再被推到
                        // 最右紧贴「写入」按钮；窄窗口下名称为此让位。
                        Layout.preferredWidth: root._colValueWidth
                        Layout.maximumWidth: root._colValueWidth
                        Layout.minimumWidth: root._colValueMinWidth
                        implicitHeight: root.touchMode ? 44 : root._szSmall
                        // 数值列走等宽 + 小一档字号（数据载体惯例）：
                        // 位数对齐、同宽可读；完整 double 尾数由
                        // paramValueText 压缩到 float32 有效位
                        text: root.paramValueText(modelData.value)
                        font.family: Theme.fontFamilyMono
                        font.pixelSize: Theme.fontLabel
                        horizontalAlignment: Text.AlignRight
                        // UX-ER-04：越界只染色提示，仍可写入（飞控裁决）
                        warning: root.paramOutOfRange(modelData.name, text,
                                                      modelData.type)
                        onTextEdited: root.paramRangeHint =
                            root.paramRangeIssue(modelData.name, text,
                                                 modelData.type)
                        // 数字与右边框的呼吸位（默认 8 在长值下仍显贴边）
                        rightPadding: Theme.spaceMD
                        // 悬停看飞控回报的原始完整值（显示值是压缩后的）
                        ToolTip.visible: paramValueField.hovered
                                         && text !== String(modelData.value)
                        ToolTip.delay: 400
                        ToolTip.text: String(modelData.value)
                    }
                    ActionButton {
                        font.bold: false
                        text: "写入"
                        implicitHeight: root.touchMode ? 44 : root._szSmall
                        // 2 汉字 + 16px 内边距：宽度复用按钮高数值，不截字
                        implicitWidth: root._btnHeight
                        font.pixelSize: Theme.fontCaption
                        enabled: parameterControl.canControl
                        onClicked: {
                            var v = parseFloat(paramValueField.text)
                            root.noteParamWrite(modelData.name, v)
                            // 回执由 stateChanged 收口（C++ 门禁失败也会走
                            // finishSingleFailure）；返回 false 只作兜底。
                            if (!parameterControl.setParam(modelData.name, v))
                                root.syncWriteReceipt()
                        }
                    }
                    // 行尾余量（与表头同款）：名称列封顶后多余宽度留在这里，
                    // 「写入」不再被推到窗口最右、四列成组靠左
                    Item { Layout.fillWidth: true }
                }
            }
        }
    }

    Component.onCompleted: refreshParams()
    // 批量读取时 C++ 每收一条 PARAM_VALUE 就发 stateChanged（约上千次），
    // 每次全表重建是 O(n²)（S-31）：合并到 200ms 一次；读取结束立即刷新
    Timer {
        id: refreshThrottle
        interval: 200
        repeat: false
        onTriggered: root.refreshParams()
    }
    Connections {
        target: parameterControl
        // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
        onStateChanged: {
            if (!parameterControl.busy) {
                refreshThrottle.stop()
                root.refreshParams()
            } else if (!refreshThrottle.running) {
                refreshThrottle.start()
            }
            // UX-ER-04：写入/恢复结果回执（单条读也走 singleState，
            // syncWriteReceipt 只在用户点过「写入」后才消费）
            root.syncWriteReceipt()
            root.syncRestoreReceipt()
        }
    }
}
