#pragma once

#include "../link/mavlinkchannel.h"
#include "../link/linkmanager.h"

#include <QTimer>
#include <QVariantList>
#include <QVector>

class VehicleRegistry;
class VehicleState;

// 任务上传/下载控制（MAVLink Mission Protocol 双向）。
//
// 与 FlightControl 同构：同一 SITL 门禁（enabled）、同一发送方约定（sysid=255,
// compid=190）、同一 finishSuccess/finishFailure 文案风格。上传是主动控制指令，
// 不应绕开安全开关。
//
// 上传协议流程（ArduPilot / Mission Planner / QGC 惯例）：
//   GCS 发 MISSION_COUNT(N+1) → 飞控逐条回 MISSION_REQUEST_INT(seq)（旧版回
//   MISSION_REQUEST，载荷前缀与 INT 版一致，两者都接受）→ GCS 回
//   MISSION_ITEM_INT(seq) → ... → 飞控回 MISSION_ACK(ACCEPTED)。
//
// 下载协议流程（与上传对称）：
//   GCS 发 MISSION_REQUEST_LIST → 飞控回 MISSION_COUNT(N) → GCS 逐条发
//   MISSION_REQUEST_INT(seq) → 飞控回 MISSION_ITEM_INT(seq)（旧版回
//   MISSION_ITEM，坐标为浮点度数，两者都接受）→ 收齐后飞控回
//   MISSION_ACK(ACCEPTED)。
//
// seq 0 是占位 home（cmd=16、坐标全 0）：ArduPilot 对 item0 的坐标不校验，
// 这样本地航点 seq 1..N 与飞控 WP1..N 天然对齐，UI 的"当前航点 x / y"无需换算。
// 下载方向对称：item0 是飞控 home，组装编辑器航点时剥掉。
//
// 状态机最小化：不设显式状态枚举，仅 busy + currentSeq + retries。
// 上传（uploadMission）与下载（downloadMission）共用 m_busy/m_timeoutTimer/
// m_retries，用 m_direction 区分；两个方向各自持有独立的状态枚举、进度游标，
// busy 互斥由 blockReason 统一把关。
class MissionControl : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled NOTIFY stateChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool canUpload READ canUpload NOTIFY stateChanged)
    Q_PROPERTY(bool canDownload READ canDownload NOTIFY stateChanged)
    Q_PROPERTY(QString blockReason READ blockReason NOTIFY stateChanged)
    Q_PROPERTY(int uploadState READ uploadState NOTIFY stateChanged)
    // 本次上传的目标 sysid（2026-11-12 多机任务分配）：上传成功后 QML 用它
    // 判断"这次是不是当前机的上传"——只有目标 = 当前机才快照飞控线，
    // 避免给 A 机下发任务却把 B 机的本地航线点亮成"已上传"。
    Q_PROPERTY(int uploadTargetSysid READ uploadTargetSysid NOTIFY stateChanged)
    Q_PROPERTY(int progressSent READ progressSent NOTIFY stateChanged)
    Q_PROPERTY(int progressTotal READ progressTotal NOTIFY stateChanged)
    Q_PROPERTY(int downloadState READ downloadState NOTIFY stateChanged)
    Q_PROPERTY(int progressReceived READ progressReceived NOTIFY stateChanged)
    Q_PROPERTY(int downloadTotal READ downloadTotal NOTIFY stateChanged)
    Q_PROPERTY(int commandState READ commandState NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)

