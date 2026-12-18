#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/linkmanager.h"

#include <QStringList>
#include <QTimer>
#include <QMetaObject>

class VehicleRegistry;

class FlightControl : public QObject
{
    Q_OBJECT

    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool canControl READ canControl NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(QString lastCommand READ lastCommand NOTIFY stateChanged)
    Q_PROPERTY(int pendingCommand READ pendingCommand NOTIFY stateChanged)
    Q_PROPERTY(bool waitingForMode READ waitingForMode NOTIFY stateChanged)
    Q_PROPERTY(StatusCode statusCode READ statusCode NOTIFY stateChanged)
    Q_PROPERTY(QStringList availableModes READ availableModes CONSTANT)

public:
    enum StatusCode {
        Idle = 0,
        Pending,
        Succeeded,
        Failed
    };
    Q_ENUM(StatusCode)

    FlightControl(LinkManager *links, VehicleRegistry *registry,
                  bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool canControl() const;
    QString blockReason() const;
    QString statusText() const { return m_statusText; }
    QString lastCommand() const { return m_lastCommand; }
    int pendingCommand() const { return static_cast<int>(m_pendingCommand); }
    bool waitingForMode() const { return m_waitingForMode; }
    StatusCode statusCode() const { return m_statusCode; }
    QStringList availableModes() const;

    void setAckTimeoutMs(int timeoutMs);
    void setModeTimeoutMs(int timeoutMs);
    void setExecutingTimeoutMs(int timeoutMs);
    // 控制指令未收到任何 ACK 时的重发次数（默认 2，即最多发 3 次）。
    // 真机链路丢包时避免"一次丢失就报失败"；收到 IN_PROGRESS 后不重发。
    void setMaxRetries(int retries);
    int maxRetries() const { return m_maxRetries; }

    Q_INVOKABLE bool arm();
    Q_INVOKABLE bool disarm();
    Q_INVOKABLE bool takeoff(double altitudeMeters);
    Q_INVOKABLE bool setMode(const QString &mode);
    Q_INVOKABLE bool rtl();
    Q_INVOKABLE bool land();
    // UX-EF-05：地图右键「设为 Home」→ MAV_CMD_DO_SET_HOME（仅未解锁）
    Q_INVOKABLE bool setHome(double lat, double lon, double altMsl);
    Q_INVOKABLE void clearStatus();

signals:
    void stateChanged();

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinksChanged();
    void onTimeout();

private:
    bool ensureReady();
    bool ensureArmed();
    bool sendCommandLong(const QString &label, uint16_t command,
                         float p1 = 0.0f, float p2 = 0.0f,
                         float p3 = 0.0f, float p4 = 0.0f,
                         float p5 = 0.0f, float p6 = 0.0f,
                         float p7 = 0.0f);
    bool modeValue(const QString &mode, quint32 *customMode) const;
    void watchCurrentVehicle();
    // 空闲态状态文案重算（U1，2026-12-15）：链路/心跳变化时把启动态
    // "等待 MAVLink 链路"归零，或在不可控时同步为当前原因。
    void refreshIdleStatusText();
    void beginPending(const QString &label, uint16_t command);
    void finishSuccess(const QString &message);
    void finishFailure(const QString &message);
    QString normalizedMode(const QString &mode) const;

    LinkManager *m_links = nullptr;
    VehicleRegistry *m_registry = nullptr;
    QTimer m_timeoutTimer;
    bool m_enabled = false;
    bool m_busy = false;
    bool m_waitingForMode = false;
    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    uint16_t m_pendingCommand = 0;
    quint32 m_pendingMode = 0;
    QString m_pendingModeName;   // 待确认模式名（超时消息用，不从 label 反解）
    int m_ackTimeoutMs = 3000;
    int m_modeTimeoutMs = 5000;
    // IN_PROGRESS 之后飞控在"执行"（arm/takeoff 的前摇可达数秒），
    // 确认窗口切换到本值 —— 仍用 ackTimeout 会在受理阶段误判超时
    int m_executingTimeoutMs = 15000;
    // 超时重发（与 MissionControl 同一惯例）：仅在"未收到任何 ACK"时重发，
    // 飞控已回 IN_PROGRESS（执行中）后重发可能造成重复动作，必须禁止。
    int m_retries = 0;
    int m_maxRetries = 2;
    mavlink_message_t m_pendingMessage{};
    bool m_hasPendingMessage = false;
    bool m_acknowledgedInProgress = false;
    StatusCode m_statusCode = Idle;
    QString m_statusText;
    QString m_lastCommand;
    QList<QMetaObject::Connection> m_vehicleConnections;
};
