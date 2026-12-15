#include "vehiclestate.h"

#include <QtGlobal>
#include <QVariant>
#include <QtMath>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {

// 球面距离（米）：Home 距离与轨迹去重共用同一实现（2026-12-02 审查 S-39）
double haversineMeters(double lat1Deg, double lon1Deg,
                       double lat2Deg, double lon2Deg)
{
    constexpr double kEarthRadiusM = 6371000.0;
    const double lat1 = qDegreesToRadians(lat1Deg);
    const double lat2 = qDegreesToRadians(lat2Deg);
    const double dLat = lat2 - lat1;
    const double dLon = qDegreesToRadians(lon2Deg - lon1Deg);
    const double sinLatHalf = std::sin(dLat / 2.0);
    const double sinLonHalf = std::sin(dLon / 2.0);
    const double a = sinLatHalf * sinLatHalf
        + std::cos(lat1) * std::cos(lat2) * sinLonHalf * sinLonHalf;
    return kEarthRadiusM * 2.0 * std::atan2(std::sqrt(a), std::sqrt(1.0 - a));
}

// 过期判据统一入口（S-38）：valid && 计时器有效 && 超时
bool staleExpired(const QElapsedTimer &age, bool valid, int timeoutMs)
{
    return valid && age.isValid() && age.elapsed() > timeoutMs;
}

// 稳定传感器顺序：UI 与测试都依赖此排列
struct SensorHealthBit {
    quint32 bit;
    const char *name;
};

const SensorHealthBit kSensorHealthBits[] = {
    {MAV_SYS_STATUS_SENSOR_3D_GYRO, "主陀螺仪"},
    {MAV_SYS_STATUS_SENSOR_3D_ACCEL, "加速度计"},
    {MAV_SYS_STATUS_SENSOR_3D_MAG, "罗盘"},
    {MAV_SYS_STATUS_SENSOR_ABSOLUTE_PRESSURE, "气压计"},
    {MAV_SYS_STATUS_SENSOR_GPS, "GPS"},
    {MAV_SYS_STATUS_SENSOR_RC_RECEIVER, "RC接收机"},
};

double radiansToDegrees(float value)
{
    return static_cast<double>(value) * 180.0 / 3.14159265358979323846;
}

// AUTOPILOT_VERSION.flight_custom_version（8 字节）→ 可读 git hash 文本。
// git hash 按 ASCII 字符串显示（QGC/Mission Planner 同款约定）；飞控不发
// ASCII 而发原始字节时会出现不可打印字符——回退 hex 串，保证任何实现对人都可读。
QString firmwareHashText(const uint8_t *bytes)
{
    QString hash = QString::fromLatin1(reinterpret_cast<const char *>(bytes), 8);
    bool printable = !hash.isEmpty();
    for (const QChar ch : hash) {
        if (ch.unicode() < 0x20 || ch.unicode() > 0x7E) {
            printable = false;
            break;
        }
    }
    if (printable) {
        return hash;
    }
    hash.clear();
    for (int i = 0; i < 8; ++i) {
        hash += QStringLiteral("%1").arg(bytes[i], 2, 16, QLatin1Char('0'));
    }
    return hash;
}

double normalizedHeading(double heading)
{
    // std::fmod 对任意大的有限值都是 O(1)。旧实现 while 循环在畸形 ATTITUDE 包
    // （yaw≈3e38 弧度 → 度数≈1.7e40）下要做 ~1e37 次减法，事件循环直接挂死。
    // 非有限输入（NaN/±Inf）返回 0 作纵深防御：ATTITUDE 分支已在源头整包拒绝
    // 非有限值，其余调用点都是有界整型或 atan2 有界输出，正常不会走到这里。
    if (!qIsFinite(heading)) {
        return 0.0;
    }
    heading = std::fmod(heading, 360.0);
    if (heading < 0.0) {
        heading += 360.0;
    }
    return heading;
}

} // namespace

VehicleState::VehicleState(QObject *parent)
    : QObject(parent)
{
    m_flightTicker.setInterval(1000);
    connect(&m_flightTicker, &QTimer::timeout, this, [this]() {
        if (m_flightTimerActive)
            emit flightTimeChanged();
    });
    m_flightTicker.start();
}

VehicleState::VehicleState(quint8 sysid, QObject *parent)
    : QObject(parent)
    , m_sysid(sysid)
{
    m_flightTicker.setInterval(1000);
    connect(&m_flightTicker, &QTimer::timeout, this, [this]() {
        if (m_flightTimerActive)
            emit flightTimeChanged();
    });
    m_flightTicker.start();
}

namespace {

// 飞行模式单一权威表（S-15）：flightModeName / customModeForName 与全部
// 控制类共用。ArduCopter custom_mode 数值来自 SITL 实测映射。
struct FlightModeEntry {
    const char *name;
    quint32 customMode;
};

const FlightModeEntry kFlightModes[] = {
    { "STABILIZE",    0 },
    { "ACRO",         1 },
    { "ALT_HOLD",     2 },
    { "AUTO",         3 },
    { "GUIDED",       4 },
    { "LOITER",       5 },
    { "RTL",          6 },
    { "CIRCLE",       7 },
    { "LAND",         9 },
    { "POSHOLD",     16 },
    { "BRAKE",       17 },
    { "THROW",       18 },
    { "AVOID_ADSB",  19 },
    { "GUIDED_NOGPS", 20 },
    { "SMART_RTL",   21 },
    { "FLOWHOLD",    22 },
    { "FOLLOW",      23 },
    { "ZIGZAG",      24 },
    { "SYSTEMID",    25 },
    { "AUTOTUNE",    26 }
};

constexpr quint32 kUnknownMode = 0xFFFFFFFFu;

} // namespace

