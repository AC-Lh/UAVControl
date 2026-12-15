#pragma once

#include "../core/replayengine.h"

#include <QElapsedTimer>
#include <QImage>
#include <QMutex>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QVariantList>

class AvDecoder;
class VehicleState;
class QQuickImageProvider;
struct AVFormatContext;
struct AVPacket;

// 飞行会话同步播放器（2026-12-14 独立复盘程序的核心）。
//
// 一次飞行 = 一个会话文件夹：<flights>/flight_yyyyMMdd_hhmmss/
//   data.tlog   原始 MAVLink 报文（含时间戳）
//   video.ts    同批图传录像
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
//   N×40ms"，必须按顺序解码。代价是拖动后要从头/从关键帧追帧（有预算）。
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
    Q_PROPERTY(bool hasVideo READ hasVideo NOTIFY stateChanged)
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
    bool hasVideo() const { return m_hasVideo; }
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
    // 打开一次飞行（会话目录名）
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
    void speedChanged();
    void fpsChanged();
    void currentVehicleChanged();

private:
    void setStatus(const QString &text);
    void setPlaying(bool on);
    void tick();
    bool openVideo(const QString &path);
    void closeVideo();
    // 顺序解码到目标时刻，显示不晚于该时刻的最新一帧
    void pumpVideoTo(qint64 targetUs);
    void applyPosition(qint64 posUs, bool forceRebuild);

    ReplayEngine m_replay;
    VehicleState *m_vehicle = nullptr;   // 首个有效报文按 sysid 建立
    AvDecoder *m_decoder = nullptr;
    QTimer m_tick;

    AVFormatContext *m_fmt = nullptr;
    AVPacket *m_pkt = nullptr;
    int m_videoStream = -1;
    qint64 m_basePts = -1;      // 视频 pts 归零基准
    // 视频相对数据时间轴的起点偏移（微秒）：录制时视频要等首个关键帧
    // 才开始写盘，起点常晚于数据。回放必须用两边墙钟起点补偿，否则画面
    // 会整体提前/滞后（2026-12-14 用户问到的同步关键点）。
    qint64 m_videoOffsetUs = 0;
    bool m_videoEof = false;
    bool m_pendingValid = false; // 已读出但尚未到时刻的包头已保存
    bool m_hasVideo = false;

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
};
