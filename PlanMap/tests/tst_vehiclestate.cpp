#include "tst_vehiclestate.h"

#include "mavlinkchannel.h"
#include "core/vehiclestate.h"

#include <cstring>
#include <limits>

#include <QtTest>

namespace {

mavlink_message_t heartbeatMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_heartbeat_pack(1, 1, &msg,
                                MAV_TYPE_QUADROTOR,
                                MAV_AUTOPILOT_ARDUPILOTMEGA,
                                MAV_MODE_FLAG_CUSTOM_MODE_ENABLED |
                                    MAV_MODE_FLAG_SAFETY_ARMED,
                                6,
                                4);
    return msg;
}

mavlink_message_t attitudeMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_attitude_pack(1, 1, &msg, 1000, 0.25f, -0.1f, 1.5f,
                               0.0f, 0.0f, 0.0f);
    return msg;
}

mavlink_message_t positionMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_global_position_int_pack(1, 1, &msg,
                                         1000,
                                         399042000,
                                         1164074000,
                                         51000,
                                         50000,
                                         1200,
                                         -300,
                                          9000,
                                          9000);
    return msg;
}

mavlink_message_t batteryMessage()
{
    mavlink_message_t msg{};
    const uint16_t voltages[10] = {12000, 12000, 12000, 12000, 0, 0, 0, 0, 0, 0};
    const uint16_t voltagesExt[4] = {0, 0, 0, 0};
    mavlink_msg_battery_status_pack(1, 1, &msg,
                                    0,
                                    MAV_BATTERY_FUNCTION_ALL,
                                    MAV_BATTERY_TYPE_LIPO,
                                    4,
                                    voltages,
                                    1500,
                                    6000,
                                    0,
                                    78,
                                    0,
                                    0,
                                    voltagesExt,
                                    0,
                                    0);
    return msg;
}

mavlink_message_t navigationMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_vfr_hud_pack(1, 1, &msg, 0.0f, 5.0f, 180, 30, 120.0f, 1.2f);
    return msg;
}

mavlink_message_t gpsMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_gps_raw_int_pack(1, 1, &msg, 1000, 3,
                                 399042000, 1164074000, 51000,
                                 125, 200, 0, 0, 12,
                                 0, 0, 0, 0, 0, UINT16_MAX);
    return msg;
}

mavlink_message_t homeMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_home_position_pack(1, 1, &msg,
                                   399042000, 1164074000, 0,
                                   0, 0, 0, nullptr, 0, 0, 0, 1000);
    return msg;
}

mavlink_message_t homeMessageAt(int32_t latitude, int32_t longitude)
{
    mavlink_message_t msg{};
    mavlink_msg_home_position_pack(1, 1, &msg,
                                   latitude, longitude, 0,
                                   0, 0, 0, nullptr, 0, 0, 0, 1000);
    return msg;
}

mavlink_message_t positionMessageAt(int32_t latitude, int32_t longitude)
{
    mavlink_message_t msg{};
    mavlink_msg_global_position_int_pack(1, 1, &msg, 1000,
                                         latitude, longitude, 0, 0,
                                         0, 0, 0, 0);
    return msg;
}

mavlink_message_t missionCurrentMessage(uint16_t sequence, uint16_t total)
{
    mavlink_message_t msg{};
    // mission_mode：1 = In mission mode（vendored 头未定义枚举名，用协议字面值）
    mavlink_msg_mission_current_pack(1, 1, &msg, sequence, total,
                                     MISSION_STATE_ACTIVE,
                                     1);
    return msg;
}

mavlink_message_t navControllerOutputMessage(int16_t targetBearing,
                                             uint16_t distance)
{
    mavlink_message_t msg{};
    mavlink_msg_nav_controller_output_pack(1, 1, &msg,
                                           0.0f, 0.0f, 0, targetBearing,
                                           distance, 0.0f, 0.0f, 0.0f);
    return msg;
}

mavlink_message_t landedStateMessage(uint8_t landedState)
{
    mavlink_message_t msg{};
    mavlink_msg_extended_sys_state_pack(
        1, 1, &msg, MAV_VTOL_STATE_UNDEFINED, landedState);
    return msg;
}

mavlink_message_t disarmedHeartbeatMessage()
{
    mavlink_message_t msg{};
    mavlink_msg_heartbeat_pack(1, 1, &msg,
                                MAV_TYPE_QUADROTOR,
                                MAV_AUTOPILOT_ARDUPILOTMEGA,
                                MAV_MODE_FLAG_CUSTOM_MODE_ENABLED,
                                6,
                                4);
    return msg;
}

// 动力遥测（2026-10-22 动力页签）：输出通道 PWM + 电调遥测 1-4
mavlink_message_t servoOutputRawMessage(uint16_t s1, uint16_t s2,
                                        uint16_t s3, uint16_t s4,
                                        uint8_t port = 0)
{
    mavlink_message_t msg{};
    mavlink_msg_servo_output_raw_pack(1, 1, &msg, 1000, port,
                                      s1, s2, s3, s4, 0, 0, 0, 0,
                                      0, 0, 0, 0, 0, 0, 0, 0);
    return msg;
}

mavlink_message_t escTelemetryMessage(const int8_t *temperature,
                                      const uint16_t *current,
                                      const uint16_t *rpm)
{
    mavlink_message_t msg{};
    const uint16_t volts[4] = {2240, 2240, 2240, 2240};
    const uint16_t totals[4] = {0, 0, 0, 0};
    const uint16_t counts[4] = {1, 1, 1, 1};
    mavlink_msg_esc_telemetry_1_to_4_pack(1, 1, &msg,
                                          reinterpret_cast<const uint8_t *>(temperature),
                                          volts, current, totals, rpm, counts);
    return msg;
}

mavlink_message_t radioStatusMessage(uint8_t rssi, uint8_t remrssi, uint8_t txbuf,
                                     uint8_t noise, uint8_t remnoise,
                                     uint16_t rxerrors, uint16_t fixed)
{
    mavlink_message_t msg{};
    mavlink_msg_radio_status_pack(1, 1, &msg, rssi, remrssi, txbuf, noise,
                                  remnoise, rxerrors, fixed);
    return msg;
}

// 机体振动（2026-10-23 L3）：VIBRATION 三轴 + 三轴削波累计
mavlink_message_t vibrationMessage(float x, float y, float z,
                                   uint32_t clip0, uint32_t clip1, uint32_t clip2)
{
    mavlink_message_t msg{};
    mavlink_msg_vibration_pack(1, 1, &msg, 0, x, y, z, clip0, clip1, clip2);
    return msg;
}

