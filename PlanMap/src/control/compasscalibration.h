#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/mavlinklink.h"

#include <QString>
#include <QTimer>

class VehicleRegistry;
class VehicleState;

// 罗盘校准控制（MAV_CMD_DO_START_MAG_CAL / DO_ACCEPT_MAG_CAL / DO_CANCEL_MAG_CAL）。
//
// 与 FlightControl/MissionControl/ParameterControl 同构：同一 SITL 门禁（enabled）、
// 同一发送方约定（sysid=255, compid=190）、同一 finishXxx 文案风格。
//
// 协议：
//   开始：GCS 发 COMMAND_LONG(42424, mask=0, retry=1, autosave=0) →
//         飞控 ACK 后进入校准状态，流式回 MAG_CAL_PROGRESS（msg 191）；
//   接受：GCS 发 COMMAND_LONG(42425, mask=0) → 飞控落盘并回 MAG_CAL_REPORT（msg 192）；
//   取消：GCS 发 COMMAND_LONG(42426, mask=0) → 飞控中止并回 MAG_CAL_REPORT。
//
// 状态：Idle → Pending（命令在途）→ Calibrating（收到 RUNNING 进度）→
//       Succeeded / Failed（收到 REPORT 或超时）。
class CompassCalibration : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool calibrating READ calibrating NOTIFY stateChanged)
    Q_PROPERTY(bool canControl READ canControl NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(int calStatus READ calStatus NOTIFY stateChanged)
    Q_PROPERTY(int progressPct READ progressPct NOTIFY stateChanged)
    Q_PROPERTY(double fitness READ fitness NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(QString lastReportText READ lastReportText NOTIFY stateChanged)

public:
    enum StatusCode {
        Idle = 0,
        Pending,
        Calibrating,
        Succeeded,
        Failed
    };
    Q_ENUM(StatusCode)

    CompassCalibration(MavlinkLink *link, VehicleRegistry *registry,
                       bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool calibrating() const { return m_calibrating; }
    bool canControl() const;
    QString blockReason() const;
    int calStatus() const { return m_calStatus; }
    int progressPct() const { return m_progressPct; }
    double fitness() const { return m_fitness; }
    QString statusText() const { return m_statusText; }
    QString lastReportText() const { return m_lastReportText; }

    void setAckTimeoutMs(int timeoutMs);
    void setCalTimeoutMs(int timeoutMs);

    Q_INVOKABLE bool startCalibration();
    Q_INVOKABLE bool acceptCalibration();
    Q_INVOKABLE bool cancelCalibration();
    Q_INVOKABLE void clearStatus();

signals:
    void stateChanged();

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinkStateChanged(MavlinkLink::LinkState state);
    void onTimeout();

private:
    bool ensureReady();
    bool sendCommandLong(const QString &label, uint16_t command,
                         float p1 = 0.0f, float p2 = 0.0f,
                         float p3 = 0.0f, float p4 = 0.0f,
                         float p5 = 0.0f, float p6 = 0.0f,
                         float p7 = 0.0f);
    void watchCurrentVehicle();
    void beginPending(const QString &label, uint16_t command);
    void finishSuccess(const QString &message);
    void finishFailure(const QString &message);
    QString calStatusText(uint8_t status) const;
    QString commandResultText(uint8_t result) const;

    MavlinkLink *m_link = nullptr;
    VehicleRegistry *m_registry = nullptr;
    QTimer m_timeoutTimer;
    bool m_enabled = false;
    bool m_busy = false;
    bool m_calibrating = false;
    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    uint16_t m_pendingCommand = 0;
    int m_calStatus = 0;        // MAG_CAL_STATUS 枚举值
    int m_progressPct = 0;      // 0-100
    double m_fitness = 0.0;
    StatusCode m_statusCode = Idle;
    QString m_statusText;
    QString m_lastReportText;
    QString m_lastCommand;
    int m_ackTimeoutMs = 3000;
    int m_calTimeoutMs = 60000; // 校准整体超时（用户操作旋转耗时）
    QList<QMetaObject::Connection> m_vehicleConnections;
};