QString VehicleState::flightModeName(quint32 customMode)
{
    for (const FlightModeEntry &entry : kFlightModes) {
        if (entry.customMode == customMode) {
            return QString::fromLatin1(entry.name);
        }
    }
    return QStringLiteral("MODE %1").arg(customMode);
}

quint32 VehicleState::customModeForName(const QString &name)
{
    for (const FlightModeEntry &entry : kFlightModes) {
        if (name.compare(QLatin1String(entry.name), Qt::CaseInsensitive) == 0) {
            return entry.customMode;
        }
    }
    return kUnknownMode;
}

void VehicleState::setStaleTimeoutMs(int timeoutMs)
{
    m_staleTimeoutMs = qMax(1, timeoutMs);
}

void VehicleState::updateIdentity(const mavlink_message_t &msg)
{
    bool changed = false;
    // sysid 仍跟随报文（注册表按 sysid 建对象，单测也从默认 0 学习首包）。
    if (m_sysid != msg.sysid) {
        m_sysid = msg.sysid;
        changed = true;
    }
    // compid 只认"飞控心跳"：同一 sysid 下云台/相机/机载计算机各用自己的
    // compid 发报文。若跟随任意报文更新，控制指令会发往错误组件，而飞控
    // 的 COMMAND_ACK（compid=1）又被 fromTarget 过滤掉——表现为指令随机
    // "发不出去/永远超时"（2026-12-09 功能审查）。
    if (msg.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
        const uint8_t autopilot = mavlink_msg_heartbeat_get_autopilot(&msg);
        if (autopilot != MAV_AUTOPILOT_INVALID && m_componentId != msg.compid) {
            m_componentId = msg.compid;
            changed = true;
        }
    }
    if (changed) {
        emit identityChanged();
    }
}

void VehicleState::handleMessage(const mavlink_message_t &msg)
{
    updateIdentity(msg);

    switch (msg.msgid) {
    case MAVLINK_MSG_ID_HEARTBEAT:            handleHeartbeat(msg); break;
    case MAVLINK_MSG_ID_ATTITUDE:             handleAttitude(msg); break;
    case MAVLINK_MSG_ID_VFR_HUD:              handleVfrHud(msg); break;
    case MAVLINK_MSG_ID_GLOBAL_POSITION_INT:  handleGlobalPositionInt(msg); break;
    case MAVLINK_MSG_ID_GPS_RAW_INT:          handleGpsRawInt(msg); break;
    case MAVLINK_MSG_ID_SYS_STATUS:           handleSysStatus(msg); break;
    case MAVLINK_MSG_ID_RADIO_STATUS:         handleRadioStatus(msg); break;
    case MAVLINK_MSG_ID_EKF_STATUS_REPORT:    handleEkfStatusReport(msg); break;
    case MAVLINK_MSG_ID_FLIGHT_INFORMATION:   handleFlightInformation(msg); break;
    case MAVLINK_MSG_ID_BATTERY_STATUS:       handleBatteryStatus(msg); break;
    case MAVLINK_MSG_ID_MISSION_CURRENT:      handleMissionCurrent(msg); break;
    case MAVLINK_MSG_ID_NAV_CONTROLLER_OUTPUT: handleNavControllerOutput(msg); break;
    case MAVLINK_MSG_ID_SERVO_OUTPUT_RAW:     handleServoOutputRaw(msg); break;
    case MAVLINK_MSG_ID_ESC_TELEMETRY_1_TO_4: handleEscTelemetry(msg); break;
    case MAVLINK_MSG_ID_VIBRATION:            handleVibration(msg); break;
    case MAVLINK_MSG_ID_HOME_POSITION:        handleHomePosition(msg); break;
    case MAVLINK_MSG_ID_EXTENDED_SYS_STATE:   handleExtendedSysState(msg); break;
    case MAVLINK_MSG_ID_STATUSTEXT:           handleStatustext(msg); break;
    case MAVLINK_MSG_ID_AUTOPILOT_VERSION:    handleAutopilotVersion(msg); break;
    default:
        break;
    }
}

void VehicleState::handleHeartbeat(const mavlink_message_t &msg)
{
    mavlink_heartbeat_t hb{};
    mavlink_msg_heartbeat_decode(&msg, &hb);
    const bool wasArmed = m_armed;
    m_vehicleType = hb.type;
    m_autopilotType = hb.autopilot;
    m_customMode = hb.custom_mode;
    m_flightMode = flightModeName(hb.custom_mode);
    m_armed = (hb.base_mode & MAV_MODE_FLAG_SAFETY_ARMED) != 0;
    // 无飞控起飞基准时，用解锁沿启动地面站观测计时，上锁沿固定时长
    if (!m_hasTakeoffReference) {
        if (m_armed && !wasArmed) {
            // 解锁沿：轨迹清空重新累积 —— 轨迹语义 = 本次飞行，
            // 与"上一次飞行"的轨迹不混在一条线上
            if (!m_trail.isEmpty()) {
                m_trail.clear();
                emit trailChanged();
            }
            m_flightTimeSource = QStringLiteral("ground_station_armed");
            m_flightBaseSeconds = 0.0;
            m_flightTimer.start();
            m_flightTimerActive = true;
            m_flightTimeValid = true;
            emit flightTimeChanged();
        } else if (!m_armed && wasArmed && m_flightTimerActive) {
            m_flightBaseSeconds += m_flightTimer.elapsed() / 1000.0;
            m_flightTimerActive = false;
            emit flightTimeChanged();
        }
    }
    m_heartbeatAge.start();
    if (!m_heartbeatValid) {
        m_heartbeatValid = true;
        emit heartbeatValidChanged();
    }
    emit heartbeatChanged();
}

