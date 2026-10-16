#pragma once

#include <QByteArray>
#include <QElapsedTimer>
#include <QObject>
#include <QHash>
#include <QVector>

// RTP/RTCP 会话层：纯解析 + 统计，不管传输（TCP interleaved 帧或 UDP
// 数据报都由 RtspClient 拆出后经信号喂入 feedPacket）。
//
// 职责：
//   1. RTP 头解析（RFC 3550）：V/P/X/CC/M/PT/seq/timestamp/SSRC，
//      跳过 extension 与 CSRC、剥离 padding，payload 透出
//   2. RTCP demux（PT 200-204 复合包遍历，SR/BYE 识别）
//   3. 流质量统计：丢包（序号 gap）、码率（1s 滑动窗）、抖动
//     （RFC 3550 A.1 传输间隔估计），按 SSRC 独立记账
//
// 纯函数入口 feedPacket 便于单测：构造任意字节数组即可驱动，
// 不需要真实网络。
class RtpSession : public QObject
{
    Q_OBJECT
public:
    explicit RtpSession(QObject *parent = nullptr);

    // RTP 时钟频率（SDP rtpmap 的 /90000、/48000），用于抖动换算。
    // 单一全局值：视频流（主用途）精确，音频 SSRC 的抖动指示仅供参考。
    void setClockRate(int hz) { m_clockRate = hz > 0 ? hz : 90000; }

    // 喂入一个 RTP 或 RTCP 包（已从 TCP interleaved / UDP 拆出的完整包）。
    // 内部按 RTCP 判别式分流；非法包计入 packetsDropped 并返回 false。
    bool feedPacket(const QByteArray &packet);

    // ============ 流质量指标 ============
    quint64 packetsReceived() const { return m_packetsReceived; }
    quint64 packetsDropped() const { return m_packetsDropped; }
    // 期望收到 - 实际收到（含重复包修正），跨序号回绕正确累计
    quint64 packetsLost() const;
    // 丢包率 0-100（基于期望总数）；无数据时返回 -1
    double packetLossPercent() const;
    // 1 秒滑动窗码率 kbps
    int bitrateKbps();
    // RFC 3550 传输抖动估计，单位 ms（RTP 时钟基换算）
    double jitterMs() const;
    void resetStats();

    // 喂包后是否有任何有效 RTP 流（区分"连上了但没媒体"）
    bool hasStream() const { return m_streams.isEmpty() == false; }

signals:
    // 一个 RTP payload（已剥头），marker 为 RTP 头 M 位（帧边界提示）
    void payloadReceived(int payloadType, quint32 ssrc, quint16 seq,
                         quint32 timestamp, bool marker, QByteArray payload);
    void rtcpReceived(int packetType, QByteArray payload);

private:
    struct StreamStats {
        quint16 baseSeq = 0;      // 首包序号（expected 计算基准）
        quint16 maxSeq = 0;       // 当前周期内最大序号
        quint32 cycles = 0;       // 序号回绕次数（16bit）
        quint64 received = 0;
        bool initialized = false;
        double jitter = 0.0;      // RTP 时钟单位
        qint64 lastTransit = 0;   // 上次到达-时间戳差（µs）
        quint32 lastTimestamp = 0;
        qint64 lastArrivalUs = 0; // 到达时刻（µs，单调时钟）
    };

    bool parseRtp(const QByteArray &packet);
    void parseRtcp(const QByteArray &packet);
    StreamStats &statsFor(quint32 ssrc);
    // 丢弃 1s 码率窗外样本（喂包路径调用，防滑动窗无界增长）
    void trimRateWindow();
    void updateSeq(StreamStats &s, quint16 seq);
    void updateJitter(StreamStats &s, quint32 timestamp, qint64 arrivalUs);

    QHash<quint32, StreamStats> m_streams;
    int m_clockRate = 90000;

    // 码率滑动窗：近 1 秒内的 (时间戳µs, 字节数) 采样
    QVector<qint64> m_rateTimesUs;
    QVector<int> m_rateBytes;
    qint64 m_rateTotalBytes = 0;

    quint64 m_packetsReceived = 0;
    quint64 m_packetsDropped = 0;
};
