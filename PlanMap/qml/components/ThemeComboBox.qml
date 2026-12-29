import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的下拉框样式（ComboBox）。
//
// 原先 ComboBox 全用 Controls Default 原生样式（灰底 + 原生箭头 + 白浮层），
// 是同一行里唯一没进主题体系的表单控件。此处对齐 ThemeField 的词汇：
//   · 闭合状态同一套底色/圆角/三态边框（含悬停与键盘焦点）；
//   · 指示符 ▾ 用 textSecondary 替代原生箭头；
//   · 弹层 surface 底 + border 描边，悬停/键盘高亮 surfaceRaised，
//     当前选中项文字用 accent 标示（位置高亮 + 颜色双通道）；
//   · 字号/高度与 ThemeField 同源（fontBody / 28×screenScale）。
// model/currentIndex/onActivated/displayText 等行为属性照常由调用方配置。
ComboBox {
    id: control

    implicitHeight: Math.round(28 * Theme.screenScale)
    font.pixelSize: Theme.fontBody
    hoverEnabled: true

    // 可选：下拉每行显示 ×（删除）、底部显示 +（新增）。默认关闭，
    // 仅需增删管理的下拉（如图传预设）开启，其余保持纯选择。
    property bool showItemDelete: false
    property bool showAddFooter: false
    property string addFooterText: "＋ 新设预设"
    // 可选：下拉每行尾部显示协议标签（SRT/RTSP/UDP）。tagRole 指向 model
    // 中的地址字段（如 "url"），按前缀识别协议；空串/未识别不显示。
    // 仅影响下拉行视觉，textRole 仍是主文本。
    property string tagRole: ""
    signal itemDeleteRequested(int index)
    signal addRequested()

    // 地址前缀 → 协议标签文案；识别不出返回空串（不渲染标签）
    function schemeTagOf(urlText) {
        var u = String(urlText || "").toLowerCase()
        if (u.indexOf("srt://") === 0) return "SRT"
        if (u.indexOf("rtsp://") === 0) return "RTSP"
        if (u.indexOf("udp://") === 0) return "UDP"
        return ""
    }
    function tagValueFor(index) {
        if (tagRole === "") return ""
        var item = model[index]
        if (item === undefined || item === null) return ""
        return typeof item === "object" ? (item[tagRole] || "")
                                        : ""
    }

    background: Rectangle {
        color: Theme.fieldBg
        radius: Theme.radiusControl
        border.width: 1
        border.color: control.activeFocus ? Theme.accent
                    : control.hovered ? Theme.borderStrong
                    : Theme.border
    }

    contentItem: Text {
        text: control.displayText
        color: Theme.textPrimary
        font: control.font
        verticalAlignment: Text.AlignVCenter
        leftPadding: Theme.spaceSM
        rightPadding: 22
        elide: Text.ElideRight
    }

    indicator: Text {
        text: "▾"
        anchors {
            verticalCenter: parent.verticalCenter
            right: parent.right
            rightMargin: Theme.spaceSM
        }
        color: Theme.textSecondary
        font.pixelSize: Theme.fontLabel
    }

    delegate: comboDelegateComp
    property Component comboDelegateComp: ItemDelegate {
        id: comboItem
        // Qt 5.12 的 ItemDelegate 没有 model→text 自动同步（5.15 才加入该
        // 特性，实证见 2026-10-16 排查：comboItem.text 恒为空 → 下拉选项
        // 全空白但闭合态显示正常）。必须显式绑定：无 textRole 用 modelData
        //（QStringList / JS 数组），有 textRole 取 model[role]
        text: control.textRole
              ? (Array.isArray(control.model)
                     ? modelData[control.textRole]
                     : model[control.textRole])
              : modelData
        width: ListView.view ? ListView.view.width : control.width
        height: Math.round(30 * Theme.screenScale)
        hoverEnabled: true
        highlighted: control.highlightedIndex === index
        // 弹层 ListView 直绑 control.model（绕过 delegateModel 在真机打开时
        // 塌缩为 1 项的缺陷）后，需显式同步 currentIndex 并发出 activated 收起
        // 弹层（与 Qt 原生选择顺序一致；调用方 onActivated 读 currentIndex）。
        onClicked: {
            control.currentIndex = index
            control.activated(index)
            control.popup.close()
        }
        contentItem: Item {
            implicitWidth: comboItemText.implicitWidth
                           + (schemeTag.visible
                              ? schemeTag.implicitWidth + Theme.spaceTight : 0)
            implicitHeight: comboItemText.implicitHeight
            Text {
                id: comboItemText
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - (schemeTag.visible
                                       ? schemeTag.width + Theme.spaceTight : 0)
                text: comboItem.text
                color: control.currentIndex === index ? Theme.accent : Theme.textPrimary
                font.pixelSize: Theme.fontBody
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                rightPadding: control.showItemDelete ? 24 : 0
            }
            // 协议标签（可选）：等宽小字 chip，颜色之外的类型通道
            Rectangle {
                id: schemeTag
                visible: control.tagRole !== ""
                         && control.schemeTagOf(control.tagValueFor(index)) !== ""
                anchors.right: parent.right
                anchors.rightMargin: control.showItemDelete ? 24 : 0
                anchors.verticalCenter: parent.verticalCenter
                implicitWidth: schemeTagText.implicitWidth + Theme.spaceSM
                implicitHeight: Math.round(16 * Theme.screenScale)
                radius: Theme.radiusChip
                color: Theme.surfaceRaised
                border.width: 1
                border.color: Theme.border
                Text {
                    id: schemeTagText
                    anchors.centerIn: parent
                    text: control.schemeTagOf(control.tagValueFor(index))
                    font.pixelSize: Theme.fontCaption
                    font.family: Theme.fontFamilyMono
                    color: Theme.textSecondary
                }
            }
        }
        background: Rectangle {
            radius: Theme.radiusControl
            color: (comboItem.hovered || comboItem.highlighted)
                   ? Theme.surfaceRaised : "transparent"
        }
        // × 删除（可选）：悬停该行时出现，点击不触发选择
        Item {
            visible: control.showItemDelete && comboItem.hovered
            anchors.right: parent.right
            anchors.rightMargin: Theme.spaceSM
            anchors.verticalCenter: parent.verticalCenter
            width: 18; height: 18
            Text {
                anchors.centerIn: parent
                text: "×"
                font.pixelSize: Theme.fontBody
                color: comboDelArea.containsMouse ? Theme.danger : Theme.textSoft
            }
            MouseArea {
                id: comboDelArea
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: control.itemDeleteRequested(index)
            }
        }
    }

    popup: Popup {
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        y: control.height + 2
        width: Math.max(control.width, Math.round(240 * Theme.screenScale))
        padding: 4
        // 弹层高度纯按 control.count 计算，严禁引用 contentItem 的
        // implicitHeight/contentHeight（2026-12-28 三次修正）：
        // 只要 height 依赖 contentHeight，打开瞬间宽度未就位只实例化 1 行时，
        // contentHeight=1 行 → Popup.height=1 行 → 列表高=1 行，永久自锁单行。
        // 同时 ListView 不绑 anchors.fill/显式宽高，交由 QQuickControl 按
        // popup.availableHeight 设置（与 Qt 原生 ComboBox 一致）；若给列表绑
        // 死宽高，向上翻转时 positionViewAtIndex 会算出越界 contentY。
        readonly property int rowH: Math.round(30 * Theme.screenScale)
        readonly property int maxListH: Math.max(1, Math.min(
            control.count + (control.showAddFooter ? 1 : 0), 6)) * (rowH + Theme.spaceTight)
            - Theme.spaceTight
        height: maxListH + topPadding + bottomPadding
        onOpened: Qt.callLater(function() {
            contentItem.syncToHighlighted()
        })

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusControl
            border.width: 1
            border.color: Theme.border
        }

        contentItem: ListView {
            id: popupList
            clip: true
            implicitHeight: contentHeight
            // 直接绑 control.model（9 项白名单），不经 control.delegateModel：
            // 真机实测 delegateModel 在弹层打开时只生成 1 个条目导致 contentHeight
            // 塌缩为单行，直接绑 model 后列表项数与模型严格一致。
            model: control.model
            delegate: control.comboDelegateComp
            highlightMoveDuration: 0
            spacing: Theme.spaceTight

            // 打开后（onOpened 延迟一帧，几何已稳定）定位到当前高亮项；
            // 不绑 currentIndex，避免打开期隐式定位把 contentY 推入越界。
            function syncToHighlighted() {
                var idx = control.highlightedIndex
                if (idx < 0 || idx >= control.count) idx = control.currentIndex
                if (idx < 0 || idx >= control.count) idx = 0
                currentIndex = idx
                forceLayout()
                positionViewAtIndex(idx, ListView.Contain)
            }
            boundsBehavior: Flickable.StopAtBounds
            ScrollIndicator.vertical: ScrollIndicator { }
            // 底部 + 新增（可选）：点击发出 addRequested，由调用方实现
            footer: Item {
                visible: control.showAddFooter
                width: ListView.view ? ListView.view.width : 0
                height: visible ? Math.round(30 * Theme.screenScale) : 0
                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusControl
                    color: comboAddArea.containsMouse
                           ? Theme.surfaceRaised : "transparent"
                    border.width: 1
                    border.color: Theme.border
                }
                Text {
                    anchors.centerIn: parent
                    text: control.addFooterText
                    font.pixelSize: Theme.fontBody
                    color: Theme.accent
                }
                MouseArea {
                    id: comboAddArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: control.addRequested()
                }
            }
        }
    }
}
