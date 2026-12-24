import QtQuick
import QtQuick.Controls.Basic
import "."

ComboBox {
    id: root
    implicitHeight: Theme.controlHeight
    hoverEnabled: true
    font.pixelSize: Theme.fontBody
    leftPadding: 10
    rightPadding: 28

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusSm
        border.color: root.activeFocus || root.popup.visible ? Theme.accent
                    : (root.hovered ? Theme.controlBorderHover : Theme.controlBorder)
        border.width: root.activeFocus ? 2 : 1

        Behavior on border.color {
            ColorAnimation { duration: Theme.motionFast }
        }
    }

    contentItem: Text {
        leftPadding: 0
        rightPadding: 0
        text: {
            if (root.textRole)
                return root.currentText;
            if (root.currentIndex < 0 || !root.model)
                return "";
            var item = root.model[root.currentIndex];
            return (item === undefined || item === null) ? "" : String(item);
        }
        color: Theme.text
        font: root.font
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    indicator: Item {
        x: root.width - width - 10
        y: root.topPadding + (root.availableHeight - height) / 2
        width: 12
        height: 12

        Canvas {
            id: chevron
            anchors.fill: parent
            onPaint: {
                var ctx = getContext("2d");
                ctx.reset();
                ctx.strokeStyle = Theme.textMuted;
                ctx.lineWidth = 1.6;
                ctx.lineCap = "round";
                ctx.lineJoin = "round";
                ctx.beginPath();
                ctx.moveTo(2, 4);
                ctx.lineTo(6, 8);
                ctx.lineTo(10, 4);
                ctx.stroke();
            }
        }

        Connections {
            target: Theme
            function onDarkChanged() { chevron.requestPaint(); }
        }
    }

    delegate: ItemDelegate {
        width: ListView.view ? ListView.view.width : root.width
        height: 30
        hoverEnabled: true
        contentItem: Text {
            leftPadding: 8
            rightPadding: 8
            text: root.textRole ? modelData[root.textRole] : modelData
            color: root.currentIndex === index ? Theme.accent : Theme.text
            font.family: root.font.family
            font.pixelSize: root.font.pixelSize
            font.weight: root.currentIndex === index ? Font.DemiBold : Font.Normal
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        background: Rectangle {
            radius: 4
            color: highlighted ? Theme.accentSoft : "transparent"
        }
    }

    popup: Popup {
        y: root.height + 4
        width: root.width
        implicitHeight: Math.min(contentItem.implicitHeight + 8, 248)
        padding: 4
        contentItem: ListView {
            clip: true
            implicitHeight: contentHeight
            model: root.popup.visible ? root.delegateModel : null
            currentIndex: root.highlightedIndex
            ScrollIndicator.vertical: ScrollIndicator { }
        }
        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusMd
            border.color: Theme.line
            border.width: 1
        }
    }
}
