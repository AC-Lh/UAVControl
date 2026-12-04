import QtQuick 2.12

// UX-MI-04：关键读数"变化即提示"的克制反馈。
//
// 背景：电池跨档、GPS 星数骤降、RTT 跳变原先只能靠主动扫视发现——所有
// 读数都是静态刷新，跳变没有任何时间维度的提示。
//
// 只做单次色阶淡出（120ms），不循环、不随每次刷新闪：
//   · 调用方在"跨阈值/跨档"时调 flash(color)，普通刷新不碰它；
//   · 减少动效档（Theme.reduceMotion）只落一层静态色（160ms 后清除），
//     不做淡出动画——无障碍偏好优先于视觉效果；
//   · 颜色只借用既有语义色（Theme.valueFlash / success），不新增色板。
Rectangle {
    id: root

    // 闪的起点色：默认走 Theme.valueFlash（= warning），改善方向由调用方
    // 传 Theme.success
    property color flashColor: Theme.valueFlash
    property int flashDuration: 120
    property int holdDuration: 160
    // 外部自增触发（用计数而不是 bool，连续两次跳变都能触发）
    property int flashCount: 0

    color: flashColor
    opacity: 0
    visible: opacity > 0.001
    radius: 2

    function flash(c) {
        if (c !== undefined)
            flashColor = c
        flashCount++
    }

    onFlashCountChanged: {
        if (flashCount <= 0)
            return
        if (Theme.reduceMotion) {
            opacity = 0.28
            holdTimer.restart()
        } else {
            fade.restart()
        }
    }

    NumberAnimation {
        id: fade
        target: root
        property: "opacity"
        from: 0.38
        to: 0
        duration: root.flashDuration
        easing.type: Easing.OutCubic
    }
    Timer {
        id: holdTimer
        interval: root.holdDuration
        onTriggered: root.opacity = 0
    }
}
