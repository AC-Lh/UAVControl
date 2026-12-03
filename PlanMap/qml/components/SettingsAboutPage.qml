import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 设置页「关于」分类（S-44 拆分）：只读信息页。
// missionFile / tileDownloader 是 main.cpp 注册的上下文属性，
// 组件内非限定名经上下文链解析（与主界面同一实例，无第二份真相）。
Flickable {
    id: root
    clip: true
    contentWidth: width
    contentHeight: aboutCol.implicitHeight
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { }

    ColumnLayout {
        id: aboutCol
        width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
        spacing: Theme.spaceXL

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM

            Text { text: "UAV Mission Planner"; font.pixelSize: Theme.fontHeading; font.bold: true
                   color: Theme.textPrimary }
            Text {
                text: "飞机地面控制与任务规划站：MAVLink 遥测、瓦片地图任务规划、RTSP/SRT 图传、离线作业。"
                font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM

            Text { text: "数据目录"; font.pixelSize: Theme.fontHeading; font.bold: true
                   color: Theme.textPrimary }
            TextEdit {
                text: "任务存档：" + missionFile.missionsRoot()
                readOnly: true
                selectByMouse: true
                font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
                wrapMode: TextEdit.WrapAnywhere
                Layout.fillWidth: true
            }
            TextEdit {
                text: "瓦片缓存：" + tileDownloader.cacheDirectory
                readOnly: true
                selectByMouse: true
                font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
                wrapMode: TextEdit.WrapAnywhere
                Layout.fillWidth: true
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM

            Text { text: "技术栈"; font.pixelSize: Theme.fontHeading; font.bold: true
                   color: Theme.textPrimary }
            Text {
                text: "Qt 5.12 (MinGW) · MAVLink v2 · FFmpeg（图传解码） · 高德 Web 瓦片"
                font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
        }

        Item { Layout.fillHeight: true }
    }
}
