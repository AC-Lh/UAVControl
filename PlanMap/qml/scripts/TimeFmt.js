// 飞行时长格式化（唯一真相，pragma library）。
//
// 为什么抽出来：main.qml 与 DashboardPage.qml 曾各自实现 fmtHms，
// 行为悄悄漂移——详情页输出 "5:07"、看板页输出 "05:07"，同一飞行
// 时长两页显示不同（重复性设计排查 R1）。收敛为一个 JS 库后改格式
// 只有一处真相。
//
// 语义（取两版中更严谨的看板版）：
//   · 非有限/负值返回 "—"——不把无效时长伪装成 0（全 UI 缺失值规则）
//   · 超过 1 小时显示 H:MM:SS，不足 1 小时显示 MM:SS（分秒补零）
//   · 分辨率为整秒（QFlightinstruments 的 landing_time 精度即秒级）
.pragma library

function hms(seconds) {
    if (!isFinite(seconds) || seconds < 0) {
        return "—"
    }
    var s = Math.floor(seconds)
    var h = Math.floor(s / 3600)
    var m = Math.floor((s % 3600) / 60)
    var ss = s % 60
    var pad = function(x) { return x < 10 ? "0" + x : "" + x }
    return (h > 0 ? pad(h) + ":" : "") + pad(m) + ":" + pad(ss)
}