void VehicleState::handleAttitude(const mavlink_message_t &msg)
{
    mavlink_attitude_t attitude{};
    mavlink_msg_attitude_decode(&msg, &attitude);
    // 畸形包防御：任一分量 NaN/Inf 说明数据不可信，整包丢弃——
    // 不部分更新（避免渲染出混合姿态），也不推进有效性计时。
    if (!qIsFinite(attitude.roll) || !qIsFinite(attitude.pitch)
            || !qIsFinite(attitude.yaw)) {
        return;
    }
    m_roll = radiansToDegrees(attitude.roll);
    m_pitch = radiansToDegrees(attitude.pitch);
    m_yaw = normalizedHeading(radiansToDegrees(attitude.yaw));
    // 偏航角速度同包直取（rad/s → 度/秒），设计稿 ATT 卡"偏航速率"消费
    m_yawSpeed = radiansToDegrees(attitude.yawspeed);
    m_attitudeReceived = true;
    m_attitudeAge.start();
    if (!m_attitudeValid) {
        m_attitudeValid = true;
        emit attitudeValidChanged();
    }
    emit attitudeChanged();
}

void VehicleState::handleVfrHud(const mavlink_message_t &msg)
{
    mavlink_vfr_hud_t hud{};
    mavlink_msg_vfr_hud_decode(&msg, &hud);
    // 畸形包防御（与 ATTITUDE 分支同族）：四个线上 float 任一 NaN/Inf
    // 说明数据不可信，整包丢弃——不部分更新（避免高度/速度混入 NaN
    // 扩散到曲线样本与压降速率），也不推进有效性计时。
    // heading 是 int16、throttle 是 uint16，有界整型无需校验。
    if (!qIsFinite(hud.airspeed) || !qIsFinite(hud.groundspeed)
            || !qIsFinite(hud.alt) || !qIsFinite(hud.climb)) {
        return;
    }
    m_heading = normalizedHeading(hud.heading);
    m_groundSpeed = hud.groundspeed;
    // 空速：固定翼/带空速计的机型上报，多旋翼常为 0——如实透传，
    // 有效性由 navigationValid 统一门控（设计稿 ASPD 卡/竖条消费）
    m_airspeed = hud.airspeed;
    m_throttle = hud.throttle;
    m_altitude = hud.alt;
    m_climbRate = hud.climb;
    m_navigationAge.start();
    if (!m_navigationValid) {
        m_navigationValid = true;
        emit navigationValidChanged();
    }
    // 油门有效位独立于 navigationValid：GLOBAL_POSITION_INT 只点
    // 导航位，油门唯一来源是 VFR_HUD——飞控不发 HUD 时油门柱必须
    // 显示"无数据"而非假 0%（真实状态优先）
    m_throttleAge.start();
    if (!m_throttleValid) {
        m_throttleValid = true;
        emit throttleValidChanged();
    }
    emit navigationChanged();
}

void VehicleState::handleGlobalPositionInt(const mavlink_message_t &msg)
{
    mavlink_global_position_int_t position{};
    mavlink_msg_global_position_int_decode(&msg, &position);
    // 零坐标哨兵整包拒绝（排查轮 B1）：固件无 GPS/EKF 原点时发
    // lat=lon=0 表示"未知全局位置"。不拒绝会把 (0,0) 画上地图、
    // 污染飞行轨迹并误导 home 导航。线上坐标是 1e7 定点整型，
    // 哨兵是精确的双零；唯一误伤是几内亚湾那一个点，可接受。
    if (position.lat == 0 && position.lon == 0) {
        return;
    }
    m_lat = position.lat / 1.0e7;
    m_lon = position.lon / 1.0e7;
    m_altRel = position.relative_alt / 1000.0;
    m_altMsl = position.alt / 1000.0;
    m_altitude = m_altMsl;
    m_groundSpeed = std::sqrt(static_cast<double>(position.vx) * position.vx
                              + static_cast<double>(position.vy) * position.vy)
        / 100.0;
    m_climbRate = -position.vz / 100.0;
    if (position.hdg != UINT16_MAX) {
        m_heading = normalizedHeading(position.hdg / 100.0);
        m_groundCourse = qRound(m_heading);
    }
    m_navigationAge.start();
    if (!m_navigationValid) {
        m_navigationValid = true;
        emit navigationValidChanged();
    }
    m_positionAge.start();
    if (!m_positionValid) {
        m_positionValid = true;
        emit positionValidChanged();
    }
    appendTrailPoint(m_lat, m_lon);
    emit positionChanged();
    emit navigationChanged();
    updateHomeNavigation();
}

void VehicleState::handleGpsRawInt(const mavlink_message_t &msg)
{
    mavlink_gps_raw_int_t gps{};
    mavlink_msg_gps_raw_int_decode(&msg, &gps);
    m_gpsFixType = gps.fix_type;
    m_satellitesVisible = gps.satellites_visible;
    // eph 缺失时保持旧值由 hdopValid 门禁，不写 0
    const bool hdopValid = gps.eph != UINT16_MAX;
    if (hdopValid) {
        m_hdop = gps.eph / 100.0;
    }
    m_hdopValid = hdopValid;
    m_gpsAge.start();
    // fix_type ≥ 3（3D fix）才判有效（2026-10-26 评审 M4）：ArduCopter
    // 解锁需要 3D fix + EKF 收敛，2D fix 判有效会出现"UI 说 GPS 有效、
    // arm 被飞控拒"的矛盾——UI 门禁必须不松于飞控实际要求
    const bool valid = gps.fix_type >= 3;
    if (valid != m_gpsValid) {
        m_gpsValid = valid;
        emit gpsValidChanged();
    }
    emit gpsChanged();
}

