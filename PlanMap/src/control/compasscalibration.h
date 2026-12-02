#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/linkmanager.h"

#include <QMap>
#include <QString>
#include <QTimer>

class VehicleRegistry;
class VehicleState;

// 罗盘校准控制（MAV_CMD_DO_START_MAG_CAL / DO_ACCEPT_MAG_CAL / DO_CANCEL_MAG_CAL）。
//
// 与 FlightControl/MissionControl/ParameterControl 同构：同一控制门禁（enabled，
// 运行时恒启用）、同一发送方约定（sysid=255, compid=190）、同一 finishXxx 文案风格。
//
// 协议：
//   开始：GCS 发 COMMAND_LONG(42424, mask=0, retry=1, autosave=0) →
//         飞控 ACK 后进入校准状态，流式回 MAG_CAL_PROGRESS（msg 191）；
//   接受：GCS 发 COMMAND_LONG(42425, mask=0) → 飞控落盘并回 MAG_CAL_REPORT（msg 192）；
//   取消：GCS 发 COMMAND_LONG(42426, mask=0) → 飞控中止并回 MAG_CAL_REPORT。
//
// 状态：Idle → Pending（命令在途）→ Calibrating（收到 RUNNING 进度）→
//       WaitingAccept（校准成功，等操作员查看质量系数后接受——2026-10-26
//       评审 R1：手动确认模式不能受"校准超时"定时器追杀，独立长窗）→
//       Succeeded / Failed（REPORT / ACK / 超时）。
//
// 多罗盘（2026-10-26 评审 R2）：fmuv3 常有 2-3 个罗盘，mask=0 全选时飞控
// 按 compass_id 分发 PROGRESS/REPORT。逐罗盘记录、聚合展示（进度取最慢、
// 质量系数取最差、任一失败整体失败），不再只看 compass_id=0。
class CompassCalibration : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool calibrating READ calibrating NOTIFY stateChanged)
    Q_PROPERTY(bool canControl READ canControl NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(int statusCode READ statusCode NOTIFY stateChanged)
    Q_PROPERTY(int calStatus READ calStatus NOTIFY stateChanged)
    Q_PROPERTY(int progressPct READ progressPct NOTIFY stateChanged)
    Q_PROPERTY(double fitness READ fitness NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(QString lastReportText READ lastReportText NOTIFY stateChanged)
    // 已收到 REPORT 的罗盘数（UI 诊断与测试断言用）
    Q_PROPERTY(int reportedCompassCount READ reportedCompassCount NOTIFY stateChanged)

public:
    enum StatusCode {
        Idle = 0,
        Pending,
        Calibrating,
        Succeeded,
        Failed,
        WaitingAccept   // 校准成功、等操作员接受（5；QML 以此放行"接受/取消"）
    };
    Q_ENUM(StatusCode)

    CompassCalibration(LinkManager *links, VehicleRegistry *registry,
                       bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool calibrating() const { return m_calibrating; }
    bool canControl() const;
    QString blockReason() const;
    int statusCode() const { return static_cast<int>(m_statusCode); }
    int calStatus() const { return m_calStatus; }
    int progressPct() const { return m_progressPct; }
    double fitness() const { return m_fitness; }
    QString statusText() const { return m_statusText; }
    QString lastReportText() const { return m_lastReportText; }
    int reportedCompassCount() const { return m_compasses.size(); }

    void setAckTimeoutMs(int timeoutMs);
    void setCalTimeoutMs(int timeoutMs);
    void setAcceptTimeoutMs(int timeoutMs);

    Q_INVOKABLE bool startCalibration();
    Q_INVOKABLE bool acceptCalibration();
    Q_INVOKABLE bool cancelCalibration();
    Q_INVOKABLE void clearStatus();

signals:
    void stateChanged();

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinksChanged();
    void onTimeout();

private:
    // 逐罗盘记录（R2）：key = compass_id
    struct CompassRecord {
        int progressPct = 0;   // 最近一次 PROGRESS
        int calStatus = 0;     // MAG_CAL_STATUS 枚举
        double fitness = 0.0; // REPORT 里的拟合残差（%）
        double ofsX = 0.0;    // REPORT 偏移（展示用）
        double ofsY = 0.0;
        double ofsZ = 0.0;
        bool autosaved = false;
        bool reportReceived = false;
    };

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
    // Calibrating → WaitingAccept：校准旋转结束，质量系数就位等接受。
    // 停掉校准窗、起接受窗——原实现不收尾导致 60s 定时器把人工确认判成
    // "校准超时"（评审 R1）
    void enterWaitingAccept();
    // 从 m_compasses 重建聚合展示：进度取最慢、fitness 取最差、文本逐罗盘
    void rebuildAggregates();
    QString calStatusText(uint8_t status) const;
    QString commandResultText(uint8_t result) const;

    LinkManager *m_links = nullptr;
    VehicleRegistry *m_registry = nullptr;
    QTimer m_timeoutTimer;
    bool m_enabled = false;
    bool m_busy = false;
    bool m_calibrating = false;
    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    uint16_t m_pendingCommand = 0;
    // ACK 未回时的重发（项目硬约束：最多 2 次；收到 ACK 即停）
    static constexpr int kMaxRetries = 2;
    int m_retries = 0;
    mavlink_message_t m_pendingMessage{};
    bool m_hasPendingMessage = false;
    int m_calStatus = 0;        // MAG_CAL_STATUS 枚举值（聚合：任一失败取失败码，否则最慢态）
    int m_progressPct = 0;       // 0-100（聚合：最慢罗盘）
    double m_fitness = 0.0;     // 聚合：最差罗盘
    StatusCode m_statusCode = Idle;
    QString m_statusText;
    QString m_lastReportText;
    QString m_lastCommand;
    QMap<int, CompassRecord> m_compasses;   // key = compass_id（R2）
    int m_ackTimeoutMs = 3000;
    // 校准旋转窗（R3：60→120s——ArduPilot 两步各 30s+，弱磁/慢旋转需 90s+，
    // PROGRESS 心跳续命机制不变，超时只发生在"真无进度"时）
    int m_calTimeoutMs = 120000;
    // 待接受窗（R1：操作员查看质量系数、决定接受/取消的从容时间；链路断开
    // 与取消按钮仍可随时收口）
    int m_acceptTimeoutMs = 300000;
    QList<QMetaObject::Connection> m_vehicleConnections;
};
