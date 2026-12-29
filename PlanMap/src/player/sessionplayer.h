#pragma once

#include "../core/replayengine.h"

#include <QElapsedTimer>
#include <QImage>
#include <QMutex>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVector>

class AvDecoder;
class VehicleState;
class QQuickImageProvider;
struct AVFormatContext;
struct AVPacket;

// 飞行会话同步播放器（2026-12-14 独立复盘程序的核心）。
//
// 一次飞行 = 一个会话文件夹：<flights>/flight_yyyyMMdd_hhmmss/
//   data.tlog   原始 MAVLink 报文（含时间戳）
//   video.ts    同批图传录像（H.264/H.265 MPEG-TS；兼容旧版裸 Annex-B）
//   session.json 起止墙钟、报文数等清单
//
// 同步方式（老师要求"一秒 25 帧"）：
//   以时间为唯一主时钟，40ms 一个节拍（1000/25）。每个节拍：
//     · 数据：ReplayEngine::advanceToUs 把重放水位推到当前时刻；
//     · 视频：顺序读包解码到当前时刻，显示最新一帧。
//   两侧共用一个播放头，所以暂停/拖动天然同步——不存在"数据走视频不走"。
//
// 为什么视频要顺序读而不能随便 seek：
//   TS 没有精确 seek 索引，跳到目标只能落到关键帧；要做到"第 N 帧就是
//   N×40ms"，必须按顺序解码。拖动后分片异步追帧（有预算、可中断），
//   暂停态也会持续追到目标帧，避免停在错误画面。
//
// 线程模型：全部主线程；帧读写跨 QML 渲染线程，用互斥锁交接 QImage。
class SessionPlayer : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool open READ isOpen NOTIFY stateChanged)
    Q_PROPERTY(bool playing READ playing NOTIFY stateChanged)
    Q_PROPERTY(QString sessionName READ sessionName NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(int durationMs READ durationMs NOTIFY stateChanged)
    Q_PROPERTY(int positionMs READ positionMs NOTIFY positionChanged)
    Q_PROPERTY(quint64 frameId READ frameId NOTIFY frameIdChanged)
    // 当前是否已解出有效帧：QML 只在有帧时绑定 image://session/<id>，
    // 避免空帧触发 QML Image 加载告警（旧会话首帧为 P 帧时会出现）
    Q_PROPERTY(bool hasFrame READ hasFrame NOTIFY frameIdChanged)
    Q_PROPERTY(bool hasVideo READ hasVideo NOTIFY stateChanged)
    // 回放时间轴上超过 1s 没有新的遥测报文：UI 读数应显示“—”，不显示旧值
    Q_PROPERTY(bool dataStale READ dataStale NOTIFY dataStaleChanged)
    // 视频已播到末尾（数据仍在继续）：UI 给出明确提示而非静默冻结末帧
    Q_PROPERTY(bool videoEnded READ videoEnded NOTIFY stateChanged)
    // 视频起点在数据时间轴上的位置（毫秒，0 = 与数据同起点）：
    // 播放头在它之前时没有任何对应视频帧，QML 据此显示"视频尚未开始"
    // 提示而不是一整块黑屏（2026-12-28）。
    Q_PROPERTY(int videoStartMs READ videoStartMs NOTIFY stateChanged)
    Q_PROPERTY(double speed READ speed WRITE setSpeed NOTIFY speedChanged)
    Q_PROPERTY(double fps READ fps WRITE setFps NOTIFY fpsChanged)
    // 当前飞行器状态（数据集）：QML 直接绑定 currentVehicle.roll 等
    Q_PROPERTY(QObject *currentVehicle READ currentVehicle NOTIFY currentVehicleChanged)

public:
    explicit SessionPlayer(QObject *parent = nullptr);
    ~SessionPlayer() override;

    bool isOpen() const { return m_open; }
    bool playing() const { return m_playing; }
    QString sessionName() const { return m_sessionName; }
    QString statusText() const { return m_statusText; }
    int durationMs() const { return int(m_durationUs / 1000); }
    int positionMs() const { return int(m_positionUs / 1000); }
    quint64 frameId() const { return m_frameId; }
    bool hasFrame() const { return m_frameReady; }
    bool hasVideo() const { return m_hasVideo; }
    bool dataStale() const { return m_dataStale; }
    bool videoEnded() const { return m_videoEnded; }
    int videoStartMs() const { return int(m_videoStartUs / 1000); }
    double speed() const { return m_speed; }
    double fps() const { return m_fps; }
    QObject *currentVehicle() const;
    QImage frame() const;

    void setSpeed(double speed);
    void setFps(double fps);

    // 会话根目录（与地面站一致：<Documents>/PlanMap/flights）
    Q_INVOKABLE QString sessionsRoot() const;
    // 会话列表：[{name, hasVideo, sizeText, modifiedText, wallStartUs, wallEndUs}]
    Q_INVOKABLE QVariantList listSessions() const;
    // 打开一次飞行（会话目录名，或旧格式 xxx.tlog 文件名）
    Q_INVOKABLE bool openSession(const QString &name);
    Q_INVOKABLE void close();
    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void togglePlayPause();
    Q_INVOKABLE void seekMs(int ms);

    // 帧供给器工厂（main.cpp addImageProvider 用；heap 构造，引擎接管）
    QQuickImageProvider *createImageProvider();

signals:
    void stateChanged();
    void positionChanged();
    void frameIdChanged();
    void dataStaleChanged();
    void speedChanged();
    void fpsChanged();
    void currentVehicleChanged();

private:
    void setStatus(const QString &text);
    void setPlaying(bool on);
    void tick();
    // 打开第 index 个视频分段；resetRawOrigin 用于回到起点重建时重置
    // 裸流 SEI 时间原点。seekTargetUs >= 0 且落在分段内部时（TS）用
    // 关键帧定位到目标前最近关键帧再解码，避免从分段开头逐帧全量解码。
    // 失败返回 false。
    bool openVideoSegment(int index, bool resetRawOrigin,
                          qint64 seekTargetUs = -1);
    bool openNextVideoSegment();
    // 彻底关闭视频：清格式/解码器、清空当前帧并通知 QML 重取
    void closeVideo();
    // 仅释放当前分段格式（切分段/重建前调用），保留最后一帧避免闪黑
    void releaseVideoFormat();
    // 请求把视频解码水位推到 targetUs；未追到时分片异步续泵（暂停也继续）
    void requestVideoPump(qint64 targetUs);
    // 单次最多处理固定包数，返回 true=已到目标或 EOF，false=预算用尽未追上
    bool pumpVideoTo(qint64 targetUs);
    // 定位视频到目标时刻（seek / 重播）：选目标所在分段并经关键帧定位
    void restartVideoAt(qint64 targetUs);
    // 某分段的全局时间基准偏移（微秒）：分段墙钟起点 - 数据首包墙钟
    qint64 segmentBaseOffsetUs(int index) const;
    void updateDataStale(qint64 posUs);
    void applyPosition(qint64 posUs);

    ReplayEngine m_replay;
    VehicleState *m_vehicle = nullptr;   // 首个有效飞控报文按 sysid 建立
    quint8 m_vehicleSysId = 0;           // 回放锁定的飞控 sysid（忽略 GCS 255）
    AvDecoder *m_decoder = nullptr;
    QTimer m_tick;
    // 真实经过时间校时：QTimer 会漂移，固定步进会让长播变慢/变快
    QElapsedTimer m_tickClock;
    qint64 m_lastTickNs = 0;

    QStringList m_videoPaths;            // 会话视频分段（video.ts, video_2.ts…）
    // openSession 预算出的各分段起止（数据时间轴微秒）：选段 + 视频起点提示
    QVector<qint64> m_videoSegStartUs;
    QVector<qint64> m_videoSegEndUs;
    qint64 m_videoStartUs = 0;
    int m_videoIndex = -1;
    bool m_videoFilesPresent = false;    // 磁盘上有视频文件（区别于解析成功）
    bool m_rawVideo = false;             // 旧版裸 Annex-B H.264（无容器 PTS）
    qint64 m_segmentBaseUs = 0;          // 当前分段在数据时间轴上的基准偏移
    qint64 m_dataFirstUs = 0;            // 数据首包绝对墙钟（微秒）
    qint64 m_rawOriginStampNs = -1;      // 裸流首帧 SEI 时间戳（跨分段共用）
    qint64 m_rawBaseUs = 0;              // 裸流时间原点对应的全局微秒
    qint64 m_rawFrameIndex = 0;          // 裸流无 SEI 时的兜底帧计数
    qint64 m_lastVideoPosUs = 0;         // 已解出的最新视频时刻（下段兜底）
    QTimer *m_chaseTimer = nullptr;      // 0ms 单发：分片续泵
    qint64 m_pumpTargetUs = 0;
    bool m_decodingBatch = false;        // pump 批量中：帧信号合并成一次
    bool m_batchFrameDirty = false;

    AVFormatContext *m_fmt = nullptr;
    AVPacket *m_pkt = nullptr;
    int m_videoStream = -1;
    qint64 m_basePts = -1;      // 当前分段 PTS 归零基准
    qint64 m_pendingPtsUs = -1; // 已读出但尚未到时刻的包头全局时间
    bool m_videoEof = false;
    bool m_pendingValid = false; // 已读出但尚未到时刻的包头已保存
    bool m_hasVideo = false;

    bool m_dataStale = false;
    qint64 m_lastVehicleMsgUs = 0;  // 最近一条被接受的飞控报文相对时间
    bool m_videoEnded = false;
    int m_decodeErrorStreak = 0;
    bool m_open = false;
    bool m_playing = false;
    QString m_sessionName;
    QString m_statusText;
    qint64 m_durationUs = 0;
    qint64 m_positionUs = 0;
    double m_speed = 1.0;
    double m_fps = 25.0;

    QImage m_frame;
    mutable QMutex m_frameMutex;
    quint64 m_frameId = 0;
    bool m_frameReady = false;
};
