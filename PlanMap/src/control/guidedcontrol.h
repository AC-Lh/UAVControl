#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/linkmanager.h"

#include <QMetaObject>
#include <QString>
#include <QTimer>

class VehicleRegistry;

// GUIDED 引导控制（2026-11-28：地图指点飞行 / 改高 / 改速 / 绕点 / ROI /
// 虚拟摇杆）。三条通道，与 ArduPilot 实际能力严格对齐（源码核实）：
//
//   1) 位置目标 SET_POSITION_TARGET_GLOBAL_INT（指点飞行 / 改高 / 绕点推进）：
//      没有 COMMAND_ACK，重复下发幂等，指令是否生效由飞控实际运动体现，
//      因此不走"等 ACK + 超时重发"，发出即记成功。
//   2) COMMAND_LONG（改速 / 设 ROI / 清除 ROI）：沿用 FlightControl 的
//      ACK + 超时重发惯例（未收到任何 ACK 才重发，收到 IN_PROGRESS 不重发）。
//   3) MANUAL_CONTROL（虚拟摇杆）：流式、无 ACK。ArduCopter 把它转发成
//      RC 通道覆盖（manual_override），只在 STABILIZE/ALT_HOLD/LOITER/
//      POSHOLD 这类读 RC 的模式生效，GUIDED/AUTO 下飞控直接忽略。
//
// 为什么不发 DO_REPOSITION：ArduPilot 的 command_long_stores_location 列了
// 它，但 mav_frame_for_command_long 没有对应帧映射，COMMAND_LONG 形态会被
// 判 UNSUPPORTED（COMMAND_INT 才认）——直接走位置目标报文最稳。
//
// 绕点为什么是客户端推进：ArduPilot 全仓没有 MAV_CMD_DO_ORBIT（grep 零命中），
// 只能由地面站按固定地速沿圆周逐点下发位置目标。
class GuidedControl : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool canControl READ canControl NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(StatusCode statusCode READ statusCode NOTIFY stateChanged)
    Q_PROPERTY(bool orbitActive READ orbitActive NOTIFY orbitChanged)
    Q_PROPERTY(double orbitRadius READ orbitRadius NOTIFY orbitChanged)
    // GCS-02：视觉降落任务进行中，地面站引导与机上制导会争抢同一
    // GUIDED setpoint。该标志由 main.cpp 跟随 VisionLink::taskActive 维护，
    // 置位时 blockReason() 拒绝所有引导/摇杆指令，避免两路目标交替。
    Q_PROPERTY(bool externalControlActive READ externalControlActive NOTIFY stateChanged)
    // 虚拟摇杆门禁与提示：必须做成 Q_PROPERTY（NOTIFY stateChanged），
    // 否则 QML 绑定只在启动时求值一次——链路连上/解锁后不会刷新，
    // "启用摇杆"会永远置灰、提示语永远停在"未连接"（2026-12-01 实证）。
    Q_PROPERTY(bool manualControlAllowed READ manualControlAllowed NOTIFY stateChanged)
    Q_PROPERTY(QString manualControlHint READ manualControlHint NOTIFY stateChanged)

public:
    enum StatusCode {
        Idle = 0,
        Pending,
        Succeeded,
        Failed
    };
    Q_ENUM(StatusCode)

    GuidedControl(LinkManager *links, VehicleRegistry *registry,
                  bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool canControl() const;
    QString blockReason() const;
    QString statusText() const { return m_statusText; }
    StatusCode statusCode() const { return m_statusCode; }
    bool orbitActive() const { return m_orbitActive; }
    double orbitRadius() const { return m_orbitRadius; }
    bool externalControlActive() const { return m_externalControlActive; }

    // 视觉任务占用控制权时置位；幂等，仅在状态变化时发 stateChanged。
    void setExternalControlActive(bool active);

    void setAckTimeoutMs(int timeoutMs);
    void setMaxRetries(int retries);

    // ---- 位置目标通道（无 ACK，发出即成功态）----
    Q_INVOKABLE bool gotoLocation(double lat, double lon, double altRel);
    Q_INVOKABLE bool changeAlt(double altRel);
    Q_INVOKABLE bool orbitStart(double radiusMeters);
    Q_INVOKABLE void orbitStop();

    // ---- 命令通道（ACK + 超时重发）----
    Q_INVOKABLE bool changeSpeed(double mps);
    Q_INVOKABLE bool roiLocation(double lat, double lon, double altRel);
    Q_INVOKABLE bool roiClear();

    // ---- 流式手动控制（虚拟摇杆）----
    // 参数顺序即签名顺序：pitch / roll / throttle / yaw。
    // pitch/roll/yaw ∈ [-1000, 1000]，throttle ∈ [0, 1000]（500 ≈ 悬停中位）
    //（2026-12-02 审查 S-17：原注释顺序与签名相反，错位传参不会编译报错）
    Q_INVOKABLE bool manualControl(int pitch, int roll, int throttle, int yaw);
    bool manualControlAllowed() const;
    QString manualControlHint() const;

    Q_INVOKABLE void clearStatus();

signals:
    void stateChanged();
    void orbitChanged();

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinksChanged();
    void onTimeout();
    void onOrbitTick();

private:
    bool ensureReady();
    bool ensureGuidedFlight();
    bool sendPositionTarget(double lat, double lon, double altRel,
                            const QString &label);
    bool sendCommandLong(const QString &label, uint16_t command,
                         float p1 = 0.0f, float p2 = 0.0f,
                         float p3 = 0.0f, float p4 = 0.0f,
                         float p5 = 0.0f, float p6 = 0.0f,
                         float p7 = 0.0f);
    void beginPending(const QString &label, uint16_t command);
    void finishSuccess(const QString &message);
    void finishFailure(const QString &message);
    QString guidedModeHint() const;
    void stopOrbitIfNeeded();
    void watchCurrentVehicle();

    LinkManager *m_links = nullptr;
    VehicleRegistry *m_registry = nullptr;
    bool m_enabled = false;
    bool m_externalControlActive = false;
    bool m_busy = false;
    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;

    // 命令通道（ACK）
    QTimer m_timeoutTimer;
    uint16_t m_pendingCommand = 0;
    int m_ackTimeoutMs = 3000;
    int m_retries = 0;
    int m_maxRetries = 2;
    mavlink_message_t m_pendingMessage{};
    bool m_hasPendingMessage = false;
    bool m_acknowledgedInProgress = false;
    StatusCode m_statusCode = Idle;
    QString m_statusText;
    QString m_lastCommand;

    // 绕点（客户端圆周推进）
    QTimer m_orbitTimer;
    bool m_orbitActive = false;
    double m_orbitCenterLat = 0.0;
    double m_orbitCenterLon = 0.0;
    double m_orbitAltRel = 0.0;
    double m_orbitRadius = 10.0;
    double m_orbitAngle = 0.0;

    QList<QMetaObject::Connection> m_vehicleConnections;
};
