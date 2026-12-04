import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 设置页「快捷键」分类（S-44 拆分）：只读一览（2026-11-05）。
// 键位与 main.qml 的 Shortcut 声明一一对应，改动任一侧都要同步：
// 这是"操作员可发现性"的唯一界面入口，漏同步比没有更糟。
// ================= 快捷键 =================
// 只读一览（2026-11-05）。键位与 main.qml 的 Shortcut 声明
// 一一对应，改动任一侧都要同步：这是"操作员可发现性"的唯一
// 界面入口，漏同步比没有更糟。
Flickable {
    clip: true
    contentWidth: width
    contentHeight: shortcutCol.implicitHeight
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar { }

    ColumnLayout {
        id: shortcutCol
        width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
        spacing: Theme.spaceXL

        Repeater {
            model: [
                { group: "视图与地图", items: [
                    { keys: "F",   desc: "切换全屏（按当前布局：地图全屏 / 视频全屏）" },
                    { keys: "M",   desc: "测距工具开关（再次按下结束并清空测距点）" },
                    { keys: "Esc", desc: "逐层退出：弹层 → 视频全屏 → 地图全屏 → 互换 → 测距 → 航线编辑" }
                ]},
                { group: "航线编辑", items: [
                    { keys: "Ctrl+S", desc: "保存当前航线" },
                    { keys: "Ctrl+Z", desc: "撤销上一步航点编辑" },
                    { keys: "Ctrl+Shift+Z / Ctrl+Y", desc: "重做" },
                    { keys: "Delete / Backspace", desc: "删除选中的航点" },
                    { keys: "Ctrl+方向键", desc: "选中航点微调 1 米（↑↓ 纬度 / ←→ 经度）" },
                    { keys: "Ctrl+Shift+方向键", desc: "选中航点微调 10 米" }
                ]},
                { group: "图传与消息", items: [
                    { keys: "Ctrl+K", desc: "命令面板：搜索并执行全部动作" },
                    { keys: "Ctrl+1 / Ctrl+2", desc: "切换原始 A / 标注 B 图传（按预设角色匹配）" },
                    { keys: "Ctrl+R", desc: "开始 / 停止图传录像" },
                    { keys: "Ctrl+M", desc: "打开 / 关闭消息中心" }
                ]}
            ]

            delegate: ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM

                Text {
                    text: modelData.group
                    font.pixelSize: Theme.fontHeading
                    font.bold: true
                    color: Theme.textPrimary
                }

                Repeater {
                    model: modelData.items
                    delegate: RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceMD

                        // 键位 chip：等宽字体 + 输入框下陷底，
                        // 与正文行区分开（读作"按键"而非"说明"）
                        Rectangle {
                            Layout.preferredWidth: Math.round(170 * Theme.screenScale)
                            Layout.preferredHeight: Math.round(26 * Theme.screenScale)
                            radius: Theme.radiusControl
                            color: Theme.fieldBg
                            border.width: 1
                            border.color: Theme.border
                            Text {
                                anchors.centerIn: parent
                                text: modelData.keys
                                font.pixelSize: Theme.fontLabel
                                font.family: Theme.fontFamilyMono
                                color: Theme.textPrimary
                                // 长组合键（如 Ctrl+Shift+Z / Ctrl+Y）
                                // 接近 chip 内宽时省略号截断，防溢出绘制
                                width: parent.width
                                elide: Text.ElideRight
                            }
                        }
                        Text {
                            text: modelData.desc
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }
        }

        Text {
            text: "以上快捷键仅在主界面生效：设置页、对话框或任何下拉弹层打开时不会拦截按键，避免在输入框里打字误触地图动作。"
            font.pixelSize: Theme.fontLabel
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
    }
}

