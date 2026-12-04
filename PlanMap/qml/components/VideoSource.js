.pragma library

// 视频源地址规则单一真相（2026-12-03 重构）：main.qml 与 SettingsPage.qml
// 统一走这里，避免"连接"和"保存预设"两套校验/模板逻辑漂移。

// 校验协议前缀；返回 { ok, error, url }（url 已 trim）
function validate(raw) {
    var url = (raw || "").trim()
    var lower = url.toLowerCase()
    if (lower.indexOf("rtsp://") !== 0
            && lower.indexOf("srt://") !== 0
            && lower.indexOf("udp://") !== 0) {
        return { ok: false,
                 error: "地址需以 rtsp://、srt:// 或 udp:// 开头",
                 url: url }
    }
    return { ok: true, error: "", url: url }
}

// 预设里的 {host} -> 设备根地址（空则回 127.0.0.1，保持仿真可用）
function expand(url, host) {
    if (!url) return url
    var h = (host && host !== "") ? host : "127.0.0.1"
    return String(url).replace("{host}", h)
}

// 保存预设时把当前设备 IP 压回 {host}，换 IP 后预设不失效。
// 只替换 "://<host>"，避免误伤 localaddr 等其它同值字段。
function compact(url, host) {
    if (!url || !host || host === "") return url
    return String(url).replace("://" + host, "://{host}")
}

// 传输模式：srt:// 由前缀决定，其余沿用调用方当前选择
function transportFor(url, fallback) {
    var lower = (url || "").toLowerCase()
    if (lower.indexOf("srt://") === 0) return "srt"
    return fallback
}
