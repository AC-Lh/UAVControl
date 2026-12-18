import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的操作按钮样式。
// 原型里这段样式在 main.qml 中重复了 6 次（4 个控制按钮 + 2 个对话框按钮），
// 且用的是已废弃的 QtQuick.Controls 1.x ButtonStyle，此处收敛为一个 Controls 2 组件。
//
// 现代化改版（Material Design 3 dark 的按钮模式）：
//  · 圆角 8 + 1px 同色系描边：暗色 UI 里按钮靠"边界"而不是"高饱和底色"立起来；
//  · 悬停反馈随主题反转方向：深色主题提亮 15%（暗底上的惯例），
//    浅色主题加深 8%——浅底上"提亮"根本看不见；
//  · 选中态用 accent 底 + accentForeground：accent 底上直接用 textPrimary
//    在浅色主题下对比只有 2.9（accent 换成中蓝后深字读不清），
//    accentForeground 随主题给出深/白两套（深色 5.3 / 浅色 6.2）；
//  · 普通态文字按底色亮度自适应：解锁/起飞/返航/降落这类深色底按钮
//    必须配白字——浅色主题下 textPrimary 是近黑色，放在浅板 success
//    绿底 #1F7A43 上对比只有 3.3（WCAG 失败），亮度阈值 0.5 自动切换
//    深/白两套（G-color 换版后数字复算，2026-10-17）；
//  · 按压色默认 surfacePressed（蓝灰）：中性底按钮按下走同层蓝灰提亮。
//    调用方不要给中性底显式传 accentBright——灰底上突跳高饱和蓝是
//    "亮蓝闪跳"，与 G-color 中性工程灰基调冲突；选中态（accent 底）
//    按压才用 accentBright；
//  · 颜色过渡 90ms：状态切换不闪烁。
// 未传 baseColor 的调用方（编辑航线/切换卫星/互换内容等模式类按钮）
// 默认走中性色——常驻按钮不再用高饱和绿，只有真正的主操作（如保存）显式传 accentDeep。
Button {
    id: control

    property color baseColor: Theme.surfaceRaised
    property color pressedColor: Theme.surfacePressed
    // 选中态（checkable 按钮用）。模式类按钮必须能看出"当前是否处于该模式"，
    // 只靠按下反馈不够 —— 按下是瞬时的，模式是持续的。
    property color checkedColor: Theme.accent

    // 触摸档长按防误触（2026-12-03 UX-ER-03）：危险动作（返航/降落/入槽）
    // 在 touchMode 下要求按住 holdDuration 才触发，避免袖口/手掌误碰。
    // 桌面鼠标档 holdToActivate=false，行为与原来完全一致。
    // 调用方须使用 onActivated 而非 onClicked（后者是"瞬时点击"语义）。
    property bool holdToActivate: false
    property int holdDuration: 600
    property real holdProgress: 0
    // UX-MI-02：命令执行态（idle/pending/ok/fail）。pending 时禁止重复下发，
    // ok/fail 由调用方在 3s 后回落 idle；不在按钮上叠转圈动画。
    // U5（2026-12-15）：ok 态保留动作名只追加 ✓——原先直接替换为"已发送"，
    // 连续操作时看不出刚成功的是哪一条（fail 态"失败 · 动作名"的命名规则
    // 也要求两侧对称）。
    property string state: "idle"
    readonly property string displayText:
        state === "pending" ? "发送中…"
      : state === "ok"      ? text + " ✓"
      : state === "fail"    ? "失败 · " + text
      : text
    signal activated()

    // 内部按压计时：到点触发 activated；提前松手即取消。
    // 进度条每 16ms 更新一次，只在按住期间运行。
    Timer {
        id: holdTimer
        interval: control.holdDuration
        onTriggered: {
            control.holdProgress = 1
            control.activated()
        }
    }
    Timer {
        id: holdProgressTimer
        interval: 16
        repeat: true
        onTriggered: control.holdProgress = Math.min(
                          1, control.holdProgress
                             + interval / control.holdDuration)
    }
    onPressedChanged: {
        if (!control.holdToActivate || !control.enabled)
            return
        if (control.pressed) {
            control.holdProgress = 0
            holdTimer.restart()
            holdProgressTimer.restart()
        } else {
            holdTimer.stop()
            holdProgressTimer.stop()
            control.holdProgress = 0
        }
    }
    // 键盘可达：Enter/空格走 clicked 且 visualFocus=true，长按只约束指针输入。
    onClicked: {
        if (control.state === "pending")
            return
        if (control.holdToActivate && !control.visualFocus)
            return
        control.activated()
    }
    Accessible.description: control.holdToActivate
                            ? "触摸档需长按 " + control.holdDuration + " 毫秒执行"
                            : ""

    // 底色亮度（Rec.709 加权）。< 0.5 视为深底 → 文字用白。
    // baseColor 变化（含主题切换）时绑定自动重算。
    readonly property bool _baseIsDark:
        0.2126 * control.baseColor.r
        + 0.7152 * control.baseColor.g
        + 0.0722 * control.baseColor.b < 0.5
    // 悬停底色：方向随主题（深色提亮 / 浅色加深），保证两种主题下都有可感知反馈
    readonly property color _hoverColor: Theme.isDark
        ? Qt.lighter(control.baseColor, 1.15)
        : Qt.darker(control.baseColor, 1.08)
    // 描边：与悬停同方向，比底色多走一步让边界可辨
    readonly property color _edgeColor: Theme.isDark
        ? Qt.lighter(control.baseColor, 1.25)
        : Qt.darker(control.baseColor, 1.12)

    implicitHeight: 44
    font.pixelSize: Theme.fontEmphasis
    font.bold: true

    background: Rectangle {
        radius: Theme.radiusControl
        // 禁用态整体降透明（critique P1）：QQC2 自定义 background 后没有
        // 自动降级——未连接/门禁未勾选时"解锁/起飞/返航"原来仍满饱和，
        // 操作员点按无响应却看不出"本来就不可按"。0.4 保底可辨但明显
        // 退出可交互状态；文字再叠加 textSecondary 双重降级。
        opacity: control.enabled ? 1 : 0.4
        Behavior on opacity { NumberAnimation { duration: 90 } }
        color: control.checked ? control.checkedColor
             : control.pressed ? control.pressedColor
             : control.hovered ? control._hoverColor
             : control.baseColor
        // 键盘焦点环（C2/WCAG 2.4.7）：visualFocus 只在键盘类焦点
        //（Tab / 程序 forceActiveFocus）时为真，鼠标点击不亮环不干扰视觉。
        border.width: control.visualFocus ? 2
                    : control.checked ? 0 : 1
        border.color: control.visualFocus ? Theme.accent
                    : control.state === "fail" ? Theme.danger
                    : control.state === "ok" ? Theme.success
                    : control._edgeColor
        Behavior on color { ColorAnimation { duration: 90 } }

        // 长按进度条（触摸档危险动作）：按住时从左到右充满，松手即消失。
        // 只做状态反馈，不改变按钮高度/布局。
        Rectangle {
            visible: control.holdToActivate && control.pressed
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            height: 3
            width: parent.width * control.holdProgress
            radius: 1
            color: Theme.accentBright
        }
    }

    // 选中态文字走 accentForeground（随主题深/白）；
    // 禁用态强制 textSecondary（饱和底降透明后深色主题下白字仍偏亮，
    // 二次降级保证"不可用"读得出来）；普通态按底色亮度选白字或主题
    // 正文色（白 = 暗底固定前景，Theme token 化避免字面量散落）
    contentItem: Text {
        text: control.displayText
        color: !control.enabled ? Theme.textSecondary
             : control.checked ? Theme.accentForeground
             : control._baseIsDark ? Theme.overlayForeground : Theme.textPrimary
        font: control.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