void VehicleState::handleSysStatus(const mavlink_message_t &msg)
{
    mavlink_sys_status_t status{};
    mavlink_msg_sys_status_decode(&msg, &status);
    m_sysVoltageValid = status.voltage_battery != UINT16_MAX;
    if (m_sysVoltageValid) {
        m_batteryVoltage = status.voltage_battery / 1000.0;
    }
    m_sysCurrentValid = status.current_battery != -1;
    if (m_sysCurrentValid) {
        m_batteryCurrent = status.current_battery / 100.0;  // cA → A
    }
    m_sysRemainingValid = status.battery_remaining >= 0;
    if (m_sysRemainingValid) {
        m_batteryRemaining = status.battery_remaining;
    }
    m_batteryAge.start();
    const bool valid = status.voltage_battery != UINT16_MAX
        || status.current_battery != -1
        || status.battery_remaining >= 0;
    if (valid != m_batteryValid) {
        m_batteryValid = valid;
        emit batteryValidChanged();
    }
    emit batteryChanged();
    // batteries() 在尚无 BATTERY_STATUS 时由上面三个字段合成回退项，
    // 字段更新必须同步通知列表；BATTERY_STATUS 到达后由该分支负责，
    // 这里不再重复发（2026-12-02 审查 S-12）
    if (!m_batteryStatusSeen) {
        emit batteriesChanged();
    }
    // 传感器健康位图：present/enabled/health 三张位图各解释一种状态
    updateSensorHealth(status.onboard_control_sensors_present,
                       status.onboard_control_sensors_enabled,
                       status.onboard_control_sensors_health);
    m_sysStatusAge.start();
    m_sysStatusValid = true;
    emit sysStatusChanged();
}

void VehicleState::handleRadioStatus(const mavlink_message_t &msg)
{
    mavlink_radio_status_t radio{};
    mavlink_msg_radio_status_decode(&msg, &radio);
    // 协议约定 255 = 无效/未知，属性以 -1 表达，QML 据此显示无数据
    const auto toInt = [](quint8 value) {
        return value == UINT8_MAX ? -1 : static_cast<int>(value);
    };
    m_radioRssi = toInt(radio.rssi);
    m_radioRemoteRssi = toInt(radio.remrssi);
    m_radioTxBuffer = toInt(radio.txbuf);
    m_radioNoise = toInt(radio.noise);
    m_radioRemoteNoise = toInt(radio.remnoise);
    m_radioRxErrors = radio.rxerrors;
    m_radioFixedErrors = radio.fixed;
    m_radioStatusAge.start();
    m_radioStatusValid = true;
    emit radioStatusChanged();
}

void VehicleState::handleEkfStatusReport(const mavlink_message_t &msg)
{
    mavlink_ekf_status_report_t ekf{};
    mavlink_msg_ekf_status_report_decode(&msg, &ekf);
    m_ekfStatusFlags = ekf.flags;
    m_ekfStatusAge.start();
    m_ekfStatusValid = true;
    emit ekfStatusChanged();
}

void VehicleState::handleFlightInformation(const mavlink_message_t &msg)
{
    mavlink_flight_information_t flight{};
    mavlink_msg_flight_information_decode(&msg, &flight);
    // 起飞计数非零才有意义；arming/takeoff_time_utc 为自启动微秒，landing_time 为自启动毫秒
    if (flight.takeoff_time_utc != 0) {
        m_hasTakeoffReference = true;
        m_flightTimeSource = QStringLiteral("flight_information");
        if (flight.landing_time != 0) {
            m_flightBaseSeconds =
                (static_cast<double>(flight.landing_time) * 1000.0
                 - static_cast<double>(flight.takeoff_time_utc)) / 1.0e6;
            m_flightTimerActive = false;
        } else {
            m_flightBaseSeconds =
                (static_cast<double>(flight.time_boot_ms) * 1000.0
                 - static_cast<double>(flight.takeoff_time_utc)) / 1.0e6;
            m_flightTimer.start();
            m_flightTimerActive = true;
        }
        m_flightTimeValid = true;
        emit flightTimeChanged();
    }
}

void VehicleState::handleBatteryStatus(const mavlink_message_t &msg)
{
    mavlink_battery_status_t battery{};
    mavlink_msg_battery_status_decode(&msg, &battery);
    m_batteryStatusSeen = true;
    BatteryRecord *rec = batteryRecordById(battery.id);
    if (!rec) {
        return;
    }
    QVariantList cells;
    updateBatteryRecord(rec, battery, &cells);
    // 单电池便捷属性保持兼容（跟随本消息，电流 cA→A）
    if (rec->voltageValid) {
        m_batteryCellCount = cells.size();
        m_batteryVoltage = rec->voltage;
    }
    if (rec->currentValid) {
        m_batteryCurrent = rec->current;
    }
    if (rec->remainingValid) {
        m_batteryRemaining = rec->remaining;
    }
    m_batteryAge.start();
    if (rec->valid != m_batteryValid) {
        m_batteryValid = rec->valid;
        emit batteryValidChanged();
    }
    emit batteryChanged();
    emit batteriesChanged();
}

