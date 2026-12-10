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

// 2026-12-07 组播标准化（RFC 2365 本地作用域 + IANA 动态端口段）：
// 旧 A 路 225.0.0.22:7008 -> 239.255.42.22:57008；
// 旧 B 路 225.0.0.23:7009 已随单路带框流退役，历史记忆统一迁到 A 主流。
// 只迁移可明确识别的项目默认地址，用户自定义组播地址不动。
function migrateLegacy(url) {
    if (!url) return url
    var s = String(url)
    var hadB = s.indexOf("225.0.0.23:7009") >= 0
    var hadA = s.indexOf("225.0.0.22:7008") >= 0
    if (!hadA && !hadB) return s
    s = s.replace("225.0.0.22:7008", "239.255.42.22:57008")
    s = s.replace("225.0.0.23:7009", "239.255.42.22:57008")
    // 旧默认预设的 localaddr=192.168.1.100 是失效的固定值，删除后由
    // C++ 按设备地址自动选择同网段网卡；其它显式 localaddr 保留。
    s = s.replace(/([?&])localaddr=192\.168\.1\.100(?=&|$)/i, "$1")
    s = s.replace(/[?&]$/, "")
    s = s.replace(/\?&/, "?")
    return s
}

function isRetiredB(url) {
    return !!url && String(url).indexOf("225.0.0.23:7009") >= 0
}
