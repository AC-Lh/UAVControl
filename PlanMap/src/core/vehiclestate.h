#pragma once

#include "../link/mavlinkchannel.h"

#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QVariant>
#include <QVector>

class VehicleState : public QObject
{
    Q_OBJECT

    Q_PROPERTY(int sysid READ sysid NOTIFY identityChanged)
    Q_PROPERTY(int componentId READ componentId NOTIFY identityChanged)
    Q_PROPERTY(int vehicleType READ vehicleType NOTIFY heartbeatChanged)
    Q_PROPERTY(int autopilotType READ autopilotType NOTIFY heartbeatChanged)
    Q_PROPERTY(QString flightMode READ flightMode NOTIFY heartbeatChanged)
    Q_PROPERTY(quint32 customMode READ customMode NOTIFY heartbeatChanged)
    Q_PROPERTY(bool armed READ armed NOTIFY heartbeatChanged)
    Q_PROPERTY(bool heartbeatValid READ heartbeatValid NOTIFY heartbeatValidChanged)

    Q_PROPERTY(double roll READ roll NOTIFY attitudeChanged)
    Q_PROPERTY(double pitch READ pitch NOTIFY attitudeChanged)
    Q_PROPERTY(double yaw READ yaw NOTIFY attitudeChanged)
    // 偏航角速度（ATTITUDE.yawspeed，rad/s → 度/秒）：设计稿 ATT 卡"偏航速率"行
    Q_PROPERTY(double yawSpeed READ yawSpeed NOTIFY attitudeChanged)
    Q_PROPERTY(bool attitudeReceived READ attitudeReceived NOTIFY attitudeChanged)
    Q_PROPERTY(bool attitudeValid READ attitudeValid NOTIFY attitudeValidChanged)

    Q_PROPERTY(double heading READ heading NOTIFY navigationChanged)
    Q_PROPERTY(double groundSpeed READ groundSpeed NOTIFY navigationChanged)
    // 空速（VFR_HUD.airspeed，m/s）：设计稿 ASPD 卡/竖条消费；未上报时由
    // navigationValid 门控显示无效态，不伪装 0
    Q_PROPERTY(double airspeed READ airspeed NOTIFY navigationChanged)
    // 空速数据有效性（impeccable critique 2026-10-20）：SYS_STATUS 传感器位图
    // 差压位 present+enabled+health 三有才算数。ArduPilot 未装空速传感器时
    // VFR_HUD.airspeed 恒报 0，navigationValid 区分不了"无传感器"与"读数 0"——
    // 空速卡按本位门控显示 "—"，不把无数据伪装成 0 m/s（真实状态优先）。
    Q_PROPERTY(bool airspeedValid READ airspeedValid NOTIFY sysStatusChanged)
    Q_PROPERTY(double throttle READ throttle NOTIFY navigationChanged)
    // 油门有效性（真实状态优先）：throttle 唯一来源是 VFR_HUD，navigationValid
    // 会被 GLOBAL_POSITION_INT 单独点亮——不区分的话，飞控不发 VFR_HUD 时
    // 油门柱显示假 0% 而非"无数据"。独立 valid 位 + 独立 stale 计时
    //（同 radioStatusValid 模式）。
    Q_PROPERTY(bool throttleValid READ throttleValid NOTIFY throttleValidChanged)
    Q_PROPERTY(double climbRate READ climbRate NOTIFY navigationChanged)
    Q_PROPERTY(double altitude READ altitude NOTIFY navigationChanged)
    Q_PROPERTY(bool navigationValid READ navigationValid NOTIFY navigationValidChanged)
    Q_PROPERTY(bool missionCurrentValid READ missionCurrentValid NOTIFY missionChanged)
    Q_PROPERTY(int currentWaypoint READ currentWaypoint NOTIFY missionChanged)
    Q_PROPERTY(int missionTotal READ missionTotal NOTIFY missionChanged)
    Q_PROPERTY(bool navigationTargetValid READ navigationTargetValid NOTIFY navigationTargetChanged)
    Q_PROPERTY(double targetDistance READ targetDistance NOTIFY navigationTargetChanged)
    Q_PROPERTY(double targetBearing READ targetBearing NOTIFY navigationTargetChanged)
    Q_PROPERTY(bool homeNavigationValid READ homeNavigationValid NOTIFY homeNavigationChanged)
    Q_PROPERTY(double homeDistance READ homeDistance NOTIFY homeNavigationChanged)
    Q_PROPERTY(double homeBearing READ homeBearing NOTIFY homeNavigationChanged)