public:
    enum UploadState {
        Idle = 0,
        Uploading,
        Succeeded,
        Failed
    };
    Q_ENUM(UploadState)

    // 下载方向独立枚举：QML 可同时绑定上传/下载两条状态行，互不踩踏。
    enum DownloadState {
        DownloadIdle = 0,
        Downloading,
        DownloadSucceeded,
        DownloadFailed
    };
    Q_ENUM(DownloadState)

    // 命令方向（清除任务/设置当前航点，COMMAND_LONG + COMMAND_ACK）独立枚举。
    enum CommandState {
        CommandIdle = 0,
        CommandPending,
        CommandSucceeded,
        CommandFailed
    };
    Q_ENUM(CommandState)

    MissionControl(LinkManager *links, VehicleRegistry *registry,
                   bool enabled, QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    bool busy() const { return m_busy; }
    bool canUpload() const;
    bool canDownload() const;
    QString blockReason() const;
    int uploadState() const { return static_cast<int>(m_uploadState); }
    int uploadTargetSysid() const { return m_targetSysid; }
    int progressSent() const { return m_progressSent; }
    int progressTotal() const { return m_progressTotal; }
    int downloadState() const { return static_cast<int>(m_downloadState); }
    int progressReceived() const { return m_progressReceived; }
    int downloadTotal() const { return m_downloadTotal; }
    int commandState() const { return static_cast<int>(m_commandState); }
    QString statusText() const { return m_statusText; }

    void setStepTimeoutMs(int timeoutMs);
    void setMaxRetries(int retries);

    Q_INVOKABLE bool uploadMission(const QVariantList &waypoints);
    // 多机任务分配（2026-11-12）：按指定 sysid 上传任务，不改变"当前选中机"。
    // 与 downloadMissionFor 同一门禁哲学：不走 blockReason（它按当前机判定），
    // 只查 SITL 开关 + busy + 该机链路绑定 + 心跳；成功/失败统一经
    // fleetMissionUploaded 回报（sysid, ok, message），供 QML 串行队列推进。
    Q_INVOKABLE bool uploadMissionFor(int sysid, const QVariantList &waypoints);
    Q_INVOKABLE bool downloadMission();
    // 机群任务轮询（2026-11-06）：按指定 sysid 读取该机飞控任务，不改变
    // "当前选中机"语义。与 downloadMission 共用同一条状态机与 busy 互斥——
    // 一次只允许一台（链路带宽 + 应答过滤只认单一 m_targetSysid）。
    // 门禁只查 m_enabled + 该机链路绑定（不走 blockReason：它按当前机判定，
    // 会把"扫他机"误拒）。成功经 fleetMissionReceived 带 sysid 发出。
    Q_INVOKABLE bool downloadMissionFor(int sysid);
    Q_INVOKABLE bool clearMission();
    Q_INVOKABLE bool setCurrentItem(int seq);
    // 操作员主动取消在途传输（上传/下载/清除/命令方向均可）：
    // 走 finishFailure 既有收口（busy=false、定时器停、状态文案），
    // 语义区别仅在状态文本明示"已取消"而非超时/失败
    Q_INVOKABLE void cancelTransfer();

signals:
    void stateChanged();
    // 下载成功时发出（已剥掉 home 的航点）；失败/中断不发出。
    void missionDownloaded(const QVariantList &waypoints);
    // 机群扫描下载成功（downloadMissionFor 专用）：sysid + 已剥 home 的航点。
    // 与 missionDownloaded 分流：机群扫描不得触发"覆盖本地航线"的主流程。
    void fleetMissionReceived(int sysid, const QVariantList &waypoints);
    // 多机任务分配结果（uploadMissionFor 专用）：成功/失败/取消/超时都发，
    // 保证 QML 串行队列一定有收口（否则一架失败会把整个队列卡死）。
    void fleetMissionUploaded(int sysid, bool ok, const QString &message);

private slots:
    void handleMessage(const mavlink_message_t &message);
    void onLinksChanged();
    void onTimeout();

private:
    // 上传/下载共用同一定时器与重试计数，用方向区分 onTimeout 与
    // handleMessage 的分支；None 表示空闲或门禁拒绝（未开始传输）。
    // Clear：MISSION_CLEAR_ALL 消息 → 等 MISSION_ACK（与上传/下载同族）；
    // Command：COMMAND_LONG → 等 COMMAND_ACK（命令语义，不重试）。
    enum class Direction {
        None,
        Upload,
        Download,
        Clear,
        Command
    };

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

    // 组装上传项（seq0 home + 航点）。坐标做 finite 与 ±90/±180 域校验
    //（发往飞控执行的数据是最高价值校验点），非法时返回 false 并填 error
    bool buildItems(const QVariantList &waypoints, QString *error = nullptr);
    void sendMissionCount();
    void sendItem(uint16_t seq);
    void sendRequestList();
    void sendRequestInt(uint16_t seq);
    // 收齐后由 GCS 回 MISSION_ACK 结束下载会话（MAVLink 协议方向：
    // 下载的 ACK 由接收方发出，ArduPilot 不会在最后一项后主动补发）
    void sendDownloadAck();
    void sendClearAll();
    bool beginCommand(const QString &successText, uint16_t command,
                      float param1);
    // 从当前选中机刷新目标地址（target sysid/compid）。四条入口
    // （上传/下载/清除/命令）共用：自带判空与失败收尾，逻辑自足，
    // 不依赖"调用方先过 blockReason 门禁"这个非局部约定。
    // 每次入口调用都刷新 —— 换机后目标必须跟着换，否则应答会被
    // handleMessage 的 sysid/compid 过滤挡掉，命令必然超时。
    bool selectTargetVehicle();
    void handleDownloadMessage(const mavlink_message_t &message);
    void onDownloadTimeout();
    void finishCommandSuccess();
    // 以已收到的下载项收口（剥 home、数量差异明示）。两条路径共用：
    // ①收齐后 GCS 主动结束；②飞控提前补发 ACK（部分固件行为）
    void finishDownloadAccepted();
    void finishDownloadSuccess(const QString &message,
                               const QVariantList &waypoints);
    void finishSuccess(const QString &message);
    void finishFailure(const QString &message);
    QString missionAckText(uint8_t type) const;
    void watchCurrentVehicle();

    LinkManager *m_links = nullptr;
    VehicleRegistry *m_registry = nullptr;
    bool m_enabled = false;
    bool m_busy = false;
    Direction m_direction = Direction::None;
    UploadState m_uploadState = Idle;
    QString m_statusText;

    QTimer m_timeoutTimer;
    int m_stepTimeoutMs = 2000;
    int m_maxRetries = 3;
    int m_retries = 0;
    int m_currentSeq = 0;        // 下一个等待被请求的 seq
    int m_progressSent = 0;
    int m_progressTotal = 0;

    // 下载方向状态（与上传独立；busy/定时器/重试计数共用）
    int m_downloadState = DownloadIdle;
    int m_progressReceived = 0;
    int m_downloadTotal = 0;
    int m_downloadSeq = 0;               // 下一个要请求的 seq
    QVector<MissionItemRecord> m_downloaded;

    // 命令方向（清除/设置当前航点）状态；应答匹配按 command id 严格过滤
    int m_commandState = CommandIdle;
    uint16_t m_pendingAckCommand = 0;    // 等待 COMMAND_ACK 的命令 id
    QString m_commandSuccessText;

    quint8 m_targetSysid = 0;
    quint8 m_targetComponent = 1;
    // >0 = 本次下载属于机群扫描（downloadMissionFor 置，成功/失败/取消时清）。
    // 决定成功信号走 fleetMissionReceived 还是 missionDownloaded。
    int m_fleetScanSysid = 0;
    // >0 = 本次上传属于多机任务分配（uploadMissionFor 置，收口时清）。
    // 只要非 0，finishSuccess/finishFailure 就补发 fleetMissionUploaded。
    int m_fleetUploadSysid = 0;
    QVector<MissionItemRecord> m_items;

    QList<QMetaObject::Connection> m_vehicleConnections;
};
