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

    delegate: ItemDelegate {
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
        contentItem: Text {
            text: comboItem.text
            color: control.currentIndex === index ? Theme.accent : Theme.textPrimary
            font.pixelSize: Theme.fontBody
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        background: Rectangle {
            radius: Theme.radiusControl
            color: (comboItem.hovered || comboItem.highlighted)
                   ? Theme.surfaceRaised : "transparent"
        }
    }

    popup: Popup {
        y: control.height + 2
        width: control.width
        padding: 4

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusControl
            border.width: 1
            border.color: Theme.border
        }

        contentItem: ListView {
            clip: true
            implicitHeight: Math.min(contentHeight,
                                     6 * Math.round(30 * Theme.screenScale))
            model: control.delegateModel
            currentIndex: control.highlightedIndex
            spacing: Theme.spaceTight
            boundsBehavior: Flickable.StopAtBounds
            ScrollIndicator.vertical: ScrollIndicator { }
        }
    }
}
