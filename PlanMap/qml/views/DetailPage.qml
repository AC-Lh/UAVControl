import QtQuick 2.12
import QtQuick.Layouts 1.12
import "../components"

// 详情页：导航坐标 / 传感器健康 / 通讯射频 三卡直览
//（2026-12-16 B2 自 main.qml 拆出至 views/，结构/绑定原样迁移）。
// 用户要求信息界面禁止滑动：三卡直挂吃满视口，行 stretchRows 均布撑高
//（maxRowHeight 封顶），窗口矮时行距收紧而不是滚动。
// host 注入（main.qml 根对象）：vehicle 状态与三个读数加工函数
//（telemetryValue / missionEtaText / rssiPercent 的单一实现在 main.qml，
// 本组件只做展示）。
GridLayout {
    id: detailCol

    property var host: null
    readonly property var vehicle: host ? host.vehicle : null

    function telemetryValue(valid, value, digits) {
        return host ? host.telemetryValue(valid, value, digits) : "—"
    }
    function missionEtaText() {
        return host ? host.missionEtaText() : "—"
    }
    function rssiPercent() {
        return host ? host.rssiPercent() : -1
    }

    Layout.fillWidth: true
    Layout.fillHeight: true
    // 3 列阈值 492 = 3×(compact 卡最小宽 156)+2×12：
    // compact 行 = 标签 60 + 单位 28 + 值 ~40 + 边距 16。
    // 原 528 在 1080p 实测档位下差 9px 落回 2 列
    //（内容卡 519），故按最小可用宽反算。
    columns: detailCol.width >= 492 ? 3 : detailCol.width >= 336 ? 2 : 1
    columnSpacing: Theme.spaceMD
    rowSpacing: Theme.spaceMD

    // ---------- 导航坐标 ----------
    // 2026-10-20 设计图定稿：详情卡改高竖卡——每卡
    // 七行、行间分隔细线（dividers）、行均布撑高
    // （stretchRows + Layout.fillHeight）。有 MAVLink
    // 源的行直绑 VehicleState（值与有效性同源，不伪装
    // 读数）；无源行按稿 "—" 占位，接通后替换绑定。
    DetailSection {
        // 显式 preferredWidth：列宽需求钉死，
        // 与行内容字号解耦（TelemetryRow 紧凑
        // 判据读父卡宽，回流链在此断开）
        Layout.preferredWidth: 160
        // 固定 fillHeight（不要改成读布局链高度
        // 的条件绑定——2026-11-18 实测
        // "detailPages.height >= detailCol.implicitHeight"
        // 判据触发 "Binding loop for fillHeight"，
        // detailPages.height 是布局链输出，row1H
        // 教训的横向翻版）。矮视口的行保护由
        // DetailSection 行 minimumHeight 固有高
        // 下限承担：行不再叠印，卡内容溢出裁底。
        Layout.fillHeight: true
        stretchRows: true
        // 大屏行距封顶（2026-11-05 layout）：
        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
        // 不触发；4K/大窗口防止 7 行被摊散
        maxRowHeight: 40
        dividers: true
        compactRows: detailCol.width >= 492
        // 状态灯（2026-11-10）：有定位解=绿；有飞控
        // 但无定位解=红；无飞控=灰（无数据不伪装）
        dotColor: vehicle
                  ? (vehicle.positionValid
                     ? Theme.success : Theme.danger)
                  : Theme.borderStrong
        title: "导航坐标"
        TelemetryRow {
            Layout.fillWidth: true
            label: "纬度 LAT"
            labelCompact: "纬度"
            value: telemetryValue(vehicle && vehicle.positionValid,
                                  vehicle ? vehicle.lat : 0,
                                  detailCol.width >= 492 ? 6 : 4)
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "经度 LON"
            labelCompact: "经度"
            value: telemetryValue(vehicle && vehicle.positionValid,
                                  vehicle ? vehicle.lon : 0,
                                  detailCol.width >= 492 ? 6 : 4)
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "UTM 投影"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "偏离航线 X-TRK"
            value: "—"
            unit: "m"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "已飞总里程"
            value: "—"
            unit: "km"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "航向对地 COG"
            labelCompact: "航向"
            value: vehicle && vehicle.positionValid
                   ? Math.round(vehicle.groundCourse) + "°" : "—"
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "任务剩余 ETA"
            labelCompact: "任务"
            hint: "到下一航点预估：目标距离 ÷ 地速；悬停/无目标不给假预估"
            value: missionEtaText()
        }
    }

    // ---- 动力电池卡已删（2026-11-10 用户要求）----
    // 电量条整合进视频区右列「电池余量」块（详情页
    // 不再有电池卡）；功率/电流/耗电量明细行与
    // 单体压差/放电倍率/电芯温升/电调转速一并退役
    //（后者本就无标准 MAVLink 源，按稿 "—" 占位）；
    // 多电池对比条迁入动力页 MotorPanel 上方。

    // ---- 飞控核心卡已迁出（2026-11-13 用户要求）----
    // 固件版本/硬件板卡/EKF3 融合状态/系统运行计时/EKF 矩阵
    // 属地面诊断信息，不随飞行扫读——统一迁入「系统设置 →
    // 飞控信息」分类（SettingsPage.qml）。恒为 "—" 的
    // 占位行（CPU/RAM/地磁/温度/黑匣子，无标准 MAVLink
    // 遥测）随卡退役，不再占详情页。详情由四卡减为三卡。

    // ---------- 传感器健康 ----------
    // 设计稿七行定稿：自检上报状态由 SYS_STATUS 聚合
    //（任一项故障即"存在故障"，不伪装"全部正常"）；
    // 双IMU一致性/加速度计零偏/双磁罗盘校验/动压差
    // 空速计/激光对地雷达无对应遥测，按稿 "—"。七行
    // 之后保留 SYS_STATUS 逐项健康列表（真实数据，
    // C++ 固定六项顺序：主陀螺仪/加速度计/罗盘/气压计/
    // GPS/RC接收机，超时后全部置"未知"）。
    DetailSection {
        Layout.preferredWidth: 160
        // 固定 fillHeight（不要改成读布局链高度
        // 的条件绑定——2026-11-18 实测
        // "detailPages.height >= detailCol.implicitHeight"
        // 判据触发 "Binding loop for fillHeight"，
        // detailPages.height 是布局链输出，row1H
        // 教训的横向翻版）。矮视口的行保护由
        // DetailSection 行 minimumHeight 固有高
        // 下限承担：行不再叠印，卡内容溢出裁底。
        Layout.fillHeight: true
        stretchRows: true
        // 大屏行距封顶（2026-11-05 layout）：
        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
        // 不触发；4K/大窗口防止 7 行被摊散
        maxRowHeight: 40
        dividers: true
        compactRows: detailCol.width >= 492
        // 状态灯：自检全正常=绿，任一项故障=红
        //（与"自检上报状态"行同判据），无自检=灰
        dotColor: {
            if (!vehicle || !vehicle.sysStatusValid)
                return Theme.borderStrong
            var list = vehicle.sensorHealth
            for (var i = 0; i < list.length; ++i)
                if (list[i].status === "故障") return Theme.danger
            return Theme.success
        }
        title: "传感器健康"
        TelemetryRow {
            Layout.fillWidth: true
            label: "自检上报状态"
            labelCompact: "自检"
            hint: "SYS_STATUS 3 秒未刷新即视为超时"
            value: {
                if (!vehicle || !vehicle.sysStatusValid) return "—"
                var list = vehicle.sensorHealth
                for (var i = 0; i < list.length; ++i)
                    if (list[i].status === "故障") return "存在故障"
                return "全部正常"
            }
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "双 IMU 一致性"
            labelCompact: "双IMU"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "加速度计零偏"
            labelCompact: "加计零偏"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "双磁罗盘校验"
            labelCompact: "磁罗盘"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "动压差空速计"
            labelCompact: "空速计"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "激光对地雷达"
            labelCompact: "激光雷达"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "机体振动水平"
            labelCompact: "振动"
            hint: "VIBRATION 三轴振动（m/s²）+ 加速度计削波累计；3 秒未刷新即视为超时"
            value: {
                if (!vehicle || !vehicle.vibrationValid) return "—"
                var v = vehicle
                var clip = v.vibrationClip0 + v.vibrationClip1 + v.vibrationClip2
                return v.vibrationX.toFixed(2) + " / "
                       + v.vibrationY.toFixed(2) + " / "
                       + v.vibrationZ.toFixed(2)
                       + " m/s² · 削波 " + clip
            }
        }
        Repeater {
            model: vehicle ? vehicle.sensorHealth : []
            delegate: RowLayout {
                Layout.fillWidth: true
                // 行高下限（2026-11-18 二次修复）：本行
                // 不是 TelemetryRow，拿不到其内置的
                // minimumHeight 绑定；矮视口被压塌时
                // 两列文字会叠印（同款坑，声明式绑定）
                Layout.minimumHeight: implicitHeight
                spacing: Theme.spacePill
                Text { text: modelData.name; font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                       Layout.preferredWidth: 64 }
                Text { text: modelData.status; font.pixelSize: Theme.fontBody
                       font.family: Theme.fontFamilyMono
                       color: modelData.status === "正常" ? Theme.success
                              : (modelData.status === "故障" ? Theme.danger : Theme.textSoft)
                       Layout.fillWidth: true }
            }
        }
    }

    // ---------- 通讯射频 ----------
    // 设计稿七行定稿（原"链路"节更名）：接收错误行走
    // RADIO_STATUS rxerrors（累计计数，不是百分比）；
    // 链路质量行用 rssiPercent（0~254 归一，不拿 0% 冒充）；
    // 遥控上行/频段信道/吞吐/RTT/图传射频无标准遥测，
    // 按稿 "—" 占位。远端 RSSI/TX 缓冲稿面没有，退役。
    DetailSection {
        Layout.preferredWidth: 160
        // 固定 fillHeight（不要改成读布局链高度
        // 的条件绑定——2026-11-18 实测
        // "detailPages.height >= detailCol.implicitHeight"
        // 判据触发 "Binding loop for fillHeight"，
        // detailPages.height 是布局链输出，row1H
        // 教训的横向翻版）。矮视口的行保护由
        // DetailSection 行 minimumHeight 固有高
        // 下限承担：行不再叠印，卡内容溢出裁底。
        Layout.fillHeight: true
        stretchRows: true
        // 大屏行距封顶（2026-11-05 layout）：
        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
        // 不触发；4K/大窗口防止 7 行被摊散
        maxRowHeight: 40
        dividers: true
        compactRows: detailCol.width >= 492
        // 状态灯：链路质量三档（≥60 稳 / ≥35 弱 /
        // 更低危险，与 LinkPanel.levelColor 同档），
        // 无 RADIO_STATUS=灰
        dotColor: {
            var p = rssiPercent()
            if (p < 0) return Theme.borderStrong
            if (p >= 60) return Theme.success
            if (p >= 35) return Theme.warning
            return Theme.danger
        }
        title: "通讯射频"
        TelemetryRow {
            Layout.fillWidth: true
            label: "遥控上行链路"
            labelCompact: "遥控上行"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "数传频段信道"
            labelCompact: "频段信道"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "数传吞吐速率"
            labelCompact: "吞吐速率"
            value: "—"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "接收错误"
            hint: "RADIO_STATUS rxerrors：累计计数，不是百分比"
            value: vehicle && vehicle.radioRxErrors >= 0
                   ? vehicle.radioRxErrors : "—"
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "往返通信延时"
            labelCompact: "往返延时"
            value: "—"
            unit: "ms"
            hideEmpty: true
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "链路质量"
            hint: "RADIO_STATUS.rssi 0~254 归一为百分比（与链路页同一算法）"
            value: rssiPercent() >= 0
                   ? rssiPercent() + " %" : "—"
            // 链路质量量级条（0~100%，与链路页"链路质量"同一真相）
            barFrac: rssiPercent() >= 0
                     ? rssiPercent() / 100.0 : -1
        }
        TelemetryRow {
            Layout.fillWidth: true
            label: "图传射频"
            value: "—"
            hideEmpty: true
        }
    }

    // 机队节已删（2026-10-20 设计图定稿：详情仅四卡）：
    // 多机切换由机群列承载，当前机信息顶栏/详情四卡都有。
}
