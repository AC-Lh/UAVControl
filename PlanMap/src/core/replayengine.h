#pragma once

#include "../link/mavlinkchannel.h"

#include <QByteArray>
#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QVector>

class QTimer;

// 飞行数据回放引擎（阶段②）：把阶段①落盘的标准 tlog 按原始时间戳原样
// 重放，让地面站重新走一遍 VehicleState::handleMessage 的解算路径——看到的
// 就是当时飞行时的真实数据（原始报文 + 精确时间戳，不经过舍入/抽样/重采样）。
//
// 与视频回放 PlaybackController 的关键差异：
//   · 数据源是"带时间戳的原始报文流"而非解码帧——回放节拍按报文时间戳推进，
//     不按帧率；
//   · raw 流没有增量快照，跳转（seek）必须"清空状态 + 从头快进到目标位置"
//     重建完整状态，否则会把实时残留数据与重放数据混在一起，破坏
//     "与当时飞行完全一致"。
//
// 装配解耦：本类不直接依赖 VehicleRegistry，而是发 messageReplayed /
// resetRequested 信号，由 main.cpp 接到注册表——重放逻辑可独立测试。
// 线程模型：全部在主线程，无锁（QTimer 驱动逐包 pump，与全工程一致）。
class ReplayEngine : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool open READ isOpen NOTIFY stateChanged)
    Q_PROPERTY(bool playing READ playing NOTIFY stateChanged)
    Q_PROPERTY(QString fileName READ fileName NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(qint64 durationMs READ durationMs NOTIFY stateChanged)
    // 播放进度逐包推进：独立 NOTIFY（不能挂 stateChanged——那会让
    // statusText/open 等无关绑定按包重算，且进度条根本不会刷新）
    Q_PROPERTY(qint64 positionMs READ positionMs NOTIFY positionChanged)
    Q_PROPERTY(int packetCount READ packetCount NOTIFY stateChanged)
    Q_PROPERTY(double speed READ speed WRITE setSpeed NOTIFY speedChanged)

public:
    explicit ReplayEngine(QObject *parent = nullptr);
    ~ReplayEngine() override;

    bool isOpen() const { return m_open; }
    bool playing() const { return m_playing; }
    QString fileName() const { return m_fileName; }
    QString statusText() const { return m_statusText; }
    qint64 durationMs() const { return m_durationUs / 1000; }
    qint64 positionMs() const { return m_positionUs / 1000; }
    // 首条报文绝对时间戳（Unix 微秒，来自 tlog 头；未打开/旧测试数据为 0）。
    // SessionPlayer 用它做视频起点补偿的基准（数据时间轴零点 = 首包时刻，
    // 不能再拿录制起录墙钟 wallStartUs 代替，否则引入系统性固定偏移）。
    qint64 firstTimestampUs() const { return m_firstTimestampUs; }
    // 最近一条成功解析并重放报文的相对时间（微秒）：SessionPlayer 用它
    // 判断回放时间轴上的遥测断档，避免把旧值/伪零值当真实时读数展示。
    qint64 lastEmittedTimestampUs() const { return m_lastEmittedTsUs; }
    int packetCount() const { return m_packets.size(); }
    double speed() const { return m_speed; }
    void setSpeed(double speed);

    Q_INVOKABLE bool open(const QString &fileName);
    Q_INVOKABLE void close();
    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void togglePlayPause();
    Q_INVOKABLE void seekMs(qint64 ms);
    // 外部节拍推进（2026-12-14 独立播放器 25fps）：由播放器按固定帧周期
    // 调进来，把重放水位推进到 posUs。首次调用或往回走时清空状态重建，
    // 向前只补发区间消息——不启动内部定时器，节拍由调用方掌握。
    void advanceToUs(qint64 posUs);

    // 飞行数据根目录（与 FlightRecorder 同源，供 UI 显示）
    Q_INVOKABLE QString flightsRoot() const;

signals:
    void stateChanged();
    void positionChanged();
    void speedChanged();
    // 重放注入：已解析为 mavlink_message_t 的报文，装配层接到 vehicleRegistry
    void messageReplayed(const mavlink_message_t &msg);
    // 跳转/首次播放前，装配层据此清空 registry，随后本类快进重建到目标位置
    void resetRequested();

private:
    // 报文索引直接引用 m_data 缓冲区（不再为每包拷贝 QByteArray）：
    // 长航时大文件的内存占用 = 文件大小 + 每包 16 字节索引，而非 2 倍文件 + 堆开销
    struct Packet {
        qint64 timestampUs;
        int offset;
        int length;
    };

    void setStatus(const QString &text);
    void setPlaying(bool on);
    void tick();
    // 快进重建到 positionUs：先发 resetRequested，再按序重放 [0, target) 区间
    void rebuildTo(qint64 positionUs);
    // 首个 timestampUs > us 的报文下标（二分）：跳转位置含该时刻已到达的报文
    int firstIndexAfter(qint64 us) const;
    void emitPacket(const Packet &packet);

    QByteArray m_data;           // 整个 tlog 文件内容（上限见 kMaxTlogBytes）
    QVector<Packet> m_packets;   // 每包时间戳 + 在 m_data 中的偏移/长度
    QTimer *m_tick = nullptr;
    QElapsedTimer m_playElapsed;

    bool m_open = false;
    bool m_playing = false;
    bool m_started = false;   // 打开后是否已开始播放（决定首次 play 是否 reset）
    QString m_fileName;
    QString m_statusText;
    qint64 m_firstTimestampUs = 0; // 首包绝对墙钟（微秒），视频对齐基准
    qint64 m_lastEmittedTsUs = 0;  // 最近成功重放报文的相对时间
    qint64 m_durationUs = 0;   // 文件内相对首包的时长（微秒）
    qint64 m_positionUs = 0;   // 播放头（文件内相对首包微秒）
    qint64 m_playStartPosUs = 0; // play 起点（seek 后重设）
    int m_emitIndex = 0;       // 下一条待重放报文（水位）
    double m_speed = 1.0;
};
