import QtQuick 2.12

// 弹窗/浮层统一退场过渡：淡出 + 收回（130ms OutCubic）。
// 与 PopupEnterTransition 成对，替代 10 组内联复制。减少动效档瞬时退场。
// 用法：exit: PopupExitTransition { }
Transition {
    ParallelAnimation {
        NumberAnimation { property: "opacity"; to: 0.0; duration: Theme.reduceMotion ? 0 : 130; easing.type: Easing.OutCubic }
        NumberAnimation { property: "scale"; to: 0.98; duration: Theme.reduceMotion ? 0 : 130; easing.type: Easing.OutCubic }
    }
}