// 单条 BATTERY_STATUS → 电池记录（逐电池分存）。cells 同时回传给调用方，
// 用于维护单电池便捷属性里的电芯数。
void VehicleState::updateBatteryRecord(BatteryRecord *rec,
                                       const mavlink_battery_status_t &battery,
                                       QVariantList *cells)
{
    double millivolts = 0.0;
    for (int i = 0; i < 10; ++i) {
        if (battery.voltages[i] != 0 && battery.voltages[i] != UINT16_MAX) {
            cells->append(battery.voltages[i] / 1000.0);
            millivolts += battery.voltages[i];
        }
    }
    if (!cells->isEmpty()) {
        rec->cellVoltages = *cells;
        rec->voltage = millivolts / 1000.0;
        rec->voltageValid = true;
    }
    if (battery.current_battery != -1) {
        rec->current = battery.current_battery / 100.0;  // cA → A
        rec->currentValid = true;
    }
    if (battery.battery_remaining >= 0) {
        rec->remaining = battery.battery_remaining;
        rec->remainingValid = true;
    }
    if (battery.current_consumed != -1) {
        rec->consumedMah = battery.current_consumed;
        rec->consumedValid = true;
    }
    rec->age.start();
    rec->valid = rec->voltageValid || rec->currentValid
        || rec->remainingValid || rec->consumedValid;
}

void VehicleState::handleMissionCurrent(const mavlink_message_t &msg)
{
    mavlink_mission_current_t mission{};
    mavlink_msg_mission_current_decode(&msg, &mission);
    // 协议约定 total: UINT16_MAX 表示车上无任务；seq=0 且 total 未知视为未报告任务
    const bool hasMission = !(mission.seq == 0 && mission.total == UINT16_MAX);
    m_currentWaypoint = mission.seq;
    m_missionTotal = mission.total == UINT16_MAX ? -1 : static_cast<int>(mission.total);
    m_missionCurrentAge.start();
    m_missionCurrentValid = hasMission;
    emit missionChanged();
}

void VehicleState::handleNavControllerOutput(const mavlink_message_t &msg)
{
    mavlink_nav_controller_output_t nav{};
    mavlink_msg_nav_controller_output_decode(&msg, &nav);
    m_targetDistance = nav.wp_dist;
    m_targetBearing = normalizedHeading(static_cast<double>(nav.target_bearing));
    m_navigationTargetAge.start();
    m_navigationTargetValid = true;
    emit navigationTargetChanged();
}

void VehicleState::handleServoOutputRaw(const mavlink_message_t &msg)
{
    // 输出通道 PWM（μs）。只收 port=0（MAIN out）——四旋翼电机在主
    // 输出 1-4；AUX（port=1）是云台/灯光等外设，混入会顶掉电机读数。
    // 未配置通道报 0 → pwmValid=false，UI 显示 "—" 不伪装。
    mavlink_servo_output_raw_t servo{};
    mavlink_msg_servo_output_raw_decode(&msg, &servo);
    if (servo.port == 0) {
        const quint16 raws[kMotorCount] = {
            servo.servo1_raw, servo.servo2_raw,
            servo.servo3_raw, servo.servo4_raw
        };
        for (int i = 0; i < kMotorCount; ++i) {
            m_motors[i].pwmUs = raws[i];
            m_motors[i].pwmValid = raws[i] > 0;
        }
        m_pwmSeen = true;
        m_pwmAge.start();
        updateMotors();
    }
}

void VehicleState::handleEscTelemetry(const mavlink_message_t &msg)
{
    // 电调遥测：一条消息覆盖 ESC 1-4（rpm 为 eRPM，0 = 停转合法读数；
    // 温度 uint8 摄氏、0 = 无传感器/未上报不伪装；电流 cA → A 与电池
    // 同惯例）。只有 ESC 1-4 窗口；5-8 变体（多机架）当前机型用不到。
    mavlink_esc_telemetry_1_to_4_t esc{};
    mavlink_msg_esc_telemetry_1_to_4_decode(&msg, &esc);
    for (int i = 0; i < kMotorCount; ++i) {
        m_motors[i].rpm = esc.rpm[i];
        m_motors[i].rpmValid = true;
        m_motors[i].tempC = esc.temperature[i];
        m_motors[i].tempValid = esc.temperature[i] > 0;
        m_motors[i].currentA = esc.current[i] / 100.0;
        m_motors[i].currentValid = true;
    }
    m_escSeen = true;
    m_escAge.start();
    updateMotors();
}

void VehicleState::handleVibration(const mavlink_message_t &msg)
{
    // 机体振动（L3）：三轴水平（m/s²）+ 三轴加速度计削波累计。float
    // 原值非有限（NaN/Inf）整包拒绝——与姿态/HUD 防御同规；削波计数
    // 是累计值（单调不减），UI 直读原值不做差分估算（真实状态优先）。
    mavlink_vibration_t vibration{};
    mavlink_msg_vibration_decode(&msg, &vibration);
    if (!qIsFinite(vibration.vibration_x)
        || !qIsFinite(vibration.vibration_y)
        || !qIsFinite(vibration.vibration_z)) {
        return;
    }
    m_vibrationX = vibration.vibration_x;
    m_vibrationY = vibration.vibration_y;
    m_vibrationZ = vibration.vibration_z;
    m_vibrationClip0 = vibration.clipping_0;
    m_vibrationClip1 = vibration.clipping_1;
    m_vibrationClip2 = vibration.clipping_2;
    m_vibrationAge.start();
    m_vibrationValid = true;
    emit vibrationChanged();
}

void VehicleState::handleHomePosition(const mavlink_message_t &msg)
{
    mavlink_home_position_t home{};
    mavlink_msg_home_position_decode(&msg, &home);
    // 零坐标哨兵整包拒绝（2026-10-26 第二轮评审 M2）：ArduPilot 无
    // EKF 原点时 home=(0,0)。不拒绝会置 homeValid=true 放行 RTL 门禁，
    // 把"返航到几内亚湾"伪装成有效操作。与 GLOBAL_POSITION_INT 的
    // B1 哨兵同款防御；唯一误伤是几内亚湾那一个点，可接受。
    if (home.latitude == 0 && home.longitude == 0) {
        return;
    }
    m_homeLat = home.latitude / 1.0e7;
    m_homeLon = home.longitude / 1.0e7;
    m_homeValid = true;
    emit homeChanged();
    updateHomeNavigation();
}