mavlink_message_t sysStatusMessage(uint32_t present, uint32_t enabled, uint32_t health)
{
    mavlink_message_t msg{};
    mavlink_msg_sys_status_pack(1, 1, &msg, present, enabled, health,
                                0, UINT16_MAX, -1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0);
    return msg;
}

mavlink_message_t ekfStatusMessage(uint16_t flags)
{
    mavlink_message_t msg{};
    // vendored pack 签名 flags 在首位
    mavlink_msg_ekf_status_report_pack(1, 1, &msg, flags,
                                       0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f);
    return msg;
}

mavlink_message_t flightInformationMessage(uint32_t timeBootMs, uint64_t armingTimeUs,
                                           uint64_t takeoffTimeUs, uint32_t landingTimeMs)
{
    mavlink_message_t msg{};
    mavlink_msg_flight_information_pack(1, 1, &msg, timeBootMs, armingTimeUs,
                                        takeoffTimeUs, 0, landingTimeMs);
    return msg;
}

mavlink_message_t batteryStatusMessage(uint8_t id, uint16_t cellMv, int16_t currentCa,
                                       int32_t consumedMah, int8_t remaining)
{
    mavlink_message_t msg{};
    const uint16_t voltages[10] = {cellMv, UINT16_MAX, UINT16_MAX, UINT16_MAX,
                                   UINT16_MAX, UINT16_MAX, UINT16_MAX, UINT16_MAX,
                                   UINT16_MAX, UINT16_MAX};
    const uint16_t voltagesExt[4] = {0, 0, 0, 0};
    mavlink_msg_battery_status_pack(1, 1, &msg,
                                    id,
                                    MAV_BATTERY_FUNCTION_ALL,
                                    MAV_BATTERY_TYPE_LIPO,
                                    -1,
                                    voltages,
                                    currentCa,
                                    consumedMah,
                                    -1,
                                    remaining,
                                    -1,
                                    0,
                                    voltagesExt,
                                    -1,
                                    0);
    return msg;
}

mavlink_message_t sysStatusBatteryMessage(uint16_t voltageMv, int16_t currentCa,
                                          int8_t remaining)
{
    mavlink_message_t msg{};
    mavlink_msg_sys_status_pack(1, 1, &msg,
                                0, 0, 0,           // 传感器位图：本 helper 只关心电池
                                0,                 // load
                                voltageMv,
                                currentCa,
                                remaining,
                                0, 0, 0, 0, 0, 0,  // drop_rate/errors_comm/errors_count1-4
                                0, 0, 0);          // 扩展位图
    return msg;
}

// 飞控 statustext（M5）：severity 0=EMERGENCY..4=WARNING..7=DEBUG；
// 方言新版多 id/chunk 两参（分片协议），单包消息传 0
mavlink_message_t statustextMessage(uint8_t severity, const char *text)
{
    mavlink_message_t msg{};
    mavlink_msg_statustext_pack(1, 1, &msg, severity, text, 0, 0);
    return msg;
}

mavlink_message_t gpsRawIntMessage(uint8_t fixType, uint16_t eph, uint8_t satellites)
{
    mavlink_message_t msg{};
    mavlink_msg_gps_raw_int_pack(1, 1, &msg, 1000, fixType,
                                 399042000, 1164074000, 51000,
                                 eph, 200, 0, 0, satellites,
                                 0, 0, 0, 0, 0, UINT16_MAX);
    return msg;
}

} // namespace

void TestVehicleState::heartbeatUpdatesModeAndArmed()
{
    VehicleState state;
    state.handleMessage(heartbeatMessage());

    QCOMPARE(state.sysid(), 1);
    QCOMPARE(state.flightMode(), QStringLiteral("RTL"));
    QVERIFY(state.armed());
    QCOMPARE(static_cast<int>(state.vehicleType()),
             static_cast<int>(MAV_TYPE_QUADROTOR));
}

// 同一 sysid 下的云台/相机/机载计算机会发各自 compid 的报文。控制指令
// 目标 compid 若跟随任意报文漂移，指令会发错组件且 ACK 被过滤（永远超时）。
void TestVehicleState::componentIdTracksAutopilotHeartbeatOnly()
{
    VehicleState state;
    state.handleMessage(heartbeatMessage());
    QCOMPARE(state.componentId(), 1);

    // 非心跳报文（模拟云台 compid=154）不得改写控制目标组件
    mavlink_message_t gimbalAttitude = attitudeMessage();
    gimbalAttitude.compid = 154;
    state.handleMessage(gimbalAttitude);
    QCOMPARE(state.componentId(), 1);

    // 非飞控心跳（GCS/机载计算机，autopilot=INVALID）同样不得改写
    mavlink_message_t onboardHeartbeat = heartbeatMessage();
    onboardHeartbeat.compid = 191;
    onboardHeartbeat.payload64[0] = 0;   // 重新打包前先清空旧载荷
    mavlink_msg_heartbeat_pack(1, 191, &onboardHeartbeat,
                               MAV_TYPE_ONBOARD_CONTROLLER,
                               MAV_AUTOPILOT_INVALID, 0, 0, 0);
    state.handleMessage(onboardHeartbeat);
    QCOMPARE(state.componentId(), 1);
}

void TestVehicleState::attitudeUpdatesDegrees()
{
    VehicleState state;
    state.handleMessage(attitudeMessage());

    QVERIFY(state.attitudeValid());
    QVERIFY(qAbs(state.roll() - 14.3239) < 0.01);
    QVERIFY(qAbs(state.pitch() + 5.7296) < 0.01);
    QVERIFY(qAbs(state.yaw() - 85.9437) < 0.01);
}

// 畸形包防御：超大有限 yaw（线上 float 可达 3.4e38）必须 O(1) 归一化。
// 旧实现 while 循环要减 ~1e37 次，单包挂死事件循环——本用例若回退即整体卡死。
void TestVehicleState::hugeYawNormalizesWithoutHang()
{
    VehicleState state;
    mavlink_message_t msg{};
    mavlink_msg_attitude_pack(1, 1, &msg, 1000, 0.0f, 0.0f, 3.0e38f,
                              0.0f, 0.0f, 0.0f);
    state.handleMessage(msg);

    QVERIFY(state.attitudeValid());
    QVERIFY(state.yaw() >= 0.0 && state.yaw() < 360.0);
}

