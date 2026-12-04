// 告警行构建单一真相（CQ-2 / P-3，2026-12-04）。
//
// 这里只产出语义行 {object, cause, consequence, action, level}，
// 文案模板由 main.qml 的 alarmLine() 统一套用；这样 JS 逻辑可以在
// QtTest 里用真实 QML 引擎实例化验证，不再依赖 main.qml 源码文本。
//
// 输入 ctx：
//   vehicle / linkState / lowPct / homeAlarmM / descentRateMps /
//   hardDescent / onGround / wasAirborne / statustext / statustextSeverity
// 顺序敏感：连接 → 电池 → 飞行/着陆（告警指纹与时间线依赖此顺序）。

function build(ctx) {
    var v = ctx.vehicle || null
    var rows = []

    var hasHeartbeat = v && v.heartbeatValid
    var hasGps = v && v.gpsValid
    var hasPosition = v && v.positionValid
    var hasBattery = v && v.batteryValid

    if (ctx.linkState === 3) {
        rows.push({
            object: "链路",
            cause: "MAVLink 丢失",
            consequence: "无法监控和控制飞机",
            action: "检查电台/天线，或点击顶栏链路文字重启",
            level: "fatal"
        })
    }
    if (hasHeartbeat && !hasGps) {
        rows.push({
            object: "GPS",
            cause: "数据无效或超时",
            consequence: "定位/返航不可用",
            action: "等待 3D 定位恢复后再起飞",
            level: "warn"
        })
    }
    if (hasHeartbeat && !hasPosition) {
        rows.push({
            object: "位置",
            cause: "数据无效或超时",
            consequence: "无法导航和返航",
            action: "等待定位恢复，暂缓起飞",
            level: "warn"
        })
    }

    var lowPct = ctx.batteryLowPct
    var lowBattery = hasBattery && v.batteryRemaining >= 0 && v.batteryRemaining < lowPct
    var lowBatteryPct = lowBattery ? v.batteryRemaining : -1
    if (v) {
        var batts = v.batteries || []
        for (var bi = 0; bi < batts.length && !lowBattery; ++bi) {
            var batt = batts[bi]
            lowBattery = batt.remainingValid && batt.remaining < lowPct
            if (lowBattery)
                lowBatteryPct = batt.remaining
        }
    }
    if (lowBattery) {
        rows.push({
            object: "电池",
            cause: lowBatteryPct >= 0
                ? "剩余 " + lowBatteryPct + "%，低于 " + lowPct + "% 告警线"
                : "剩余电量低于 " + lowPct + "% 告警线",
            consequence: "续航不足",
            action: "尽快返航/降落并更换电池",
            level: "fatal"
        })
    }

    var homeAlarmM = ctx.homeAlarmM || 0
    if (v && v.armed && v.homeNavigationValid && homeAlarmM > 0
            && v.homeDistance > homeAlarmM) {
        rows.push({
            object: "Home 距离",
            cause: "距 Home " + Math.round(v.homeDistance)
                + " m，超过提醒线 " + homeAlarmM + " m",
            consequence: "返航余量下降",
            action: "确认返航点与链路余量，必要时返航",
            level: "warn"
        })
    }

    if (v && v.attitudeReceived && !v.attitudeValid) {
        rows.push({
            object: "姿态",
            cause: "数据超时",
            consequence: "无法判断飞行姿态",
            action: "悬停/切定点并检查飞控",
            level: "fatal"
        })
    }

    var stSeverity = ctx.statustextSeverity
    if (v && ctx.statustext && stSeverity <= 4) {
        rows.push({
            object: "飞控",
            cause: ctx.statustext,
            consequence: stSeverity <= 2 ? "飞行中必须立即处置"
                                         : "解锁/起飞可能被拒绝",
            action: stSeverity <= 2 ? "必要时立即返航或降落"
                                    : "按提示检查后再操作",
            level: stSeverity <= 2 ? "fatal" : "warn"
        })
    }

    var descentLimit = ctx.descentRateMps || 2
    if (ctx.hardDescent) {
        rows.push({
            object: "着陆",
            cause: (v && v.navigationValid)
                ? "下降率 " + Math.abs(v.climbRate).toFixed(1)
                  + " m/s 超过 " + descentLimit + " m/s"
                : "下降率超过 " + descentLimit + " m/s",
            consequence: "存在硬着陆风险",
            action: "减小下降率或复飞",
            level: "fatal"
        })
    }
    if (ctx.onGround && v && v.armed && ctx.wasAirborne) {
        rows.push({
            object: "着陆",
            cause: "已接地但未上锁",
            consequence: "桨叶仍可能转动",
            action: "立即上锁",
            level: "warn"
        })
    }
    return rows
}
