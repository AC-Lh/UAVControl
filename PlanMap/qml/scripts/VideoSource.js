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

// 即时格式探针（2026-12-28 防错）：输入时就反馈地址形态，不等连接失败。
// 返回 { scheme, ok, hint }；scheme ∈ "srt"|"rtsp"|"udp"|""（未知）。
// 空输入视为未开始（ok=true 无提示——占位符已给出三种示例）。
// 缺省端口只提示不拦截：SrtReceiver/RTSP 客户端 C++ 侧都有缺省端口。
function probe(raw) {
    var url = (raw || "").trim()
    var lower = url.toLowerCase()
    if (url === "") {
        return { scheme: "", ok: true, hint: "" }
    }
    if (lower.indexOf("rtsp://") === 0) {
        var rtspHost = url.slice(7).split("/")[0]
        if (rtspHost === "") {
            return { scheme: "rtsp", ok: false, hint: "缺主机地址" }
        }
        return { scheme: "rtsp", ok: true,
                 hint: rtspHost.indexOf(":") < 0 ? "端口缺省 554" : "" }
    }
    if (lower.indexOf("srt://") === 0) {
        var srtHost = url.slice(6).split("/")[0].split("?")[0]
        if (srtHost === "") {
            return { scheme: "srt", ok: false, hint: "缺主机地址" }
        }
        return { scheme: "srt", ok: true,
                 hint: srtHost.indexOf(":") < 0 ? "端口缺省 8890" : "" }
    }
    if (lower.indexOf("udp://") === 0) {
        // 组播缺 localaddr 时 C++ 按设备地址自动选同网段网卡（真实状态
        // 优先：连接后状态行显示实际生效网卡）
        return { scheme: "udp", ok: true, hint: "" }
    }
    return { scheme: "", ok: false,
             hint: "地址需以 rtsp://、srt:// 或 udp:// 开头" }
}

// 协议徽标文案（等宽小标签用）
function schemeLabel(scheme) {
    return scheme === "" ? "?" : String(scheme).toUpperCase()
}

// 设备地址探针：IPv4 即可；留空 = 仿真回 127.0.0.1；其余按主机名尝试。
// 返回 { ok, hint }——ok=false 是提醒不是阻断（SRT/RTSP 主机名可解析）。
function deviceHostProbe(text) {
    var t = (text || "").trim()
    if (t === "") {
        return { ok: true, hint: "留空按 127.0.0.1（仿真）" }
    }
    var m = t.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/)
    if (m) {
        for (var i = 1; i <= 4; ++i) {
            if (parseInt(m[i], 10) > 255) {
                return { ok: false, hint: "IPv4 段越界（" + m[i] + " > 255）" }
            }
        }
        return { ok: true, hint: "" }
    }
    return { ok: false, hint: "不是标准 IPv4；连接时将按主机名尝试" }
}