// NaN/Inf 姿态包整包拒绝：不部分更新、不推进有效性、保留上次有效值
void TestVehicleState::nonFiniteAttitudePacketIsRejected()
{
    VehicleState state;
    state.handleMessage(attitudeMessage());
    QVERIFY(state.attitudeValid());
    const double rollBefore = state.roll();
    const double yawBefore = state.yaw();

    mavlink_message_t nanMsg{};
    mavlink_msg_attitude_pack(1, 1, &nanMsg, 1000,
                              qQNaN(), qQNaN(), qQNaN(), 0.0f, 0.0f, 0.0f);
    state.handleMessage(nanMsg);

    QCOMPARE(state.roll(), rollBefore);
    QCOMPARE(state.yaw(), yawBefore);
    QVERIFY(state.attitudeValid()); // 有效性来自上一包，未被坏包破坏

    // 只有坏包的全新状态：不得被垃圾数据解锁有效性
    VehicleState fresh;
    fresh.handleMessage(nanMsg);
    QVERIFY(!fresh.attitudeValid());
    QVERIFY(!fresh.attitudeReceived());
}

// VFR_HUD 线上 float（airspeed/groundspeed/alt/climb）任一 NaN/Inf 整包拒绝：
// 不部分更新（防 NaN 扩散到曲线样本与压降速率）、不推进有效性、保留上次值
void TestVehicleState::nonFiniteHudPacketIsRejected()
{
    VehicleState state;
    state.handleMessage(navigationMessage());
    QVERIFY(state.navigationValid());
    const double speedBefore = state.groundSpeed();
    const double altBefore = state.altitude();
    const double climbBefore = state.climbRate();

    mavlink_message_t nanMsg{};
    mavlink_msg_vfr_hud_pack(1, 1, &nanMsg,
                             qQNaN(), qQNaN(), 180, 30, qQNaN(), qQNaN());
    state.handleMessage(nanMsg);

    QCOMPARE(state.groundSpeed(), speedBefore);
    QCOMPARE(state.altitude(), altBefore);
    QCOMPARE(state.climbRate(), climbBefore);
    QVERIFY(state.navigationValid()); // 有效性来自上一包，未被坏包破坏

    // 只有坏包的全新状态：不得被垃圾数据解锁导航有效性
    VehicleState fresh;
    fresh.handleMessage(nanMsg);
    QVERIFY(!fresh.navigationValid());
}

// GLOBAL_POSITION_INT 零坐标哨兵（排查轮 B1）：固件无 GPS/EKF 原点时发
// lat=lon=0，不拒绝会把 (0,0) 画上地图并污染轨迹。整包拒绝后坐标/轨迹
// 保持上一包状态，有效性不被坏包清掉；全新状态不得被零坐标包解锁。
void TestVehicleState::zeroCoordinatePositionPacketIsRejected()
{
    VehicleState state;
    state.handleMessage(positionMessage());
    QVERIFY(state.positionValid());
    QCOMPARE(state.flightTrail().size(), 1);

    mavlink_message_t zeroMsg{};
    mavlink_msg_global_position_int_pack(1, 1, &zeroMsg, 1000,
                                         0, 0, 51000, 50000, 1200, -300,
                                         9000, 9000);
    state.handleMessage(zeroMsg);

    QVERIFY(qAbs(state.lat() - 39.9042) < 0.00001);
    QCOMPARE(state.flightTrail().size(), 1);
    QVERIFY(state.positionValid()); // 有效性来自上一包，未被坏包清掉

    // 只有零坐标包的全新状态：不得解锁位置有效性
    VehicleState fresh;
    fresh.handleMessage(zeroMsg);
    QVERIFY(!fresh.positionValid());
    QCOMPARE(fresh.flightTrail().size(), 0);
}

void TestVehicleState::globalPositionUpdatesLocationAndAltitude()
{
    VehicleState state;
    state.handleMessage(positionMessage());

    QVERIFY(state.positionValid());
    QVERIFY(qAbs(state.lat() - 39.9042) < 0.00001);
    QVERIFY(qAbs(state.lon() - 116.4074) < 0.00001);
    QVERIFY(qAbs(state.altRel() - 50.0) < 0.01);
    QVERIFY(qAbs(state.altMsl() - 51.0) < 0.01);
    QCOMPARE(state.groundCourse(), 90);
}

// 轨迹：位置沿累积、同点去重、解锁沿清空（轨迹语义 = 本次飞行）
void TestVehicleState::flightTrailAccumulatesAndClearsOnArm()
{
    VehicleState state;
    QSignalSpy trailSpy(&state, &VehicleState::trailChanged);

    // 两点纬度差 0.0001 度 ≈ 11.1 m，远超 0.3 m 去重阈值
    state.handleMessage(positionMessageAt(399042000, 1164074000));
    state.handleMessage(positionMessageAt(399052000, 1164074000));
    QCOMPARE(state.flightTrail().size(), 2);
    QVERIFY(trailSpy.count() >= 2);

    // 与上一点完全相同 → 去重
    state.handleMessage(positionMessageAt(399052000, 1164074000));
    QCOMPARE(state.flightTrail().size(), 2);

    // 首点值正确
    const QVariantMap first = state.flightTrail().first().toMap();
    QVERIFY(qAbs(first.value(QStringLiteral("lat")).toDouble() - 39.9042)
            < 0.00001);

    // 解锁沿 → 轨迹清空重新累积
    state.handleMessage(heartbeatMessage());
    QCOMPARE(state.flightTrail().size(), 0);
}

// 轨迹环形缓冲：超过 600 点丢最旧
void TestVehicleState::flightTrailCapsAtLimit()
{
    VehicleState state;
    const int32_t baseLat = 399000000;
    const int32_t baseLon = 1164000000;
    // 每点纬度 +100（1e-5 度 ≈ 1.11 m > 0.3 m 去重阈值），605 点注入
    for (int i = 0; i < 605; ++i) {
        state.handleMessage(positionMessageAt(baseLat + i * 100, baseLon));
    }
    QCOMPARE(state.flightTrail().size(), 600);
    // 最旧的 5 点被丢：当前首点 = i=5 的位置
    const QVariantMap first = state.flightTrail().first().toMap();
    QCOMPARE(first.value(QStringLiteral("lat")).toDouble(),
             (baseLat + 500) / 1.0e7);
}