    Q_PROPERTY(double lat READ lat NOTIFY positionChanged)
    Q_PROPERTY(double lon READ lon NOTIFY positionChanged)
    Q_PROPERTY(double altRel READ altRel NOTIFY positionChanged)
    Q_PROPERTY(double altMsl READ altMsl NOTIFY positionChanged)
    Q_PROPERTY(int groundCourse READ groundCourse NOTIFY positionChanged)
    Q_PROPERTY(bool positionValid READ positionValid NOTIFY positionValidChanged)
    // 飞行轨迹（历史位置点）：[{lat, lon}, ...]，解锁沿清空重新累积
    Q_PROPERTY(QVariantList flightTrail READ flightTrail NOTIFY trailChanged)

    Q_PROPERTY(int gpsFixType READ gpsFixType NOTIFY gpsChanged)
    Q_PROPERTY(int satellitesVisible READ satellitesVisible NOTIFY gpsChanged)
    Q_PROPERTY(double hdop READ hdop NOTIFY gpsChanged)
    Q_PROPERTY(bool hdopValid READ hdopValid NOTIFY gpsChanged)
    Q_PROPERTY(QVariantList batteries READ batteries NOTIFY batteriesChanged)
    Q_PROPERTY(bool gpsValid READ gpsValid NOTIFY gpsValidChanged)

    Q_PROPERTY(double batteryVoltage READ batteryVoltage NOTIFY batteryChanged)
    Q_PROPERTY(double batteryCurrent READ batteryCurrent NOTIFY batteryChanged)
    Q_PROPERTY(int batteryRemaining READ batteryRemaining NOTIFY batteryChanged)
    Q_PROPERTY(int batteryCellCount READ batteryCellCount NOTIFY batteryChanged)
    Q_PROPERTY(bool batteryValid READ batteryValid NOTIFY batteryValidChanged)

    Q_PROPERTY(bool radioStatusValid READ radioStatusValid NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioRssi READ radioRssi NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioRemoteRssi READ radioRemoteRssi NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioTxBuffer READ radioTxBuffer NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioNoise READ radioNoise NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioRemoteNoise READ radioRemoteNoise NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioRxErrors READ radioRxErrors NOTIFY radioStatusChanged)
    Q_PROPERTY(int radioFixedErrors READ radioFixedErrors NOTIFY radioStatusChanged)

    Q_PROPERTY(bool sysStatusValid READ sysStatusValid NOTIFY sysStatusChanged)
    Q_PROPERTY(QVariantList sensorHealth READ sensorHealth NOTIFY sysStatusChanged)
    Q_PROPERTY(bool ekfStatusValid READ ekfStatusValid NOTIFY ekfStatusChanged)
    Q_PROPERTY(int ekfStatusFlags READ ekfStatusFlags NOTIFY ekfStatusChanged)

    Q_PROPERTY(bool flightTimeValid READ flightTimeValid NOTIFY flightTimeChanged)
    Q_PROPERTY(double flightTimeSeconds READ flightTimeSeconds NOTIFY flightTimeChanged)
    Q_PROPERTY(QString flightTimeSource READ flightTimeSource NOTIFY flightTimeChanged)

    Q_PROPERTY(double homeLat READ homeLat NOTIFY homeChanged)
    Q_PROPERTY(double homeLon READ homeLon NOTIFY homeChanged)
    Q_PROPERTY(bool homeValid READ homeValid NOTIFY homeChanged)
    Q_PROPERTY(int landedState READ landedState NOTIFY landedStateChanged)
    Q_PROPERTY(bool landedStateValid READ landedStateValid NOTIFY landedStateChanged)