void VehicleState::handleExtendedSysState(const mavlink_message_t &msg)
{
    mavlink_extended_sys_state_t extended{};
    mavlink_msg_extended_sys_state_decode(&msg, &extended);
    m_landedState = extended.landed_state;
    m_landedStateValid = extended.landed_state != MAV_LANDED_STATE_UNDEFINED;
    m_landedStateAge.start();
    emit landedStateChanged();
}

void VehicleState::handleStatustext(const mavlink_message_t &msg)
{
    mavlink_statustext_t statusText{};
    mavlink_msg_statustext_decode(&msg, &statusText);
    char buffer[MAVLINK_MSG_STATUSTEXT_FIELD_TEXT_LEN + 1] = {};
    std::memcpy(buffer, statusText.text, MAVLINK_MSG_STATUSTEXT_FIELD_TEXT_LEN);
    m_lastStatustext = QString::fromUtf8(buffer).trimmed();
    m_statustextSeverity = statusText.severity;
    // 历史环形缓冲（M5）：PreArm 连发多条时保留前因，空文本不记
    //（占位/心跳性空包没有信息量）
    if (!m_lastStatustext.isEmpty()) {
        m_statustextHistory.append(
            StatustextRecord{m_lastStatustext, m_statustextSeverity});
        while (m_statustextHistory.size() > kMaxStatustextHistory) {
            m_statustextHistory.removeFirst();
        }
    }
    emit statustextChanged();
}

void VehicleState::handleAutopilotVersion(const mavlink_message_t &msg)
{
    // 固件识别（详情页"飞控核心"卡数据源）。
    // flight_sw_version 是 v2 编码 major<<24|minor<<16|patch<<8|type：
    // ArduPilot 实发即此序（GCS_MAVLINK send_autopilot_version）；
    // type 为发布档（0=dev 1=alpha 2=beta 3=rc 4=official），official
    // 不加后缀，其余以 -dev/-alpha/-beta/-rc 附在版本号后。
    mavlink_autopilot_version_t av{};
    mavlink_msg_autopilot_version_decode(&msg, &av);
    const int major = static_cast<int>((av.flight_sw_version >> 24) & 0xFF);
    const int minor = static_cast<int>((av.flight_sw_version >> 16) & 0xFF);
    const int patch = static_cast<int>((av.flight_sw_version >> 8) & 0xFF);
    const int type = static_cast<int>(av.flight_sw_version & 0xFF);
    static const char *kTypeSuffix[] = { "-dev", "-alpha", "-beta", "-rc" };
    m_firmwareVersion = QStringLiteral("%1.%2.%3")
                            .arg(major).arg(minor).arg(patch);
    if (type >= 0 && type < 4) {
        m_firmwareVersion += QLatin1String(kTypeSuffix[type]);
    }
    m_firmwareGitHash = firmwareHashText(av.flight_custom_version);
    m_boardVersion = static_cast<int>(av.board_version);
    if (!m_firmwareValid) {
        m_firmwareValid = true;
    }
    emit firmwareChanged();
}

void VehicleState::markAttitudeStale()
{
    if (!m_attitudeValid) {
        return;
    }
    m_attitudeValid = false;
    emit attitudeValidChanged();
    emit attitudeChanged();
}

void VehicleState::updateHomeNavigation()
{
    const bool valid = m_homeValid && m_positionValid;
    // 必须在赋值前取旧值：先写 m_homeNavigationValid 再比较会让翻转判据恒假，
    // 位置失效后 homeNavigationChanged 永不发射，Home 卡停留在旧读数
    const bool wasValid = m_homeNavigationValid;
    double distance = m_homeDistance;
    double bearing = m_homeBearing;
    if (valid) {
        // 球面 haversine（共用 haversineMeters）；方位角 atan2 归一化到 [0, 360)
        distance = haversineMeters(m_homeLat, m_homeLon, m_lat, m_lon);
        const double lat1 = qDegreesToRadians(m_homeLat);
        const double lat2 = qDegreesToRadians(m_lat);
        const double dLon = qDegreesToRadians(m_lon - m_homeLon);
        const double y = std::sin(dLon) * std::cos(lat2);
        const double x = std::cos(lat1) * std::sin(lat2)
            - std::sin(lat1) * std::cos(lat2) * std::cos(dLon);
        bearing = normalizedHeading(
            std::atan2(y, x) * 180.0 / 3.14159265358979323846);
    }
    // 缺少有效 Home 或位置时结果保持无效，distance/bearing 保留旧值由 valid 门禁
    m_homeNavigationValid = valid;
    // 变化检测：GLOBAL_POSITION_INT 典型 10Hz+，悬停时距离/方位几乎不变，
    // 无条件 emit 会让 QML 指北针绑定每秒重算十次。valid 翻转必发；
    // valid 期间距离 0.1m / 方位 0.5° 阈值内视为未变
    const double dBearing = std::abs(bearing - m_homeBearing);
    const bool changed = wasValid != valid
        || (valid && (std::abs(distance - m_homeDistance) > 0.1
                      || qMin(dBearing, 360.0 - dBearing) > 0.5));
    if (changed) {
        m_homeDistance = distance;
        m_homeBearing = bearing;
        emit homeNavigationChanged();
    }
}

void VehicleState::clearTrail()
{
    if (m_trail.isEmpty()) {
        return;
    }
    m_trail.clear();
    emit trailChanged();
}