void TestVehicleState::batteryUpdatesPowerState()
{
    VehicleState state;
    state.handleMessage(batteryMessage());

    QVERIFY(state.batteryValid());
    QVERIFY(qAbs(state.batteryVoltage() - 48.0) < 0.01);
    // current_battery 单位为 cA：1500 cA = 15.0 A
    QVERIFY(qAbs(state.batteryCurrent() - 15.0) < 0.01);
    QCOMPARE(state.batteryRemaining(), 78);
}

void TestVehicleState::missionCurrentUpdatesSequence()
{
    VehicleState state;
    state.handleMessage(missionCurrentMessage(7, 12));

    QVERIFY(state.property("missionCurrentValid").toBool());
    QCOMPARE(state.property("currentWaypoint").toInt(), 7);
}

void TestVehicleState::missionSequenceIsUnavailableWithoutReportedMission()
{
    VehicleState state;
    QVERIFY(!state.property("missionCurrentValid").toBool());

    state.handleMessage(missionCurrentMessage(0, UINT16_MAX));
    QVERIFY(!state.property("missionCurrentValid").toBool());
}

void TestVehicleState::navControllerOutputUpdatesTarget()
{
    VehicleState state;
    state.handleMessage(navControllerOutputMessage(-45, 425));

    QVERIFY(state.property("navigationTargetValid").toBool());
    QVERIFY(qAbs(state.property("targetDistance").toDouble() - 425.0) < 0.01);
    QVERIFY(qAbs(state.property("targetBearing").toDouble() - 315.0) < 0.01);
}

void TestVehicleState::navigationTargetBecomesStale()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(navControllerOutputMessage(90, 100));
    QVERIFY(state.property("navigationTargetValid").toBool());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.property("navigationTargetValid").toBool());
}

void TestVehicleState::computesHomeDistanceAndBearing()
{
    // home 不取 (0,0)（零坐标哨兵会拒绝，2026-10-26 评审 M2）：平移到
    // 赤道上 (0°,2°E)，飞机在正东 1°——纬度必须为 0：1°N 处跨 1° 经度
    // 比赤道短 17m，会撞 ±2m 断言容差。经度非零不触发双零哨兵
    VehicleState state;
    state.handleMessage(homeMessageAt(0, 20000000));
    state.handleMessage(positionMessageAt(0, 30000000));

    QVERIFY(state.property("homeNavigationValid").toBool());
    QVERIFY(qAbs(state.property("homeDistance").toDouble() - 111195.0) < 2.0);
    QVERIFY(qAbs(state.property("homeBearing").toDouble() - 90.0) < 0.01);
}

void TestVehicleState::homeNavigationInvalidatesWhenPositionStale()
{
    // Home 卡有效性 = homeValid && positionValid。位置过期后必须翻假并通知；
    // 原实现先赋值再比较，翻转判据恒假，QML 卡片会一直停在旧距离/方位
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(homeMessage());
    state.handleMessage(positionMessage());
    QVERIFY(state.homeNavigationValid());

    QSignalSpy navSpy(&state, &VehicleState::homeNavigationChanged);
    QTest::qWait(60);
    state.expireStaleData();

    QVERIFY(!state.homeNavigationValid());
    QCOMPARE(navSpy.count(), 1);
}

void TestVehicleState::zeroCoordinateHomePacketIsRejected()
{
    // 零坐标哨兵（2026-10-26 评审 M2）：ArduPilot 无 EKF 原点时 home=(0,0)，
    // 不拒绝会置 homeValid=true 放行 RTL 门禁——与位置包的 B1 哨兵同族
    VehicleState state;
    state.handleMessage(homeMessageAt(0, 0));
    QVERIFY(!state.homeValid());

    // 随后的有效 home 包仍能正常建立（哨兵只拒双零，不锁死状态）
    state.handleMessage(homeMessage());
    QVERIFY(state.homeValid());
}

void TestVehicleState::staleAttitudeBecomesInvalid()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(attitudeMessage());
    QVERIFY(state.attitudeValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.attitudeValid());
}

void TestVehicleState::staleNavigationBecomesInvalid()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(navigationMessage());
    QVERIFY(state.navigationValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.navigationValid());
}

void TestVehicleState::staleGpsBecomesInvalid()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(gpsMessage());
    QVERIFY(state.gpsValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.gpsValid());
}

void TestVehicleState::staleBatteryBecomesInvalid()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(batteryMessage());
    QVERIFY(state.batteryValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.batteryValid());
}

void TestVehicleState::homeRemainsValidWithoutRepeat()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(homeMessage());
    QVERIFY(state.homeValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(state.homeValid());
    QCOMPARE(state.homeLat(), 39.9042);
    QCOMPARE(state.homeLon(), 116.4074);
}

void TestVehicleState::staleLandedStateBecomesInvalid()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(landedStateMessage(MAV_LANDED_STATE_ON_GROUND));
    QVERIFY(state.landedStateValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.landedStateValid());
}

void TestVehicleState::tracksWhetherAttitudeWasReceived()
{
    VehicleState state;
    QVERIFY(!state.attitudeReceived());

    state.handleMessage(attitudeMessage());
    QVERIFY(state.attitudeReceived());

    state.setStaleTimeoutMs(20);
    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(state.attitudeReceived());
    QVERIFY(!state.attitudeValid());
}

void TestVehicleState::batteriesRemainSeparatedById()
{
    VehicleState state;
    state.handleMessage(batteryStatusMessage(1, 11800, 1500, 200, 80));
    state.handleMessage(batteryStatusMessage(0, 7400, 800, 100, 40));

    const QVariantList batteries = state.property("batteries").toList();
    QCOMPARE(batteries.size(), 2);
    const QVariantMap first = batteries.at(0).toMap();
    const QVariantMap second = batteries.at(1).toMap();
    // 按 id 升序，两条消息互不串值
    QCOMPARE(first.value("id").toInt(), 0);
    QCOMPARE(first.value("source").toString(), QStringLiteral("BATTERY_STATUS"));
    QCOMPARE(first.value("voltage").toDouble(), 7.4);
    QCOMPARE(first.value("current").toDouble(), 8.0);
    QCOMPARE(first.value("remaining").toInt(), 40);
    QCOMPARE(first.value("consumedMah").toInt(), 100);
    QCOMPARE(second.value("id").toInt(), 1);
    QCOMPARE(second.value("source").toString(), QStringLiteral("BATTERY_STATUS"));
    QCOMPARE(second.value("voltage").toDouble(), 11.8);
    QCOMPARE(second.value("current").toDouble(), 15.0);
    QCOMPARE(second.value("remaining").toInt(), 80);
    QCOMPARE(second.value("consumedMah").toInt(), 200);
}

