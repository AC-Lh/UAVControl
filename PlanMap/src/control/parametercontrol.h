#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/linkmanager.h"

#include <QHash>
#include <QString>
#include <QTimer>
#include <QVariantList>

class VehicleRegistry;
class VehicleState;

// 参数读取/写入控制（MAVLink Parameter Protocol）。
//
// 与 FlightControl/MissionControl 同构：同一 SITL 门禁（enabled）、同一发送方
// 约定（sysid=255, compid=190）、同一 finishXxx 文案风格。
//
// 协议：
//   读取全部：GCS 发 PARAM_REQUEST_LIST → 飞控流式回 PARAM_VALUE →
//             无"结束"标记，靠静默超时（默认 1500ms 无新值）判完成；
//   单条读：GCS 发 PARAM_REQUEST_READ(param_id) → 等同名 PARAM_VALUE；
//   写：GCS 发 PARAM_SET(param_id, value, type) → 飞控回 PARAM_VALUE，
//       名称匹配且值在容差内（ArduPilot 值经 float 通道，1e-4 相对）才算
//       成功；type 回传飞控原发的 MAV_PARAM_TYPE（写入时用缓存的类型，
//       无缓存默认 REAL32）。
//
// 存储：QHash<名称, {value, type}>，同名后到覆盖先到。
class ParameterControl : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool canControl READ canControl NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(int bulkState READ bulkState NOTIFY stateChanged)
    Q_PROPERTY(int singleState READ singleState NOTIFY stateChanged)
    Q_PROPERTY(int progressReceived READ progressReceived NOTIFY stateChanged)
    Q_PROPERTY(int paramCount READ paramCount NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)

public:
    // 读取全部（流式收值）状态
    enum BulkState {
        BulkIdle = 0,
        BulkReading,
        BulkSucceeded,
        BulkFailed
    };
    Q_ENUM(BulkState)

    // 单条读/写状态（共用一个枚举：同一时刻至多一条在途）
    enum SingleState {
        SingleIdle = 0,
        SinglePending,
        SingleSucceeded,
        SingleFailed
    };
    Q_ENUM(SingleState)

    ParameterControl(LinkManager *links, VehicleRegistry *registry,
                     bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool canControl() const;
    QString blockReason() const;
    int bulkState() const { return static_cast<int>(m_bulkState); }
    int singleState() const { return static_cast<int>(m_singleState); }
    int progressReceived() const { return m_progressReceived; }
    int paramCount() const { return m_params.size(); }
    QString statusText() const { return m_statusText; }

    void setQuietTimeoutMs(int timeoutMs);
    void setStepTimeoutMs(int timeoutMs);

    Q_INVOKABLE bool requestAll();
    Q_INVOKABLE bool requestRead(const QString &name);
    Q_INVOKABLE bool setParam(const QString &name, double value);
    // 按名称升序 + 子串过滤（大小写不敏感），每项 {name, value, type}
    Q_INVOKABLE QVariantList paramList(const QString &filter) const;
    Q_INVOKABLE double paramValue(const QString &name) const;

signals:
    void stateChanged();
    void paramValueChanged(const QString &name);

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinksChanged();
    void onQuietTimeout();
    void onStepTimeout();

private:
    enum class Direction {
        None,
        BulkRead,
        ReadOne,
        WriteOne
    };

    struct ParamRecord {
        double value = 0.0;
        uint8_t type = MAV_PARAM_TYPE_REAL32;
    };

    void storeParam(const QString &name, double value, uint8_t type);
    bool selectTargetVehicle();
    void sendRequestList();
    void sendRequestRead(const QString &name);
    void sendParamSet(const QString &name, double value, uint8_t type);
    void finishBulkSuccess();
    void finishBulkFailure(const QString &message);
    void finishSingleSuccess();
    void finishSingleFailure(const QString &message);
    void watchCurrentVehicle();

    LinkManager *m_links = nullptr;
    VehicleRegistry *m_registry = nullptr;
    bool m_enabled = false;
    bool m_busy = false;
    Direction m_direction = Direction::None;
    QString m_statusText;

    // bulk（读全部）：静默计时器判完成（收到值即重启）
    QTimer m_quietTimer;
    int m_quietTimeoutMs = 1500;
    int m_progressReceived = 0;
    int m_bulkTotal = 0;   // 飞控在 PARAM_VALUE.param_count 里报告的总数
    int m_bulkState = BulkIdle;

    // 单条读/写：步进超时器
    QTimer m_timeoutTimer;
    int m_stepTimeoutMs = 3000;
    int m_singleState = SingleIdle;
    QString m_pendingName;       // 等待回包的参数名（读/写共用）
    double m_pendingValue = 0.0; // 写：期望值
    uint8_t m_pendingType = MAV_PARAM_TYPE_REAL32;   // 写：类型（重发复用）
    // 单条读写重试（2026-10-26 评审 M6）：窄带首包丢失概率不低，补 2 次
    // 重发——读无副作用、写值固定且回读校验，均幂等安全
    static constexpr int kMaxStepRetries = 2;
    int m_stepRetries = 0;

    QHash<QString, ParamRecord> m_params;

    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    int m_watchedSysid = -1;   // -1 = 尚未 watch 过任何飞机

    QList<QMetaObject::Connection> m_vehicleConnections;
};