void VehicleState::appendTrailPoint(double lat, double lon)
{
    // 与上一点几乎重合（< 0.3 m）不追加：SITL/悬停时位置有微小抖动，
    // 不设阈值会让静止目标把缓冲灌满低价值点。
    if (!m_trail.isEmpty()) {
        const QVariantMap last = m_trail.last().toMap();
        const double distanceM = haversineMeters(
            last.value(QStringLiteral("lat")).toDouble(),
            last.value(QStringLiteral("lon")).toDouble(), lat, lon);
        if (distanceM < 0.3) {
            return;
        }
    }

    QVariantMap point;
    point.insert(QStringLiteral("lat"), lat);
    point.insert(QStringLiteral("lon"), lon);
    m_trail.append(point);
    while (m_trail.size() > kMaxTrailPoints) {
        m_trail.removeFirst();   // 环形语义：丢最旧
    }
    emit trailChanged();
}

void VehicleState::markPositionStale()
{
    if (!m_positionValid) {
        return;
    }
    m_positionValid = false;
    emit positionValidChanged();
    emit positionChanged();
    updateHomeNavigation();
}

void VehicleState::markHeartbeatStale()
{
    if (!m_heartbeatValid) {
        return;
    }
    m_heartbeatValid = false;
    m_flightMode = QStringLiteral("—");
    emit heartbeatValidChanged();
    emit heartbeatChanged();
}

double VehicleState::flightTimeSeconds() const
{
    // 计时激活期间按本地时钟推进，其余情况返回固定基准值
    const double elapsed = m_flightTimerActive
        ? m_flightTimer.elapsed() / 1000.0 : 0.0;
    return m_flightBaseSeconds + elapsed;
}

QVariantList VehicleState::statustextHistory() const
{
    QVariantList list;
    for (const StatustextRecord &rec : m_statustextHistory) {
        QVariantMap entry;
        entry.insert(QStringLiteral("text"), rec.text);
        entry.insert(QStringLiteral("severity"), rec.severity);
        list.append(entry);
    }
    return list;
}

void VehicleState::updateSensorHealth(quint32 present, quint32 enabled, quint32 health)
{
    m_sensorHealth.clear();
    for (const SensorHealthBit &sensor : kSensorHealthBits) {
        QString status;
        if (!(present & sensor.bit)) {
            status = QStringLiteral("未安装");
        } else if (!(enabled & sensor.bit)) {
            status = QStringLiteral("未启用");
        } else {
            status = (health & sensor.bit) ? QStringLiteral("正常")
                                           : QStringLiteral("故障");
        }
        QVariantMap entry;
        entry.insert(QStringLiteral("name"), QString::fromUtf8(sensor.name));
        entry.insert(QStringLiteral("status"), status);
        m_sensorHealth.append(entry);
    }
    // 空速有效性 = 差压传感器安装+启用+健康。位不进 kSensorHealthBits
    //（不参与健康矩阵渲染），只贡献布尔门控值。
    const quint32 dp = MAV_SYS_STATUS_SENSOR_DIFFERENTIAL_PRESSURE;
    m_airspeedValid = (present & dp) && (enabled & dp) && (health & dp);
}

void VehicleState::markSensorsUnknown()
{
    // SYS_STATUS 过期：传感器位不可信，空速有效性一并落回"未知"
    m_airspeedValid = false;
    for (int i = 0; i < m_sensorHealth.size(); ++i) {
        QVariantMap entry = m_sensorHealth.at(i).toMap();
        entry.insert(QStringLiteral("status"), QStringLiteral("未知"));
        m_sensorHealth[i] = entry;
    }
}

VehicleState::BatteryRecord *VehicleState::batteryRecordById(int id)
{
    for (BatteryRecord &rec : m_batteryRecords) {
        if (rec.id == id) {
            return &rec;
        }
    }
    BatteryRecord rec;
    rec.id = id;
    m_batteryRecords.append(rec);
    std::sort(m_batteryRecords.begin(), m_batteryRecords.end(),
              [](const BatteryRecord &a, const BatteryRecord &b) {
                  return a.id < b.id;
              });
    for (BatteryRecord &inserted : m_batteryRecords) {
        if (inserted.id == id) {
            return &inserted;
        }
    }
    return nullptr;
}

QVariantList VehicleState::batteries() const
{
    QVariantList list;
    for (const BatteryRecord &rec : m_batteryRecords) {
        if (!rec.valid) {
            continue;
        }
        QVariantMap entry;
        entry.insert(QStringLiteral("id"), rec.id);
        entry.insert(QStringLiteral("source"), QStringLiteral("BATTERY_STATUS"));
        entry.insert(QStringLiteral("voltage"), rec.voltage);
        entry.insert(QStringLiteral("voltageValid"), rec.voltageValid);
        entry.insert(QStringLiteral("cellVoltages"), rec.cellVoltages);
        entry.insert(QStringLiteral("current"), rec.current);
        entry.insert(QStringLiteral("currentValid"), rec.currentValid);
        entry.insert(QStringLiteral("remaining"), rec.remaining);
        entry.insert(QStringLiteral("remainingValid"), rec.remainingValid);
        entry.insert(QStringLiteral("consumedMah"), rec.consumedMah);
        entry.insert(QStringLiteral("consumedValid"), rec.consumedValid);
        list.append(entry);
    }
    // 从未收到 BATTERY_STATUS 时，SYS_STATUS 提供标明来源的聚合回退项
    if (!m_batteryStatusSeen && m_batteryValid) {
        QVariantMap entry;
        entry.insert(QStringLiteral("id"), 0);
        entry.insert(QStringLiteral("source"), QStringLiteral("SYS_STATUS"));
        entry.insert(QStringLiteral("voltage"), m_batteryVoltage);
        entry.insert(QStringLiteral("voltageValid"), m_sysVoltageValid);
        entry.insert(QStringLiteral("cellVoltages"), QVariantList());
        entry.insert(QStringLiteral("current"), m_batteryCurrent);
        entry.insert(QStringLiteral("currentValid"), m_sysCurrentValid);
        entry.insert(QStringLiteral("remaining"), m_batteryRemaining);
        entry.insert(QStringLiteral("remainingValid"), m_sysRemainingValid);
        entry.insert(QStringLiteral("consumedMah"), -1);
        entry.insert(QStringLiteral("consumedValid"), false);
        list.append(entry);
    }
    return list;
}