void TestVehicleState::batterySentinelsStayUnavailable()
{
    VehicleState state;
    // 只有 cell voltage 有效：current/consumed/remaining 均为协议缺失值
    state.handleMessage(batteryStatusMessage(0, 3700, -1, -1, -1));
    const QVariantMap entry = state.property("batteries").toList().at(0).toMap();
    QCOMPARE(entry.value("voltageValid").toBool(), true);
    QCOMPARE(entry.value("voltage").toDouble(), 3.7);
    QCOMPARE(entry.value("currentValid").toBool(), false);
    QCOMPARE(entry.value("remainingValid").toBool(), false);
    QCOMPARE(entry.value("consumedValid").toBool(), false);
    // 缺失值不得伪装为 0
    QCOMPARE(entry.value("current").toDouble(), -1.0);
    QCOMPARE(entry.value("remaining").toInt(), -1);
    QCOMPARE(entry.value("consumedMah").toInt(), -1);
}

void TestVehicleState::sysStatusIsSingleBatteryFallback()
{
    VehicleState state;
    state.handleMessage(sysStatusBatteryMessage(11800, 1500, 80));
    QVariantList batteries = state.property("batteries").toList();
    QCOMPARE(batteries.size(), 1);
    QCOMPARE(batteries.at(0).toMap().value("source").toString(),
             QStringLiteral("SYS_STATUS"));
    QCOMPARE(batteries.at(0).toMap().value("voltage").toDouble(), 11.8);
    QCOMPARE(batteries.at(0).toMap().value("current").toDouble(), 15.0);
    QCOMPARE(batteries.at(0).toMap().value("remaining").toInt(), 80);

    // 收到任何 BATTERY_STATUS 后，SYS_STATUS 聚合回退不再生成
    state.handleMessage(batteryStatusMessage(0, 7400, 800, -1, 40));
    state.handleMessage(sysStatusBatteryMessage(9999, 99, 99));
    batteries = state.property("batteries").toList();
    QCOMPARE(batteries.size(), 1);
    QCOMPARE(batteries.at(0).toMap().value("source").toString(),
             QStringLiteral("BATTERY_STATUS"));
    QCOMPARE(batteries.at(0).toMap().value("voltage").toDouble(), 7.4);
}

void TestVehicleState::sysStatusFallbackEmitsBatteriesChanged()
{
    // S-12：batteries 回退项由 SYS_STATUS 字段合成，字段更新必须通知列表，
    // 否则 QML 声明式绑定会停在首帧值
    VehicleState state;
    QSignalSpy spy(&state, &VehicleState::batteriesChanged);
    state.handleMessage(sysStatusBatteryMessage(11800, 1500, 80));
    QCOMPARE(spy.count(), 1);

    // BATTERY_STATUS 到达后列表归该分支管，SYS_STATUS 不再重复通知
    state.handleMessage(batteryStatusMessage(0, 7400, 800, -1, 40));
    const int afterStatus = spy.count();
    state.handleMessage(sysStatusBatteryMessage(9999, 99, 99));
    QCOMPARE(spy.count(), afterStatus);
}

void TestVehicleState::batteryCurrentUsesCentiampUnits()
{
    // BATTERY_STATUS current_battery 为 cA：1234 cA = 12.34 A
    VehicleState fromStatus;
    fromStatus.handleMessage(batteryStatusMessage(0, 0, 1234, -1, -1));
    QCOMPARE(fromStatus.property("batteries").toList().at(0).toMap()
                 .value("current").toDouble(), 12.34);

    // SYS_STATUS current_battery 同样为 cA
    VehicleState fromSysStatus;
    fromSysStatus.handleMessage(sysStatusBatteryMessage(UINT16_MAX, 1234, -1));
    QCOMPARE(fromSysStatus.property("batteries").toList().at(0).toMap()
                 .value("current").toDouble(), 12.34);
}

void TestVehicleState::gpsHdopSentinelIsUnavailable()
{
    VehicleState state;
    state.handleMessage(gpsRawIntMessage(3, 150, 12));
    QVERIFY(state.property("hdopValid").toBool());
    QCOMPARE(state.property("hdop").toDouble(), 1.5);

    // eph == UINT16_MAX 时不把 HDOP 写成 0
    state.handleMessage(gpsRawIntMessage(3, UINT16_MAX, 12));
    QVERIFY(!state.property("hdopValid").toBool());
    QCOMPARE(state.property("hdop").toDouble(), 1.5);
}

void TestVehicleState::twoDFixDoesNotValidateGps()
{
    // fix_type 门限 ≥3（2026-10-26 评审 M4）：ArduCopter 解锁需要 3D fix，
    // 2D fix 判有效会出现"UI 说 GPS 有效、arm 被飞控拒"的矛盾——
    // UI 门禁必须不松于飞控实际要求
    VehicleState twoD;
    twoD.handleMessage(gpsRawIntMessage(2, 125, 12));
    QVERIFY(!twoD.gpsValid());

    VehicleState threeD;
    threeD.handleMessage(gpsRawIntMessage(3, 125, 12));
    QVERIFY(threeD.gpsValid());

    // 无 fix（fix_type=1）同样无效
    VehicleState noFix;
    noFix.handleMessage(gpsRawIntMessage(1, 125, 12));
    QVERIFY(!noFix.gpsValid());
}

void TestVehicleState::statustextHistoryRetainsRecentMessages()
{
    // 历史环形缓冲（2026-10-26 评审 M5）：PreArm 连发多条只留最后一条
    // 会让操作员漏看前因——容量 5、新条目尾插、超限丢最旧
    VehicleState state;
    state.handleMessage(statustextMessage(4, "PreArm: Compass 1 offset"));
    state.handleMessage(statustextMessage(4, "PreArm: Baro not healthy"));
    state.handleMessage(statustextMessage(3, "PreArm: GPS failsafe"));
    state.handleMessage(statustextMessage(4, "PreArm: Thruster 1"));
    state.handleMessage(statustextMessage(4, "PreArm: RC not calibrated"));
    state.handleMessage(statustextMessage(2, "PreArm: EKF variance"));   // 挤出第一条

    const QVariantList history = state.property("statustextHistory").toList();
    QCOMPARE(history.size(), 5);
    // 最旧的已被挤出；新条目尾插保序
    QCOMPARE(history.first().toMap().value("text").toString(),
             QStringLiteral("PreArm: Baro not healthy"));
    QCOMPARE(history.last().toMap().value("text").toString(),
             QStringLiteral("PreArm: EKF variance"));
    // 便捷属性语义不变：最后一条
    QCOMPARE(state.property("lastStatustext").toString(),
             QStringLiteral("PreArm: EKF variance"));
    QCOMPARE(state.property("statustextSeverity").toInt(), 2);

    // 空文本（trim 后）不进历史——占位/心跳性空包没有信息量
    VehicleState blankGuard;
    blankGuard.handleMessage(statustextMessage(4, "   "));
    QCOMPARE(blankGuard.property("statustextHistory").toList().size(), 0);
}

