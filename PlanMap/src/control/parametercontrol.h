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
// 与 FlightControl/MissionControl 同构：同一控制门禁（enabled，运行时恒启用）、同一发送方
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
    // 批量恢复（参数文件 → 飞控）：状态/进度（2026-11-06 设置页参数备份）
    Q_PROPERTY(int restoreState READ restoreState NOTIFY stateChanged)
    Q_PROPERTY(int restoreDone READ restoreDone NOTIFY stateChanged)
    Q_PROPERTY(int restoreTotal READ restoreTotal NOTIFY stateChanged)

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

    // 批量恢复状态（设置页「导出/恢复参数」）
    enum RestoreState {
        RestoreIdle = 0,
        RestoreRunning,
        RestoreSucceeded,
        RestoreFailed
    };
    Q_ENUM(RestoreState)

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
    int restoreState() const { return m_restoreState; }
    int restoreDone() const { return m_restoreDone; }
    int restoreTotal() const { return m_restoreTotal; }

    void setQuietTimeoutMs(int timeoutMs);
    void setStepTimeoutMs(int timeoutMs);
    // 连接后自动读取（2026-11-27 用户决策）：链路与目标机就绪、且本机参数
    // 缓存为空时，延迟一小段时间自动 requestAll()——操作员不必再进设置页
    // 手点"读取全部参数"。每次（重）连接只自动读一次（失败不循环重试，
    // 避免窄带链路被参数流占满）；切机清缓存后重新武装。手动按钮保留。
    void setAutoReadOnConnect(bool on);
    // 自动读取延迟（默认 1200ms）：等心跳/遥测流稳定后再发参数请求；
    // 测试用例用小值加速。
    void setAutoReadDelayMs(int delayMs);

    Q_INVOKABLE bool requestAll();
    Q_INVOKABLE bool requestRead(const QString &name);
    Q_INVOKABLE bool setParam(const QString &name, double value);
    // 按名称升序 + 子串过滤（大小写不敏感），每项 {name, value, type, modified}
    // modified = 与最近一次"读取全部"得到的基线值不同（用于"仅显示已修改"）
    Q_INVOKABLE QVariantList paramList(const QString &filter) const;
    Q_INVOKABLE double paramValue(const QString &name) const;

    // ---- 参数文件备份/恢复（2026-11-06）----
    // 目录：文档/PlanMap/params（与任务目录同一惯例：给人拷贝、传同事）
    Q_INVOKABLE QString paramsRoot() const;
    // [{name, sizeBytes, sizeText, modifiedText}]，按修改时间降序
    Q_INVOKABLE QVariantList listParamFiles() const;
    // 把当前缓存的参数导出为 NAME,VALUE 文本文件（无需链路）
    Q_INVOKABLE bool exportParams(const QString &fileName);
    // 解析文件并逐条 PARAM_SET（顺序写入、逐条等飞控确认）：
    //   · 只写缓存里存在的参数（类型与名称以外的一律跳过，不盲目发 SET）
    //   · 与飞控当前值一致的跳过（窄带链路少发无意义报文）
    Q_INVOKABLE bool startRestore(const QString &fileName);
    Q_INVOKABLE void cancelRestore();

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
        WriteOne,
        WriteBatch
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
    void writeNextRestore();
    void finishRestoreSuccess();
    void finishRestoreFailure(const QString &message);
    void watchCurrentVehicle();
    // 自动读取判定（门禁就绪 + 缓存空 + 本会话未自动读过）
    void maybeAutoRead();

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
    // "读取全部"完成时的基线值（仅值，不含类型）：paramList 的 modified
    // 依据；切机/清缓存时同步清空
    QHash<QString, double> m_baseline;

    // 批量恢复队列（顺序写入，逐条等确认）
    struct RestoreItem {
        QString name;
        double value = 0.0;
    };
    QList<RestoreItem> m_restoreQueue;
    int m_restoreIndex = 0;   // 当前在途项下标（0 基）
    int m_restoreState = RestoreIdle;
    int m_restoreDone = 0;
    int m_restoreTotal = 0;
    int m_restoreSkippedSame = 0;
    int m_restoreSkippedUnknown = 0;

    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    int m_watchedSysid = -1;   // -1 = 尚未 watch 过任何飞机

    // 连接后自动读取（2026-11-27）：m_autoReadArmed 在链路断开/切机时
    // 重新武装；触发一次后置 false，失败不自动循环（手动按钮兜底）
    bool m_autoReadOnConnect = false;
    bool m_autoReadArmed = false;
    QTimer m_autoReadTimer;
    int m_autoReadDelayMs = 1200;

    QList<QMetaObject::Connection> m_vehicleConnections;
};