void VehicleState::expireStaleData()
{
    if (staleExpired(m_navigationAge, m_navigationValid, m_staleTimeoutMs)) {
        m_navigationValid = false;
        emit navigationValidChanged();
        emit navigationChanged();
    }
    if (staleExpired(m_throttleAge, m_throttleValid, m_staleTimeoutMs)) {
        m_throttleValid = false;
        emit throttleValidChanged();
    }
    if (staleExpired(m_missionCurrentAge, m_missionCurrentValid, m_staleTimeoutMs)) {
        m_missionCurrentValid = false;
        emit missionChanged();
    }
    if (staleExpired(m_radioStatusAge, m_radioStatusValid, m_staleTimeoutMs)) {
        m_radioStatusValid = false;
        emit radioStatusChanged();
    }
    if (staleExpired(m_sysStatusAge, m_sysStatusValid, m_staleTimeoutMs)) {
        m_sysStatusValid = false;
        markSensorsUnknown();
        emit sysStatusChanged();
    }
    if (staleExpired(m_ekfStatusAge, m_ekfStatusValid, m_staleTimeoutMs)) {
        m_ekfStatusValid = false;
        emit ekfStatusChanged();
    }
    if (staleExpired(m_navigationTargetAge, m_navigationTargetValid, m_staleTimeoutMs)) {
        m_navigationTargetValid = false;
        emit navigationTargetChanged();
    }
    if (staleExpired(m_attitudeAge, m_attitudeValid, m_staleTimeoutMs)) {
        markAttitudeStale();
    }
    if (staleExpired(m_positionAge, m_positionValid, m_staleTimeoutMs)) {
        markPositionStale();
    }
    if (staleExpired(m_heartbeatAge, m_heartbeatValid, m_staleTimeoutMs)) {
        markHeartbeatStale();
    }
    if (staleExpired(m_gpsAge, m_gpsValid, m_staleTimeoutMs)) {
        m_gpsValid = false;
        m_hdopValid = false;
        emit gpsValidChanged();
        emit gpsChanged();
    }
    bool batteryInvalidated = false;
    for (BatteryRecord &rec : m_batteryRecords) {
        if (rec.valid && rec.age.isValid()
            && rec.age.elapsed() > m_staleTimeoutMs) {
            rec.valid = false;
            batteryInvalidated = true;
        }
    }
    if (batteryInvalidated) {
        emit batteriesChanged();
    }
    if (staleExpired(m_batteryAge, m_batteryValid, m_staleTimeoutMs)) {
        m_batteryValid = false;
        emit batteryValidChanged();
        emit batteryChanged();
    }
    if (staleExpired(m_landedStateAge, m_landedStateValid, m_staleTimeoutMs)) {
        m_landedState = MAV_LANDED_STATE_UNDEFINED;
        m_landedStateValid = false;
        emit landedStateChanged();
    }
    // 动力遥测：源过期后重算汇总有效性（updateMotors 内比较缓存，
    // 无实际变化时静默，不空转发）
    if (m_motorsValid) {
        updateMotors();
    }
    if (staleExpired(m_vibrationAge, m_vibrationValid, m_staleTimeoutMs)) {
        m_vibrationValid = false;
        emit vibrationChanged();
    }
}

void VehicleState::updateMotors()
{
    // 两层有效性：记录层（最近包内容）与新鲜度层（stale 窗口）在重建时汇合
    const bool pwmFresh = m_pwmSeen && m_pwmAge.isValid()
        && m_pwmAge.elapsed() <= m_staleTimeoutMs;
    const bool escFresh = m_escSeen && m_escAge.isValid()
        && m_escAge.elapsed() <= m_staleTimeoutMs;
    const bool nowValid = pwmFresh || escFresh;

    QVariantList list;
    for (int i = 0; i < kMotorCount; ++i) {
        const MotorRecord &rec = m_motors[i];
        QVariantMap entry;
        entry.insert(QStringLiteral("index"), i + 1);
        entry.insert(QStringLiteral("pwmUs"), rec.pwmUs);
        entry.insert(QStringLiteral("pwmValid"), rec.pwmValid && pwmFresh);
        entry.insert(QStringLiteral("rpm"), rec.rpm);
        entry.insert(QStringLiteral("rpmValid"), rec.rpmValid && escFresh);
        entry.insert(QStringLiteral("tempC"), rec.tempC);
        entry.insert(QStringLiteral("tempValid"), rec.tempValid && escFresh);
        entry.insert(QStringLiteral("currentA"), rec.currentA);
        entry.insert(QStringLiteral("currentValid"), rec.currentValid && escFresh);
        list.append(entry);
    }

    // 数据与汇总有效性都无变化时静默（expireStaleData 周期调用防空转发）
    if (nowValid == m_motorsValid && list == m_motorsCache) {
        return;
    }
    m_motorsValid = nowValid;
    m_motorsCache = list;
    m_motorsRevision++;
    emit motorsChanged();
    emit motorsRevisionChanged();
}