void TestVehicleState::radioStatusExposesReportedMetrics()
{
    VehicleState state;
    state.handleMessage(radioStatusMessage(200, 180, 40, 60, 50, 12, 9));

    QVERIFY(state.property("radioStatusValid").toBool());
    QCOMPARE(state.property("radioRssi").toInt(), 200);
    QCOMPARE(state.property("radioRemoteRssi").toInt(), 180);
    QCOMPARE(state.property("radioTxBuffer").toInt(), 40);
    QCOMPARE(state.property("radioNoise").toInt(), 60);
    QCOMPARE(state.property("radioRemoteNoise").toInt(), 50);
    QCOMPARE(state.property("radioRxErrors").toInt(), 12);
    QCOMPARE(state.property("radioFixedErrors").toInt(), 9);

    // 协议约定 255 = 无效/未知，属性以 -1 表达，QML 据此显示无数据
    VehicleState invalidState;
    invalidState.handleMessage(radioStatusMessage(UINT8_MAX, UINT8_MAX, UINT8_MAX,
                                                  UINT8_MAX, UINT8_MAX, 0, 0));
    QVERIFY(invalidState.property("radioStatusValid").toBool());
    QCOMPARE(invalidState.property("radioRssi").toInt(), -1);
    QCOMPARE(invalidState.property("radioRemoteRssi").toInt(), -1);
    QCOMPARE(invalidState.property("radioTxBuffer").toInt(), -1);
    QCOMPARE(invalidState.property("radioNoise").toInt(), -1);
    QCOMPARE(invalidState.property("radioRemoteNoise").toInt(), -1);
}

void TestVehicleState::radioStatusBecomesStale()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(radioStatusMessage(200, 180, 40, 60, 50, 0, 0));
    QVERIFY(state.property("radioStatusValid").toBool());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.property("radioStatusValid").toBool());
}

// 空速有效性（impeccable critique 2026-10-20）：未装空速传感器时
// VFR_HUD.airspeed 恒报 0、navigationValid 区分不了——airspeedValid
// 必须由 SYS_STATUS 差压位（present+enabled+health 三有）门控。
void TestVehicleState::airspeedValidFollowsDifferentialPressureBits()
{
    VehicleState state;
    state.handleMessage(heartbeatMessage());
    state.handleMessage(navigationMessage());   // airspeed = 0.0f
    QVERIFY(!state.airspeedValid());            // SYS_STATUS 未收 → 未知

    const quint32 dp = MAV_SYS_STATUS_SENSOR_DIFFERENTIAL_PRESSURE;
    state.handleMessage(sysStatusMessage(dp, dp, dp));
    QVERIFY(state.airspeedValid());             // 三有 → 有效

    state.handleMessage(sysStatusMessage(dp, dp, 0));
    QVERIFY(!state.airspeedValid());            // 健康位缺 → 故障即无效

    state.handleMessage(sysStatusMessage(0, 0, 0));
    QVERIFY(!state.airspeedValid());            // 未安装 → 无效
}

// 油门独立有效位（2026-10-29 THR 假读数修复）：throttle 唯一来源是
// VFR_HUD——GLOBAL_POSITION_INT 点亮 navigationValid 时不得连带点亮
// 油门位（否则飞控不发 HUD 时油门柱伪装 0%）；HUD 断流后独立过期。
void TestVehicleState::throttleValidTracksVfrHudOnly()
{
    VehicleState state;
    QVERIFY(!state.property("throttleValid").toBool());

    // 只有 GLOBAL_POSITION_INT：导航位亮、油门位保持灭（回归核心）
    state.handleMessage(positionMessage());
    QVERIFY(state.property("navigationValid").toBool());
    QVERIFY(!state.property("throttleValid").toBool());

    // VFR_HUD 到达：油门位点亮且读数为包内原值（navigationMessage throttle=30）
    state.handleMessage(navigationMessage());
    QVERIFY(state.property("throttleValid").toBool());
    QCOMPARE(state.property("throttle").toDouble(), 30.0);

    // HUD 断流：独立 stale 计时过期（同 radioStatusValid 模式）
    VehicleState hudOnly;
    hudOnly.setStaleTimeoutMs(20);
    hudOnly.handleMessage(navigationMessage());
    QVERIFY(hudOnly.property("throttleValid").toBool());
    QTest::qWait(60);
    hudOnly.expireStaleData();
    QVERIFY(!hudOnly.property("throttleValid").toBool());
}

void TestVehicleState::systemSensorsDistinguishHealthStates()
{
    const quint32 gyro = MAV_SYS_STATUS_SENSOR_3D_GYRO;
    const quint32 accel = MAV_SYS_STATUS_SENSOR_3D_ACCEL;
    const quint32 mag = MAV_SYS_STATUS_SENSOR_3D_MAG;
    const quint32 baro = MAV_SYS_STATUS_SENSOR_ABSOLUTE_PRESSURE;
    const quint32 gps = MAV_SYS_STATUS_SENSOR_GPS;
    const quint32 rc = MAV_SYS_STATUS_SENSOR_RC_RECEIVER;

    VehicleState state;
    state.handleMessage(sysStatusMessage(gyro | accel | mag | baro | gps | rc,
                                         gyro | accel | mag | gps | rc,
                                         gyro | accel | gps | rc));
    QVERIFY(state.property("sysStatusValid").toBool());
    const QVariantList sensors = state.property("sensorHealth").toList();
    QCOMPARE(sensors.size(), 6);
    QCOMPARE(sensors.at(0).toMap().value("name").toString(), QStringLiteral("主陀螺仪"));
    QCOMPARE(sensors.at(0).toMap().value("status").toString(), QStringLiteral("正常"));
    QCOMPARE(sensors.at(1).toMap().value("status").toString(), QStringLiteral("正常"));
    QCOMPARE(sensors.at(2).toMap().value("status").toString(), QStringLiteral("故障"));
    QCOMPARE(sensors.at(3).toMap().value("status").toString(), QStringLiteral("未启用"));
    QCOMPARE(sensors.at(4).toMap().value("status").toString(), QStringLiteral("正常"));
    QCOMPARE(sensors.at(5).toMap().value("status").toString(), QStringLiteral("正常"));

    // 只 present 未 enabled → 未启用；未 present → 未安装
    VehicleState partial;
    partial.handleMessage(sysStatusMessage(gyro, 0, 0));
    const QVariantList partialSensors = partial.property("sensorHealth").toList();
    QCOMPARE(partialSensors.at(0).toMap().value("status").toString(), QStringLiteral("未启用"));
    QCOMPARE(partialSensors.at(1).toMap().value("status").toString(), QStringLiteral("未安装"));
}

