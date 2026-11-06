import QtQuick 2.12

// 弹窗/浮层统一进场过渡：淡入 + 自顶向下展开（scale 0.98，
// transformOrigin 顶缘），180ms OutCubic。
// 此前 9 组 Dialog + 1 组 Popup 各自内联逐字节复制（约 60 行），
// 收敛为单一实现（impeccable critique 重复样式检查 #8）。
// 减少动效档（Theme.reduceMotion）时长归零 = 瞬时出现。
// 用法：enter: PopupEnterTransition { }
Transition {
    ParallelAnimation {
        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: Theme.reduceMotion ? 0 : 180; easing.type: Easing.OutCubic }
        NumberAnimation { property: "scale"; from: 0.98; to: 1.0; duration: Theme.reduceMotion ? 0 : 180; easing.type: Easing.OutCubic }
    }
}