    Q_PROPERTY(QString lastStatustext READ lastStatustext NOTIFY statustextChanged)
    Q_PROPERTY(int statustextSeverity READ statustextSeverity NOTIFY statustextChanged)
    // 近期 statustext 历史（2026-10-26 评审 M5）：PreArm 检查失败常连发
    // 多条，只留最后一条会让操作员漏看前因。环形缓冲容量 5，条目
    // {text, severity}，QML 告警时间线消费完整序列（告警条仍显示最后一条）
    Q_PROPERTY(QVariantList statustextHistory READ statustextHistory
               NOTIFY statustextChanged)

    // 固件识别（AUTOPILOT_VERSION，注册沿主动索取）。静态事实语义：
    // 不随 stale 计时失效（同 autopilotType），车辆对象回收重连后
    // 由注册沿重新索取刷新。无源时 firmwareValid=false，UI 显示 "—"。
    Q_PROPERTY(bool firmwareValid READ firmwareValid NOTIFY firmwareChanged)
    Q_PROPERTY(QString firmwareVersion READ firmwareVersion NOTIFY firmwareChanged)
    Q_PROPERTY(QString firmwareGitHash READ firmwareGitHash NOTIFY firmwareChanged)
    Q_PROPERTY(int boardVersion READ boardVersion NOTIFY firmwareChanged)

    // 动力遥测（2026-10-22 动力页签新增）：SERVO_OUTPUT_RAW（MAIN 1-4 输出
    // PWM）+ ESC_TELEMETRY_1_TO_4（转速/温度/电流）。每项分字段带 valid 位——
    // 电调不发遥测时对应项 false，UI 显示 "—"（真实状态优先，不伪装读数）。
    // 元素固定 4 个（{index, pwmUs, pwmValid, rpm, rpmValid, tempC,
    // tempValid, currentA, currentValid}），UI 卡片骨架不随包重建。
    Q_PROPERTY(QVariantList motors READ motors NOTIFY motorsChanged)
    // 每次电机数据实际变化自增：QVariantList 读取不建立绑定依赖，QML
    // 侧由 revision 驱动显式刷新（missionRevision 同款模式，防 10Hz 包
    // 整卡重建 delegate）
    Q_PROPERTY(int motorsRevision READ motorsRevision NOTIFY motorsRevisionChanged)
    // 动力遥测新鲜度汇总：PWM 或 ESC 任一源在 stale 窗口期内（NOTIFY 复用
    // motorsChanged）
    Q_PROPERTY(bool motorsValid READ motorsValid NOTIFY motorsChanged)

    // 机体振动（2026-10-23 L3：VIBRATION 消息消费）：三轴振动水平（m/s²，
    // ArduPilot 报文原值）与三轴加速度计削波累计计数。该流默认不常发，
    // 链路层首连时经 SET_MESSAGE_INTERVAL 请求 1Hz。无效/过期
    // vibrationValid=false，UI 显示 "—" 不伪装 0（真实状态优先）。
    Q_PROPERTY(bool vibrationValid READ vibrationValid NOTIFY vibrationChanged)
    Q_PROPERTY(double vibrationX READ vibrationX NOTIFY vibrationChanged)
    Q_PROPERTY(double vibrationY READ vibrationY NOTIFY vibrationChanged)
    Q_PROPERTY(double vibrationZ READ vibrationZ NOTIFY vibrationChanged)
    Q_PROPERTY(quint32 vibrationClip0 READ vibrationClip0 NOTIFY vibrationChanged)
    Q_PROPERTY(quint32 vibrationClip1 READ vibrationClip1 NOTIFY vibrationChanged)
    Q_PROPERTY(quint32 vibrationClip2 READ vibrationClip2 NOTIFY vibrationChanged)

public:
    explicit VehicleState(QObject *parent = nullptr);
    explicit VehicleState(quint8 sysid, QObject *parent);

