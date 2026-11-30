.pragma library

// 飞控 STATUSTEXT 汉化词典（2026-11-27 用户需求）
//
// 单一真相：飞控原文是英文（ArduPilot 固件内置文案），界面呈现前经本词典
// 翻译。规矩（用户决策）：
//   1. 词典命中 → 显示中文；
//   2. 未命中 → **保留英文原文**，不猜测、不编造含义（真实状态优先）；
//   3. "Mode XXX" 类消息不在这里翻译模式名——模式中文表只有 main.qml
//      的 modeCn 一份，QML 侧包装函数拼接，避免第二份模式词典。
// 新增词条只加数据，不改判断逻辑；PreArm/Arm 分表存放，前缀由逻辑统一
// 拼接，便于按飞行前检查的实际文案扩充。
var exactMessages = {
    // ---- 通用状态 / 事件 ----
    "Armed": "已解锁",
    "Disarmed": "已上锁",
    "Initialising ArduPilot": "飞控正在初始化",
    "ArduPilot Ready": "飞控就绪",
    "Land complete": "降落完成",
    "Landing": "降落中",
    "Takeoff complete": "起飞完成",
    "Flight mode change failed": "飞行模式切换失败",

    // ---- 传感器 / 姿态 ----
    "EKF variance": "EKF 方差过大",
    "Lost GPS": "GPS 信号丢失",
    "GPS Glitch": "GPS 信号异常",
    "EKF3 IMU0 is using GPS": "EKF3 使用 GPS 定位",
    "EKF3 IMU0 tilt alignment complete": "EKF3 倾角对齐完成",
    "AHRS: EKF3 active": "AHRS：EKF3 姿态解算激活",
    "AHRS: DCM active": "AHRS：DCM 姿态解算激活",

    // ---- 失控保护 / 上锁 ----
    "Radio Failsafe": "遥控失控保护触发",
    "Radio Failsafe - Disarming": "遥控失控保护：自动上锁",
    "Battery Failsafe": "电池失控保护触发",
    "GCS Failsafe": "地面站失控保护触发",
    "EKF Failsafe": "EKF 失控保护触发",
    "Throttle Failsafe": "油门失控保护触发",
    "Crash: Disarming": "检测到碰撞：自动上锁",

    // ---- 罗盘校准 ----
    "Compass calibration started": "罗盘校准已开始",
    "Compass calibrated OK": "罗盘校准成功",
    "Compass calibration failed": "罗盘校准失败",

    // ---- 视觉入槽伴飞端阶段（vision_service.py 以 VLS:<阶段> 回传，
    //      方案 v1.1 第 8 节：阶段经 STATUSTEXT 实时显示）----
    "VLS:INIT": "视觉入槽：初始化",
    // RTL 返航段（2026-11-30 改标准返航：先 RTL 再接管视觉）
    "VLS:RETURN_RTL": "视觉入槽：RTL 返航中",
    "VLS:RETURN": "视觉入槽：返航中",
    "VLS:ALIGN": "视觉入槽：对准中",
    "VLS:DESCEND": "视觉入槽：下降中",
    "VLS:DESCEND_BLIND": "视觉入槽：盲降段",
    "VLS:HOVER": "视觉入槽：悬停",
    "VLS:LOST": "视觉入槽：标记丢失，爬升重捕",
    "VLS:LAND": "视觉入槽：降落中",
    "VLS:DONE": "视觉入槽：任务结束"
}