void TestVehicleState::sysStatusBecomesStaleMarksSensorsUnknown()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(sysStatusMessage(MAV_SYS_STATUS_SENSOR_3D_GYRO,
                                         MAV_SYS_STATUS_SENSOR_3D_GYRO,
                                         MAV_SYS_STATUS_SENSOR_3D_GYRO));
    QVERIFY(state.property("sysStatusValid").toBool());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.property("sysStatusValid").toBool());
    const QVariantList sensors = state.property("sensorHealth").toList();
    QVERIFY(!sensors.isEmpty());
    for (const QVariant &entry : sensors) {
        QCOMPARE(entry.toMap().value("status").toString(), QStringLiteral("未知"));
    }
}

void TestVehicleState::ekfFlagsBecomeStale()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(ekfStatusMessage(0x0003));
    QVERIFY(state.property("ekfStatusValid").toBool());
    QCOMPARE(state.property("ekfStatusFlags").toInt(), 3);

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.property("ekfStatusValid").toBool());
}

void TestVehicleState::flightInformationUsesTakeoffTime()
{
    VehicleState state;
    // time_boot_ms=100000ms=1e8us；takeoff=4e7us=40s → 已飞 60s
    state.handleMessage(flightInformationMessage(100000, 0, 40000000, 0));
    QVERIFY(state.property("flightTimeValid").toBool());
    QCOMPARE(state.property("flightTimeSource").toString(),
             QStringLiteral("flight_information"));
    QVERIFY(qAbs(state.property("flightTimeSeconds").toDouble() - 60.0) < 0.01);

    // 之后由地面站本地计时推进
    QTest::qWait(120);
    QVERIFY(state.property("flightTimeSeconds").toDouble() > 60.0);
    QVERIFY(state.property("flightTimeSeconds").toDouble() < 61.5);

    // 已有飞控起飞基准时，不因武装心跳切换为观测来源
    state.handleMessage(heartbeatMessage());
    QCOMPARE(state.property("flightTimeSource").toString(),
             QStringLiteral("flight_information"));

    // landing_time(ms since boot)=100000ms=1e8us → 最终时长 60s 固定，不再推进
    state.handleMessage(flightInformationMessage(100000, 0, 40000000, 100000));
    QVERIFY(qAbs(state.property("flightTimeSeconds").toDouble() - 60.0) < 0.01);
    QTest::qWait(80);
    state.expireStaleData();
    QVERIFY(state.property("flightTimeValid").toBool());
    QVERIFY(qAbs(state.property("flightTimeSeconds").toDouble() - 60.0) < 0.01);
}

void TestVehicleState::observedArmedDurationHasExplicitSource()
{
    VehicleState state;
    state.handleMessage(disarmedHeartbeatMessage());
    QVERIFY(!state.property("flightTimeValid").toBool());

    // 解锁沿启动地面站观测计时
    state.handleMessage(heartbeatMessage());
    QVERIFY(state.property("flightTimeValid").toBool());
    QCOMPARE(state.property("flightTimeSource").toString(),
             QStringLiteral("ground_station_armed"));
    const double early = state.property("flightTimeSeconds").toDouble();
    QVERIFY(early >= 0.0 && early < 0.5);

    QTest::qWait(120);
    QVERIFY(state.property("flightTimeSeconds").toDouble() > early);

    // 上锁沿固定观测时长
    state.handleMessage(disarmedHeartbeatMessage());
    const double finalSeconds = state.property("flightTimeSeconds").toDouble();
    QVERIFY(finalSeconds > 0.1);
    QTest::qWait(80);
    state.expireStaleData();
    QVERIFY(state.property("flightTimeValid").toBool());
    QCOMPARE(state.property("flightTimeSeconds").toDouble(), finalSeconds);
    QCOMPARE(state.property("flightTimeSource").toString(),
             QStringLiteral("ground_station_armed"));
}

// AUTOPILOT_VERSION 解析（详情页固件识别数据源）：
// flight_sw_version 是 v2 编码 major<<24|minor<<16|patch<<8|type，
// git hash 按 ASCII 字符串显示（QGC/Mission Planner 同款约定）。
void TestVehicleState::autopilotVersionDecodesFirmwareIdentity()
{
    VehicleState state;
    QVERIFY(!state.property("firmwareValid").toBool());

    mavlink_autopilot_version_t av{};
    av.capabilities = 0;
    // 4.5.3 official（type=4）：major 4 / minor 5 / patch 3
    av.flight_sw_version = (4u << 24) | (5u << 16) | (3u << 8) | 4u;
    const char hash[8] = { 'a', '3', 'f', '9', 'c', '1', 'd', '7' };
    std::memcpy(av.flight_custom_version, hash, 8);
    av.board_version = 477;

    mavlink_message_t msg{};
    mavlink_msg_autopilot_version_encode(1, 1, &msg, &av);
    state.handleMessage(msg);

    QVERIFY(state.property("firmwareValid").toBool());
    QCOMPARE(state.property("firmwareVersion").toString(),
             QStringLiteral("4.5.3"));
    QCOMPARE(state.property("firmwareGitHash").toString(),
             QStringLiteral("a3f9c1d7"));
    QCOMPARE(state.property("boardVersion").toInt(), 477);

    // dev 档（type=0）版本号带 -dev 后缀
    mavlink_autopilot_version_t dev{};
    dev.flight_sw_version = (4u << 24) | (6u << 16) | (0u << 8) | 0u;
    mavlink_message_t devMsg{};
    mavlink_msg_autopilot_version_encode(1, 1, &devMsg, &dev);
    state.handleMessage(devMsg);
    QCOMPARE(state.property("firmwareVersion").toString(),
             QStringLiteral("4.6.0-dev"));
}