    void handleMessage(const mavlink_message_t &msg);
    void setStaleTimeoutMs(int timeoutMs);
    void setStaleTimeout(int timeoutMs) { setStaleTimeoutMs(timeoutMs); }
    void expireStaleData();
    void checkStale() { expireStaleData(); }

    // 飞行模式单一权威表（2026-12-02 审查 S-15）：名字↔custom_mode 的
    // 双向映射只在本类维护，控制类一律查表，禁止各自复制
    static QString flightModeName(quint32 customMode);
    // 名字→custom_mode；未知名字返回 0xFFFFFFFF
    static quint32 customModeForName(const QString &name);

    int sysid() const { return m_sysid; }
    int componentId() const { return m_componentId; }
    int vehicleType() const { return m_vehicleType; }
    int autopilotType() const { return m_autopilotType; }
    QString flightMode() const { return m_flightMode; }
    quint32 customMode() const { return m_customMode; }
    bool armed() const { return m_armed; }
    bool heartbeatValid() const { return m_heartbeatValid; }

    // 距上次心跳的静默时长（毫秒）。-1 = 从未收到心跳。
    // 供 VehicleRegistry 判断"断开的车辆"（静默超宽限期 → 回收对象）。
    qint64 heartbeatSilenceMs() const
    {
        return m_heartbeatAge.isValid() ? m_heartbeatAge.elapsed() : -1;
    }

    double roll() const { return m_roll; }
    double pitch() const { return m_pitch; }
    double yaw() const { return m_yaw; }
    double yawSpeed() const { return m_yawSpeed; }
    bool attitudeReceived() const { return m_attitudeReceived; }
    bool attitudeValid() const { return m_attitudeValid; }

    double heading() const { return m_heading; }
    double groundSpeed() const { return m_groundSpeed; }
    double airspeed() const { return m_airspeed; }
    bool airspeedValid() const { return m_airspeedValid; }
    double throttle() const { return m_throttle; }
    bool throttleValid() const { return m_throttleValid; }
    double climbRate() const { return m_climbRate; }
    double altitude() const { return m_altitude; }
    bool navigationValid() const { return m_navigationValid; }
    bool missionCurrentValid() const { return m_missionCurrentValid; }
    int currentWaypoint() const { return m_currentWaypoint; }
    int missionTotal() const { return m_missionTotal; }
    bool navigationTargetValid() const { return m_navigationTargetValid; }
    double targetDistance() const { return m_targetDistance; }
    double targetBearing() const { return m_targetBearing; }
    bool homeNavigationValid() const { return m_homeNavigationValid; }
    double homeDistance() const { return m_homeDistance; }
    double homeBearing() const { return m_homeBearing; }

    double lat() const { return m_lat; }
    double lon() const { return m_lon; }
    double altRel() const { return m_altRel; }
    double altMsl() const { return m_altMsl; }
    int groundCourse() const { return m_groundCourse; }
    bool positionValid() const { return m_positionValid; }
    QVariantList flightTrail() const { return m_trail; }
    // 手动清空轨迹（自动清空在解锁沿，见 HEARTBEAT 处理）
    Q_INVOKABLE void clearTrail();

    int gpsFixType() const { return m_gpsFixType; }
    int satellitesVisible() const { return m_satellitesVisible; }
    double hdop() const { return m_hdop; }
    bool hdopValid() const { return m_hdopValid; }
    QVariantList batteries() const;
    bool gpsValid() const { return m_gpsValid; }

    double batteryVoltage() const { return m_batteryVoltage; }
    double batteryCurrent() const { return m_batteryCurrent; }
    int batteryRemaining() const { return m_batteryRemaining; }
    int batteryCellCount() const { return m_batteryCellCount; }
    bool batteryValid() const { return m_batteryValid; }

    bool radioStatusValid() const { return m_radioStatusValid; }
    int radioRssi() const { return m_radioRssi; }
    int radioRemoteRssi() const { return m_radioRemoteRssi; }
    int radioTxBuffer() const { return m_radioTxBuffer; }
    int radioNoise() const { return m_radioNoise; }
    int radioRemoteNoise() const { return m_radioRemoteNoise; }
    int radioRxErrors() const { return m_radioRxErrors; }
    int radioFixedErrors() const { return m_radioFixedErrors; }

