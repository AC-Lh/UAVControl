#pragma once

#include <QObject>

class TestVehicleState : public QObject
{
    Q_OBJECT
private slots:
    void heartbeatUpdatesModeAndArmed();
    // compid 只跟随飞控心跳：其他组件报文不得改变控制指令目标
    void componentIdTracksAutopilotHeartbeatOnly();
    void attitudeUpdatesDegrees();
    // 畸形包防御：超大 yaw O(1) 归一化、非有限姿态包整包拒绝
    void hugeYawNormalizesWithoutHang();
    void nonFiniteAttitudePacketIsRejected();
    // VFR_HUD 线上 float（airspeed/groundspeed/alt/climb）同族防御
    void nonFiniteHudPacketIsRejected();
    // GLOBAL_POSITION_INT 零坐标哨兵（无 GPS/EKF 原点）整包拒绝
    void zeroCoordinatePositionPacketIsRejected();
    void globalPositionUpdatesLocationAndAltitude();
    // 飞行轨迹：累积/去重/解锁沿清空/上限截断
    void flightTrailAccumulatesAndClearsOnArm();
    void flightTrailCapsAtLimit();
    void batteryUpdatesPowerState();
    void missionCurrentUpdatesSequence();
    void missionSequenceIsUnavailableWithoutReportedMission();
    void navControllerOutputUpdatesTarget();
    void navigationTargetBecomesStale();
    void computesHomeDistanceAndBearing();
    // Home 卡有效性的翻转必须发通知（2026-12-02 审查 S-01：原判据恒假）
    void homeNavigationInvalidatesWhenPositionStale();
    void zeroCoordinateHomePacketIsRejected();
    void staleAttitudeBecomesInvalid();
    void staleNavigationBecomesInvalid();
    void staleGpsBecomesInvalid();
    void staleBatteryBecomesInvalid();
    void homeRemainsValidWithoutRepeat();
    void staleLandedStateBecomesInvalid();
    void tracksWhetherAttitudeWasReceived();
    void radioStatusExposesReportedMetrics();
    void radioStatusBecomesStale();
    void systemSensorsDistinguishHealthStates();
    // 空速有效性 = SYS_STATUS 差压位三有（无传感器时 VFR_HUD 恒报 0 不可信）
    void airspeedValidFollowsDifferentialPressureBits();
    // 油门独立有效位（2026-10-29 THR 假读数修复）：仅 VFR_HUD 点亮 + 独立过期
    void throttleValidTracksVfrHudOnly();
    void sysStatusBecomesStaleMarksSensorsUnknown();
    void ekfFlagsBecomeStale();
    void flightInformationUsesTakeoffTime();
    void observedArmedDurationHasExplicitSource();
    void batteriesRemainSeparatedById();
    void batterySentinelsStayUnavailable();
    void sysStatusIsSingleBatteryFallback();
    // 回退项的来源字段在 SYS_STATUS 更新，列表信号必须同发（S-12）
    void sysStatusFallbackEmitsBatteriesChanged();
    void batteryCurrentUsesCentiampUnits();
    void gpsHdopSentinelIsUnavailable();
    void twoDFixDoesNotValidateGps();
    void statustextHistoryRetainsRecentMessages();
    void autopilotVersionDecodesFirmwareIdentity();
    // 动力遥测（2026-10-22 动力页签）：SERVO_OUTPUT_RAW + ESC_TELEMETRY_1_TO_4
    void servoAndEscTelemetryFeedMotors();
    void auxPortServoOutputIsIgnored();
    void motorTelemetryBecomesStale();
    // 机体振动（2026-10-23 L3：VIBRATION 消费）：原值直读 + stale + 畸形包防御
    void vibrationExposesAxesAndClipping();
    void vibrationBecomesStale();
    void nonFiniteVibrationPacketIsRejected();
};