// "PreArm: <body>" 的正文部分
var prearmChecks = {
    "Hardware safety switch": "硬件安全开关未就绪",
    "Throttle below Failsafe": "油门低于失控保护值",
    "Compass not calibrated": "罗盘未校准",
    "Compass not healthy": "罗盘状态异常",
    "Compass offsets too large": "罗盘偏移过大",
    "Compass and AHRS orientations do not match": "罗盘与 AHRS 安装方向不一致",
    "GPS and AHRS orientations do not match": "GPS 与 AHRS 安装方向不一致",
    "RC not calibrated": "遥控器未校准",
    "Gyros not calibrated": "陀螺仪未校准",
    "Accels not calibrated": "加速度计未校准",
    "Gyros inconsistent": "陀螺仪数据不一致",
    "Accels inconsistent": "加速度计数据不一致",
    "Need Position Estimate": "需要位置估计（定位未就绪）",
    "EKF attitude is bad": "EKF 姿态估计异常",
    "GPS horizontal pos error too large": "GPS 水平定位误差过大",
    "GPS vertical pos error too large": "GPS 垂直定位误差过大",
    "AHRS: not using configured AHRS type": "AHRS 未使用配置的类型",
    "Logging failed": "日志记录失败",
    "Check FS_THR_VALUE": "请检查遥控失控保护参数 FS_THR_VALUE",
    "Fence requires position": "地理围栏需要有效位置",
    "Motors: Check frame class and type": "电机：请检查机架类型配置",
    "Waiting for Nav Checks": "等待导航检查完成"
}

// "Arm: <body>" 的正文部分（起飞前即时检查，与 PreArm 文案常同龄但
// 前缀不同，分表维护）
var armChecks = {
    "Throttle too high": "油门过高",
    "Throttle below Failsafe": "油门低于失控保护值",
    "Hardware safety switch": "硬件安全开关未就绪",
    "Compass not healthy": "罗盘状态异常",
    "RC not neutral": "遥控器摇杆未回中",
    "Need Position Estimate": "需要位置估计（定位未就绪）",
    "EKF attitude is bad": "EKF 姿态估计异常",
    "GPS horizontal pos error too large": "GPS 水平定位误差过大",
    "GPS vertical pos error too large": "GPS 垂直定位误差过大",
    "Gyros not calibrated": "陀螺仪未校准",
    "Accels not calibrated": "加速度计未校准",
    "Check Failsafe": "请检查失控保护设置"
}

// 参数化文案（编号/数值不同，无法整句入表）
function translatePattern(text)
{
    var m = text.match(/^PreArm: Rangefinder (\d+): No data$/)
    if (m)
        return "解锁前检查：测距仪 " + m[1] + " 无数据"
    m = text.match(/^Arm: Rangefinder (\d+): No data$/)
    if (m)
        return "解锁检查：测距仪 " + m[1] + " 无数据"
    m = text.match(/^PreArm: Battery (\d+) below minimum arming voltage$/)
    if (m)
        return "解锁前检查：电池 " + m[1] + " 电压低于最低解锁阈值"
    m = text.match(/^Arm: Battery (\d+) below minimum arming voltage$/)
    if (m)
        return "解锁检查：电池 " + m[1] + " 电压低于最低解锁阈值"
    m = text.match(/^PreArm: Internal errors 0x([0-9a-fA-F]+)$/)
    if (m)
        return "解锁前检查：内部错误 0x" + m[1]
    m = text.match(/^PreArm: EKF([23]) still initialising$/)
    if (m)
        return "解锁前检查：EKF" + m[1] + " 仍在初始化"
    m = text.match(/^PreArm: GPS(?: \d+)?: Bad fix$/)
    if (m)
        return "解锁前检查：GPS 定位质量差"
    return ""
}

// 翻译一条 STATUSTEXT：命中词典返回中文，未命中原样返回（不编造）。
function translate(text)
{
    if (!text)
        return text
    var raw = String(text)
    var t = raw.trim()
    if (t === "")
        return raw

    if (exactMessages[t] !== undefined)
        return exactMessages[t]

    if (t.indexOf("PreArm: ") === 0) {
        var preBody = t.substring(8)
        if (prearmChecks[preBody] !== undefined)
            return "解锁前检查：" + prearmChecks[preBody]
    } else if (t.indexOf("Arm: ") === 0) {
        var armBody = t.substring(5)
        if (armChecks[armBody] !== undefined)
            return "解锁检查：" + armChecks[armBody]
    }

    var patterned = translatePattern(t)
    if (patterned !== "")
        return patterned
    return raw
}