    bool sysStatusValid() const { return m_sysStatusValid; }
    QVariantList sensorHealth() const { return m_sensorHealth; }
    bool ekfStatusValid() const { return m_ekfStatusValid; }
    int ekfStatusFlags() const { return m_ekfStatusFlags; }

    bool flightTimeValid() const { return m_flightTimeValid; }
    double flightTimeSeconds() const;
    QString flightTimeSource() const { return m_flightTimeSource; }

    double homeLat() const { return m_homeLat; }
    double homeLon() const { return m_homeLon; }
    bool homeValid() const { return m_homeValid; }
    int landedState() const { return m_landedState; }
    bool landedStateValid() const { return m_landedStateValid; }

    QString lastStatustext() const { return m_lastStatustext; }
    int statustextSeverity() const { return m_statustextSeverity; }
    QVariantList statustextHistory() const;

    bool firmwareValid() const { return m_firmwareValid; }
    QString firmwareVersion() const { return m_firmwareVersion; }
    QString firmwareGitHash() const { return m_firmwareGitHash; }
    int boardVersion() const { return m_boardVersion; }

    QVariantList motors() const { return m_motorsCache; }
    int motorsRevision() const { return m_motorsRevision; }
    bool motorsValid() const { return m_motorsValid; }

    bool vibrationValid() const { return m_vibrationValid; }
    double vibrationX() const { return m_vibrationX; }
    double vibrationY() const { return m_vibrationY; }
    double vibrationZ() const { return m_vibrationZ; }
    quint32 vibrationClip0() const { return m_vibrationClip0; }
    quint32 vibrationClip1() const { return m_vibrationClip1; }
    quint32 vibrationClip2() const { return m_vibrationClip2; }

signals:
    void identityChanged();
    void heartbeatChanged();
    void heartbeatValidChanged();
    void attitudeChanged();
    void attitudeValidChanged();
    void navigationChanged();
    void navigationValidChanged();
    void throttleValidChanged();
    void missionChanged();
    void navigationTargetChanged();
    void homeNavigationChanged();
    void positionChanged();
    void positionValidChanged();
    void trailChanged();
    void gpsChanged();
    void gpsValidChanged();
    void batteriesChanged();
    void batteryChanged();
    void batteryValidChanged();
    void radioStatusChanged();
    void sysStatusChanged();
    void ekfStatusChanged();
    void flightTimeChanged();
    void homeChanged();
    void landedStateChanged();
    void statustextChanged();
    void firmwareChanged();
    void motorsChanged();
    void motorsRevisionChanged();
    void vibrationChanged();

private:
    // 动力遥测单电机记录：两层有效性——记录层（最近包里该通道是否上报）
    // 与新鲜度层（updateMotors 汇总时叠加 stale 窗口判定）
    struct MotorRecord {
        quint16 pwmUs = 0;          // SERVO_OUTPUT_RAW servo1..4_raw（μs）
        bool pwmValid = false;      // 最近包中该通道 > 0（未配置通道报 0）
        quint16 rpm = 0;            // ESC_TELEMETRY eRPM（0 = 停转，合法读数）
        bool rpmValid = false;
        quint8 tempC = 0;           // ESC 温度（摄氏，uint8；0 = 无传感器哨兵）
        bool tempValid = false;
        double currentA = 0.0;      // ESC 电流（消息 cA → A，与电池同惯例）
        bool currentValid = false;
    };

    struct BatteryRecord {
        int id = 0;
        double voltage = 0.0;
        bool voltageValid = false;
        QVariantList cellVoltages;
        double current = -1.0;
        bool currentValid = false;
        int remaining = -1;
        bool remainingValid = false;
        int consumedMah = -1;
        bool consumedValid = false;
        QElapsedTimer age;
        bool valid = false;
    };