// 动力遥测：SERVO_OUTPUT_RAW（MAIN 输出 PWM）与 ESC_TELEMETRY_1_TO_4
//（转速/温度/电流）按字段有效性进 motors（动力页签数据源）
void TestVehicleState::servoAndEscTelemetryFeedMotors()
{
    VehicleState state;
    QVERIFY(!state.property("motorsValid").toBool());

    state.handleMessage(servoOutputRawMessage(1500, 1200, 0, 0));
    const QVariantList motors = state.property("motors").toList();
    QCOMPARE(motors.size(), 4);
    // MAIN 1-2 已配置（>0）有效；3-4 未配置通道报 0 → 不伪装有效
    QVERIFY(motors[0].toMap().value("pwmValid").toBool());
    QCOMPARE(motors[0].toMap().value("pwmUs").toInt(), 1500);
    QVERIFY(motors[1].toMap().value("pwmValid").toBool());
    QVERIFY(!motors[2].toMap().value("pwmValid").toBool());
    QVERIFY(!motors[3].toMap().value("pwmValid").toBool());
    // ESC 尚未上报：转速/温度/电流无源（pwm 源已足以点亮 motorsValid）
    QVERIFY(!motors[0].toMap().value("rpmValid").toBool());
    QVERIFY(state.property("motorsValid").toBool());

    const int revisionAfterServo = state.property("motorsRevision").toInt();

    // ESC 遥测：M4 温度 0 哨兵（无传感器）→ 该项无效，其余全有效
    const int8_t temps[4] = {45, 50, 75, 0};
    const uint16_t currents[4] = {850, 900, 1000, 0};
    const uint16_t rpms[4] = {5200, 5300, 5400, 5500};
    state.handleMessage(escTelemetryMessage(temps, currents, rpms));

    QVERIFY(state.property("motorsRevision").toInt() > revisionAfterServo);
    const QVariantList after = state.property("motors").toList();
    QCOMPARE(after[0].toMap().value("rpm").toInt(), 5200);
    QCOMPARE(after[0].toMap().value("tempC").toInt(), 45);
    QVERIFY(qAbs(after[0].toMap().value("currentA").toDouble() - 8.5) < 0.001);
    QVERIFY(after[3].toMap().value("rpmValid").toBool());
    QVERIFY(!after[3].toMap().value("tempValid").toBool());
    QVERIFY(state.property("motorsValid").toBool());
}

// AUX（port=1）是云台/灯光等外设输出，不得顶掉 MAIN 电机读数
void TestVehicleState::auxPortServoOutputIsIgnored()
{
    VehicleState state;
    state.handleMessage(servoOutputRawMessage(1500, 1500, 1500, 1500));
    state.handleMessage(servoOutputRawMessage(900, 900, 900, 900, 1));
    const QVariantList motors = state.property("motors").toList();
    QCOMPARE(motors[0].toMap().value("pwmUs").toInt(), 1500);
    QCOMPARE(motors[3].toMap().value("pwmUs").toInt(), 1500);
}

// 动力遥测全源超时：motorsValid 翻 false，各分项 valid 同步失效
//（不把最后一次读数伪装成实时值）
void TestVehicleState::motorTelemetryBecomesStale()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(servoOutputRawMessage(1500, 1500, 1500, 1500));
    QVERIFY(state.property("motorsValid").toBool());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.property("motorsValid").toBool());
    const QVariantList motors = state.property("motors").toList();
    QVERIFY(!motors[0].toMap().value("pwmValid").toBool());
}

// 机体振动（L3）：初始无数据 valid=false（UI "—"），VIBRATION 到包后
// 三轴原值与三轴削波累计直读，重复到包以最新为准
void TestVehicleState::vibrationExposesAxesAndClipping()
{
    VehicleState state;
    QVERIFY(!state.vibrationValid());

    state.handleMessage(vibrationMessage(0.4f, 0.3f, 0.8f, 2, 0, 5));
    QVERIFY(state.vibrationValid());
    QVERIFY(qAbs(state.vibrationX() - 0.4) < 0.001);
    QVERIFY(qAbs(state.vibrationY() - 0.3) < 0.001);
    QVERIFY(qAbs(state.vibrationZ() - 0.8) < 0.001);
    QCOMPARE(state.vibrationClip0(), 2u);
    QCOMPARE(state.vibrationClip1(), 0u);
    QCOMPARE(state.vibrationClip2(), 5u);

    // 累计计数随包推进（单调不减语义由飞控侧保证，地面站直读不加工）
    state.handleMessage(vibrationMessage(0.5f, 0.6f, 0.7f, 3, 1, 5));
    QCOMPARE(state.vibrationClip0(), 3u);
    QCOMPARE(state.vibrationClip1(), 1u);
    QVERIFY(qAbs(state.vibrationZ() - 0.7) < 0.001);
}

// 振动数据过期：stale 窗口后 valid 翻 false（不把最后读数伪装成实时）
void TestVehicleState::vibrationBecomesStale()
{
    VehicleState state;
    state.setStaleTimeoutMs(20);
    state.handleMessage(vibrationMessage(0.4f, 0.3f, 0.8f, 0, 0, 0));
    QVERIFY(state.vibrationValid());

    QTest::qWait(60);
    state.expireStaleData();
    QVERIFY(!state.vibrationValid());
}

// 畸形包防御：非有限 float 整包拒绝（与姿态/HUD 同规），
// 有效位不点亮、旧值不被污染
void TestVehicleState::nonFiniteVibrationPacketIsRejected()
{
    VehicleState state;
    state.handleMessage(vibrationMessage(0.4f, 0.3f, 0.8f, 1, 2, 3));
    QVERIFY(state.vibrationValid());

    const float nanValue = std::numeric_limits<float>::quiet_NaN();
    state.handleMessage(vibrationMessage(nanValue, 0.3f, 0.8f, 9, 9, 9));
    QVERIFY(state.vibrationValid());
    QVERIFY(qAbs(state.vibrationX() - 0.4) < 0.001);
    QCOMPARE(state.vibrationClip0(), 1u);

    state.handleMessage(vibrationMessage(0.4f, std::numeric_limits<float>::infinity(), 0.8f, 9, 9, 9));
    QVERIFY(qAbs(state.vibrationY() - 0.3) < 0.001);
    QCOMPARE(state.vibrationClip1(), 2u);
}
