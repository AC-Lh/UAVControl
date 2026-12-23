import QtQuick 2.12
import QtQuick.Controls 2.12

ComboBox {
    id: control
    implicitHeight: 30
    font.pixelSize: 12

    background: Rectangle {
        color: "#ffffff"
        radius: 2
        border.color: control.activeFocus || control.popup.visible ? "#1f5fa8" : "#b6c0cb"
        border.width: control.activeFocus ? 2 : 1
    }

    contentItem: Text {
        leftPadding: 8
        rightPadding: 20
        text: control.displayText
        color: "#1f2933"
        font: control.font
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    delegate: ItemDelegate {
        width: control.width
        height: 26
        contentItem: Text {
            leftPadding: 8
            text: control.textRole ? modelData[control.textRole] : modelData
            color: "#1f2933"
            font: control.font
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        background: Rectangle {
            color: highlighted ? "#e4eef8" : "#ffffff"
        }
    }

    popup: Popup {
        y: control.height
        width: control.width
        implicitHeight: Math.min(contentItem.implicitHeight, 240)
        padding: 1
        contentItem: ListView {
            clip: true
            implicitHeight: contentHeight
            model: control.popup.visible ? control.delegateModel : null
            currentIndex: control.highlightedIndex
            ScrollIndicator.vertical: ScrollIndicator { }
        }
        background: Rectangle {
            color: "#ffffff"
            border.color: "#b6c0cb"
            border.width: 1
        }
    }
}