    void updateIdentity(const mavlink_message_t &msg);
    // ---- 入站消息按类型分派（R1 2026-12-03 拆分）----
    // 顶层 switch 只做分派；每个 handler 只负责"解析 → 赋值 → 新鲜度计时 →
    // 有效性翻转 → 发信号"，且顺序必须与本文件拆分前逐行一致（同类型消息内的
    // 赋值/emit 顺序是 QML 刷新契约）。
    void handleHeartbeat(const mavlink_message_t &msg);
    void handleAttitude(const mavlink_message_t &msg);
    void handleVfrHud(const mavlink_message_t &msg);
    void handleGlobalPositionInt(const mavlink_message_t &msg);
    void handleGpsRawInt(const mavlink_message_t &msg);
    void handleSysStatus(const mavlink_message_t &msg);
    void handleRadioStatus(const mavlink_message_t &msg);
    void handleEkfStatusReport(const mavlink_message_t &msg);
    void handleFlightInformation(const mavlink_message_t &msg);
    void handleBatteryStatus(const mavlink_message_t &msg);
    // 单条 BATTERY_STATUS → 电池记录（cells 回传给调用方维护电芯数）
    void updateBatteryRecord(BatteryRecord *rec,
                             const mavlink_battery_status_t &battery,
                             QVariantList *cells);
    void handleMissionCurrent(const mavlink_message_t &msg);
    void handleNavControllerOutput(const mavlink_message_t &msg);
    void handleServoOutputRaw(const mavlink_message_t &msg);
    void handleEscTelemetry(const mavlink_message_t &msg);
    void handleVibration(const mavlink_message_t &msg);
    void handleHomePosition(const mavlink_message_t &msg);
    void handleExtendedSysState(const mavlink_message_t &msg);
    void handleStatustext(const mavlink_message_t &msg);
    void handleAutopilotVersion(const mavlink_message_t &msg);
    BatteryRecord *batteryRecordById(int id);
    void updateSensorHealth(quint32 present, quint32 enabled, quint32 health);
    void markSensorsUnknown();
    void updateHomeNavigation();
    void markAttitudeStale();
    void markPositionStale();
    void markHeartbeatStale();
    void appendTrailPoint(double lat, double lon);
    // 重建 motors 缓存并按需广播（数据与缓存全等时静默，防过期检查周期
    // 空转发信号；stale 窗口判定在重建时叠加）
    void updateMotors();

    int m_sysid = 0;
    int m_componentId = 0;

    int m_vehicleType = 0;
    int m_autopilotType = 0;
    QString m_flightMode = QStringLiteral("—");
    quint32 m_customMode = 0;
    bool m_armed = false;
    bool m_heartbeatValid = false;
    QElapsedTimer m_heartbeatAge;

    double m_roll = 0.0;
    double m_pitch = 0.0;
    double m_yaw = 0.0;
    double m_yawSpeed = 0.0;
    bool m_attitudeReceived = false;
    bool m_attitudeValid = false;
    QElapsedTimer m_attitudeAge;

    double m_heading = 0.0;
    double m_groundSpeed = 0.0;
    double m_airspeed = 0.0;
    bool m_airspeedValid = false;
    double m_throttle = 0.0;
    bool m_throttleValid = false;
    QElapsedTimer m_throttleAge;
    double m_climbRate = 0.0;
    double m_altitude = 0.0;
    bool m_navigationValid = false;
    QElapsedTimer m_navigationAge;

    bool m_missionCurrentValid = false;
    int m_currentWaypoint = -1;
    int m_missionTotal = -1;
    QElapsedTimer m_missionCurrentAge;

    bool m_navigationTargetValid = false;
    double m_targetDistance = 0.0;
    double m_targetBearing = 0.0;
    QElapsedTimer m_navigationTargetAge;

    double m_lat = 0.0;
    double m_lon = 0.0;
    double m_altRel = 0.0;
    double m_altMsl = 0.0;
    int m_groundCourse = 0;
    bool m_positionValid = false;
    QElapsedTimer m_positionAge;

    // 飞行轨迹环形缓冲：解锁沿清空，超上限丢最旧
    QVariantList m_trail;
    static constexpr int kMaxTrailPoints = 600;

