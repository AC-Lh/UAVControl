#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/mavlinklink.h"

#include <QTimer>
#include <QVariantList>
#include <QVector>

class VehicleRegistry;
class VehicleState;

// 任务上传控制（MAVLink Mission Protocol 上传方向）。
//
// 与 FlightControl 同构：同一 SITL 门禁（enabled）、同一发送方约定（sysid=255,
// compid=190）、同一 finishSuccess/finishFailure 文案风格。上传是主动控制指令，
// 不应绕开安全开关。
//
// 协议流程（ArduPilot / Mission Planner / QGC 惯例）：
//   GCS 发 MISSION_COUNT(N+1) → 飞控逐条回 MISSION_REQUEST_INT(seq)（旧版回
//   MISSION_REQUEST，载荷前缀与 INT 版一致，两者都接受）→ GCS 回
//   MISSION_ITEM_INT(seq) → ... → 飞控回 MISSION_ACK(ACCEPTED)。
//
// seq 0 是占位 home（cmd=16、坐标全 0）：ArduPilot 对 item0 的坐标不校验，
// 这样本地航点 seq 1..N 与飞控 WP1..N 天然对齐，UI 的"当前航点 x / y"无需换算。
//
// 状态机最小化：不设显式状态枚举，仅 busy + currentSeq + retries。
// 任务下载/清除不在本次范围（handleMessage 的 msgid 分支即扩展点）。
class MissionControl : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool canUpload READ canUpload NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(int uploadState READ uploadState NOTIFY stateChanged)
    Q_PROPERTY(int progressSent READ progressSent NOTIFY stateChanged)
    Q_PROPERTY(int progressTotal READ progressTotal NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)

public:
    enum UploadState {
        Idle = 0,
        Uploading,
        Succeeded,
        Failed
    };
    Q_ENUM(UploadState)

    MissionControl(MavlinkLink *link, VehicleRegistry *registry,
                   bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool canUpload() const;
    QString blockReason() const;
    int uploadState() const { return static_cast<int>(m_uploadState); }
    int progressSent() const { return m_progressSent; }
    int progressTotal() const { return m_progressTotal; }
    QString statusText() const { return m_statusText; }

    void setStepTimeoutMs(int timeoutMs);
    void setMaxRetries(int retries);

    Q_INVOKABLE bool uploadMission(const QVariantList &waypoints);

signals:
    void stateChanged();

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinkStateChanged(MavlinkLink::LinkState state);
    void onTimeout();

private:
    // 单个任务项的已解析载荷。frame/current/autocontinue 对所有项固定
    // （MAV_FRAME_GLOBAL_RELATIVE_ALT / 0 / 1），不再逐项存储。
    struct MissionItemRecord {
        uint16_t command = 0;
        float param1 = 0.0f;
        float param2 = 0.0f;
        float param3 = 0.0f;
        float param4 = 0.0f;
        int32_t x = 0;
        int32_t y = 0;
        float z = 0.0f;
    };

    void buildItems(const QVariantList &waypoints);
    void sendMissionCount();
    void sendItem(uint16_t seq);
    void finishSuccess(const QString &message);
    void finishFailure(const QString &message);
    QString missionAckText(uint8_t type) const;
    void watchCurrentVehicle();

    MavlinkLink *m_link = nullptr;
    VehicleRegistry *m_registry = nullptr;
    bool m_enabled = false;
    bool m_busy = false;
    UploadState m_uploadState = Idle;
    QString m_statusText;

    QTimer m_timeoutTimer;
    int m_stepTimeoutMs = 2000;
    int m_maxRetries = 3;
    int m_retries = 0;
    int m_currentSeq = 0;        // 下一个等待被请求的 seq
    int m_progressSent = 0;
    int m_progressTotal = 0;

    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    QVector<MissionItemRecord> m_items;

    QList<QMetaObject::Connection> m_vehicleConnections;
};
