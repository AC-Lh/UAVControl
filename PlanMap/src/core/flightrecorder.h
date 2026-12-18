#pragma once

#include "../link/mavlinkchannel.h"

#include <QElapsedTimer>
#include <QFile>
#include <QObject>
#include <QString>
#include <QVariantList>

#include <chrono>

class QTimer;

// 飞行数据记录器（阶段①）——把 MAVLink 原始报文流落盘为标准 tlog。
//
// 为什么记录"原始报文流"而不是解算后的状态值：
//   试飞后要"与当时实际情况完全一致"回看，最可靠的手段是保存飞行途中
//   收发到的**每一条** MAVLink 报文（上行+下行）与其**到达时刻**，回放时
//   按时间戳原样重放，让地面站重新走一遍 VehicleState::handleMessage 的
//   解算路径——看到的即当时真实数据，不因记录侧的舍入/抽样/重采样失真。
//
// tlog 格式（Mission Planner / QGC / MAVProxy 可读的标准格式）：
//   每条记录 = 8 字节 uint64 时间戳(微秒, 小端) + MAVLink 报文原始字节。
//   时间戳 = 起录时的墙钟微秒锚点 + 起录后单调时钟增量：既在文件内严格
//   单调（NTP/手动改时间不破坏时序），又能被外部工具按"约 Unix 微秒"解析。
//
// 自动触发：链路连上飞控（LinkManager::linkState == Connected）自动开录，
//   断链（Lost/Disconnected）自动停录——现场"连上就开始记、断了就封口"，
//   无需人工干预，保证试飞数据不漏。
//
// 线程模型：全部入口在主线程（LinkManager 的聚合信号同线程），无锁。
//   文件写入走 QFile 缓冲 + 1s flush 定时器，异常崩溃最多丢约 1s 数据。
class FlightRecorder : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY stateChanged)
    // 录制暂停态（2026-12-16 用户需求）：暂停期间报文不入盘，会话文件与
    // 元数据保持打开/保留，resume 后继续同一会话；视频录制同步暂停切段。
    Q_PROPERTY(bool paused READ paused NOTIFY pausedChanged)
    Q_PROPERTY(QString filePath READ filePath NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(int elapsedSec READ elapsedSec NOTIFY stateChanged)
    Q_PROPERTY(qulonglong packetCount READ packetCount NOTIFY stateChanged)
    // 记录容量预算（MB，与录像同一纪律）：每次起录前按它清理最旧 tlog。
    Q_PROPERTY(int budgetMb READ budgetMb WRITE setBudgetMb NOTIFY budgetChanged)
    // 是否连上飞控即自动开录（默认 true；设置页可关）
    Q_PROPERTY(bool autoRecord READ autoRecord WRITE setAutoRecord NOTIFY autoRecordChanged)
    // 本次记录的墙钟锚点（Unix 微秒，阶段③）：wallStartUs = 起录时刻、
    // wallEndUs = 停录时刻。与录像 sidecar 同源，供时间轴对齐匹配。
    Q_PROPERTY(qint64 wallStartUs READ wallStartUs NOTIFY stateChanged)
    Q_PROPERTY(qint64 wallEndUs READ wallEndUs NOTIFY stateChanged)
    // 本次飞行的会话目录（2026-12-14 一次飞行一个文件夹）：
    // <flights>/flight_yyyyMMdd_hhmmss，内含 data.tlog 与同批录像。
    // 空 = 未在记录。录像器据此把视频写进同一目录。
    Q_PROPERTY(QString sessionDir READ sessionDir NOTIFY stateChanged)

public:
    explicit FlightRecorder(QObject *parent = nullptr);
    ~FlightRecorder() override;

    bool recording() const { return m_recording; }
    bool paused() const { return m_paused; }
    QString filePath() const { return m_filePath; }
    QString statusText() const { return m_statusText; }
    int elapsedSec() const;
    qulonglong packetCount() const { return m_packetCount; }
    int budgetMb() const { return m_budgetMb; }
    void setBudgetMb(int mb);
    bool autoRecord() const { return m_autoRecord; }
    void setAutoRecord(bool on);
    qint64 wallStartUs() const { return m_wallStartUs; }
    qint64 wallEndUs() const { return m_wallEndUs; }
    QString sessionDir() const { return m_sessionDir; }

    // 手动开录（现场以自动为主；测试/设置页可手动）。重复 start 幂等。
    Q_INVOKABLE bool start();
    Q_INVOKABLE void stop();
    // 暂停/继续录制（仅 recording 时有效；重复调用幂等）
    Q_INVOKABLE void pause();
    Q_INVOKABLE void resume();
    Q_INVOKABLE void togglePause();
    // 记录一条报文（双向都走这里；由装配层接 LinkManager 聚合信号）
    void recordMessage(const mavlink_message_t &msg);
    // 装配层驱动：根据聚合链路状态（2=Connected）决定自动开/停录
    void onLinkStateChanged(int linkState);

    // 飞行数据根目录（<Documents>/PlanMap/flights）
    Q_INVOKABLE QString flightsRoot() const;
    // tlog 列表：[{name, sizeBytes, sizeText, modifiedText, modifiedMs,
    //            wallStartUs, wallEndUs}]，按时间降序
    Q_INVOKABLE QVariantList listFlights() const;
    // 删除 tlog：fileName 仅允许文件名字符（拒绝路径分隔符防穿越）
    Q_INVOKABLE bool removeFlight(const QString &fileName);
    // 导出：复制到 <Documents>/PlanMap/flights_export/<fileName>，返回目标路径
    Q_INVOKABLE QString exportFlight(const QString &fileName);
    // 用独立复盘播放器打开一次飞行（2026-12-14）：地面站与播放器两端都能看，
    // 播放器是可选的——找不到可执行文件时返回 false，界面提示不影响其它操作。
    Q_INVOKABLE bool openInPlayer(const QString &sessionName) const;
    // 容量清理：按修改时间从最旧删起，直到总量 ≤ maxBytes；返回删除数
    Q_INVOKABLE int pruneFlights(qint64 maxBytes);

signals:
    void stateChanged();
    void pausedChanged();
    void budgetChanged();
    void autoRecordChanged();
    // 会话目录已建立：装配层据此让录像器把视频写进同一文件夹
    void sessionStarted(const QString &dir);
    // 会话已封口（含无数据被丢弃的情况）：装配层据此停止同批录像
    void sessionFinished(const QString &dir);

private:
    void setStatus(const QString &text);
    void flushNow();
    // 停录时把 wallStartUs/wallEndUs 落 sidecar（<tlog>.meta），供回放匹配
    void writeMetaFile();
    // 停录时写会话清单 <session>/session.json（起止墙钟、报文数、文件名），
    // 供独立播放器一眼认出"一次飞行"
    void writeSessionFile();

    bool m_recording = false;
    bool m_paused = false;
    qint64 m_pausedAccumMs = 0;   // 已暂停累计毫秒（elapsedSec 不计暂停时长）
    qint64 m_pausedStartMs = 0;   // 本次暂停起点的 m_elapsed 毫秒值
    bool m_autoRecord = true;
    int m_lastLinkState = 0;     // 最近一次聚合链路状态（宽限期到期时复核）
    QTimer *m_stopDelay = nullptr;   // 断链宽限：短暂抖动不切分会话
    QString m_sessionDir;        // 会话目录（空 = 未记录）
    QString m_filePath;
    QString m_statusText;
    QFile m_file;
    std::chrono::steady_clock::time_point m_monoStart;
    qint64 m_wallStartUs = 0;    // 起录墙钟锚点（Unix 微秒）
    qint64 m_wallEndUs = 0;      // 停录墙钟（Unix 微秒）
    qulonglong m_packetCount = 0;
    int m_budgetMb = 1024;       // tlog 极小，1GB 已足够数小时飞行
    QElapsedTimer m_elapsed;
    bool m_elapsedValid = false;
    QTimer *m_flushTimer = nullptr;
};