    int m_gpsFixType = 0;
    int m_satellitesVisible = 0;
    double m_hdop = 0.0;
    bool m_hdopValid = false;
    bool m_gpsValid = false;
    QElapsedTimer m_gpsAge;

    double m_batteryVoltage = 0.0;
    double m_batteryCurrent = 0.0;
    int m_batteryRemaining = -1;
    int m_batteryCellCount = 0;
    bool m_batteryValid = false;
    QElapsedTimer m_batteryAge;

    QVector<BatteryRecord> m_batteryRecords;
    bool m_batteryStatusSeen = false;
    bool m_sysVoltageValid = false;
    bool m_sysCurrentValid = false;
    bool m_sysRemainingValid = false;

    bool m_radioStatusValid = false;
    int m_radioRssi = -1;
    int m_radioRemoteRssi = -1;
    int m_radioTxBuffer = -1;
    int m_radioNoise = -1;
    int m_radioRemoteNoise = -1;
    int m_radioRxErrors = 0;
    int m_radioFixedErrors = 0;
    QElapsedTimer m_radioStatusAge;

    bool m_sysStatusValid = false;
    QVariantList m_sensorHealth;
    QElapsedTimer m_sysStatusAge;

    bool m_ekfStatusValid = false;
    int m_ekfStatusFlags = 0;
    QElapsedTimer m_ekfStatusAge;

    bool m_flightTimeValid = false;
    double m_flightBaseSeconds = 0.0;
    QString m_flightTimeSource;
    QElapsedTimer m_flightTimer;
    bool m_flightTimerActive = false;
    bool m_hasTakeoffReference = false;
    // 计时激活期间每秒补发 flightTimeChanged：该值每秒都在变，而解锁沿/
    // 上锁沿之外无人发通知，QML 普通绑定会整个飞行过程冻结
    QTimer m_flightTicker;

    double m_homeLat = 0.0;
    double m_homeLon = 0.0;
    // HOME_POSITION 是边沿消息（仅 Home 变化时下发），不做 stale 过期：
    // 过期会误伤长时间静止的 Home（见 tst_vehiclestate homeRemainsValidWithoutRepeat）。
    // Home 卡的有效性由 homeValid && positionValid 派生，位置失效即翻假。
    bool m_homeValid = false;

    bool m_homeNavigationValid = false;
    double m_homeDistance = 0.0;
    double m_homeBearing = 0.0;

    int m_landedState = MAV_LANDED_STATE_UNDEFINED;
    bool m_landedStateValid = false;
    QElapsedTimer m_landedStateAge;

    QString m_lastStatustext;
    int m_statustextSeverity = 0;

    // statustext 历史环形缓冲（M5）：新条目尾插，超限丢最旧
    struct StatustextRecord {
        QString text;
        int severity = 0;
    };
    static constexpr int kMaxStatustextHistory = 5;
    QVector<StatustextRecord> m_statustextHistory;

    bool m_firmwareValid = false;
    QString m_firmwareVersion;
    QString m_firmwareGitHash;
    int m_boardVersion = 0;

    // 动力遥测（固定 4 电机：四旋翼 MAIN 1-4）
    static constexpr int kMotorCount = 4;
    MotorRecord m_motors[kMotorCount];
    QElapsedTimer m_pwmAge;
    QElapsedTimer m_escAge;
    bool m_pwmSeen = false;
    bool m_escSeen = false;
    bool m_motorsValid = false;
    int m_motorsRevision = 0;
    QVariantList m_motorsCache;

    // 机体振动：VIBRATION 原值直读，stale 窗口与其他遥测同规
    double m_vibrationX = 0.0;
    double m_vibrationY = 0.0;
    double m_vibrationZ = 0.0;
    quint32 m_vibrationClip0 = 0;
    quint32 m_vibrationClip1 = 0;
    quint32 m_vibrationClip2 = 0;
    bool m_vibrationValid = false;
    QElapsedTimer m_vibrationAge;

    int m_staleTimeoutMs = 3000;
};
