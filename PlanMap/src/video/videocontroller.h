#pragma once

#include <QElapsedTimer>
#include <QImage>
#include <QMutex>
#include <QObject>
#include <QTimer>
#include <QUrl>
#include <QVector>

#include "rtpdepacketizer.h"
#include "rtspclient.h"
#include "videofailure.h"

class AvDecoder;
class ClockSync;
class RtpSession;
class SrtReceiver;
class VideoRecorder;

// 图传链路编排器：RTSP 信令 → RTP 收流 → 组帧 → 解码 → 帧信号，
// 外加自动重连、流质量指标聚合与统一日志。
//
// 组合关系（全部主线程，无锁）：
//   RtspClient      信令与传输（TCP interleaved / UDP 数据报透出）
//   RtpSession      RTP/RTCP 解析 + 丢包/码率/抖动统计
//   RtpDepacketizer 视频与音频各一路（按 SDP rtpmap 分派）
//   AvDecoder       视频 → QImage，音频 → PCM（不播放）
//
// 重连策略（默认开）：failed 后指数退避 2s→4s→…→30s 封顶，
// 连上后清零；用户显式 stop() 不触发重连。重连期间状态 Reconnecting，
// statusText 显示次数与原因。
class VideoController : public QObject
{
    Q_OBJECT
    // streaming 仅在"已解码出至少一帧视频"后为真（与 QML 折叠联动）
    Q_PROPERTY(bool streaming READ streaming NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    // 失败分类（ER-02）：none/url/network/auth/noVideo/timeout/media/decoder/unknown
    // 单一真相在 C++；QML 只按 kind 展示建议，不再自己解析 statusText。
    Q_PROPERTY(QString failureKind READ failureKind NOTIFY stateChanged)
    // 对应分类的处置建议（中文，QML 直接展示）
    Q_PROPERTY(QString failureHint READ failureHint NOTIFY stateChanged)
    Q_PROPERTY(QString sourceUrl READ sourceUrl WRITE setSourceUrl
                   NOTIFY sourceUrlChanged)
    // "tcp" / "udp"（传输模式，start 前设置）
    Q_PROPERTY(QString transport READ transportText WRITE setTransportText
                   NOTIFY transportChanged)
    // 每解出一帧 +1：QML Image 绑定 "image://video/<frameId>" 驱动重取
    Q_PROPERTY(quint64 frameId READ frameId NOTIFY frameIdChanged)
    Q_PROPERTY(int frameCount READ frameCount NOTIFY frameIdChanged)
    Q_PROPERTY(int bitrateKbps READ bitrateKbps NOTIFY statsChanged)
    Q_PROPERTY(double packetLossPercent READ packetLossPercent NOTIFY statsChanged)
    Q_PROPERTY(quint64 packetsReceived READ packetsReceived NOTIFY statsChanged)
    Q_PROPERTY(quint64 packetsLost READ packetsLost NOTIFY statsChanged)
    Q_PROPERTY(double jitterMs READ jitterMs NOTIFY statsChanged)
    Q_PROPERTY(int decodeFps READ decodeFps NOTIFY statsChanged)
    // 精确图传延迟（ms）：Pi 帧内嵌采集时刻 + UDP 时钟同步；-1=未测到
    Q_PROPERTY(double latencyMs READ latencyMs NOTIFY statsChanged)
    // 时钟同步目标（Pi IP；由 QML 从视觉伴飞端地址注入）
    Q_PROPERTY(QString clockHost READ clockHost WRITE setClockHost
                   NOTIFY clockHostChanged)
    // HAVE_FFMPEG 编译开关（QML 据此提示"解码库未启用"）
    Q_PROPERTY(bool decoderAvailable READ decoderAvailable CONSTANT)
    // 统计是否已有 RTP 流数据（区分"信令通但无媒体"）
    Q_PROPERTY(bool rtpActive READ rtpActive NOTIFY statsChanged)
    // 录像器（2026-10-27 视频回放）：QML 经 videoStream.recorder 消费
    Q_PROPERTY(QObject *recorder READ recorder CONSTANT)

public:
    explicit VideoController(QObject *parent = nullptr);
    ~VideoController() override;

    bool streaming() const { return m_streaming; }
    QString statusText() const { return m_statusText; }
    QString failureKind() const { return videoFailureKind(m_failureCode); }
    QString failureHint() const;
    QString sourceUrl() const { return m_sourceUrl; }
    void setSourceUrl(const QString &url);
    QString transportText() const;
    void setTransportText(const QString &text);
    quint64 frameId() const { return m_frameId; }
    int frameCount() const { return m_frameCount; }
    int bitrateKbps() const;
    double packetLossPercent() const;
    quint64 packetsReceived() const;
    quint64 packetsLost() const;
    double jitterMs() const;
    int decodeFps() const;
    double latencyMs() const { return m_latencyMs; }
    QString clockHost() const { return m_clockHost; }
    void setClockHost(const QString &host);
    bool decoderAvailable() const;
    bool rtpActive() const;
    // 最新解码帧（无帧时空 QImage）。QML 渲染线程经 VideoImageProvider
    // 调用——与主线程写侧跨线程，M7（2026-10-26 评审）加锁
    QImage frame() const;
    // 当前 URL 是否为 SRT 模式（srt:// 前缀）
    bool isSrtMode() const { return m_srtMode; }
    // UDP 组播接收地址规范化：缺少 localaddr 时，按 clockHost（设备 IP）
    // 选择同网段本机网卡；已有显式 localaddr 原样保留。
    QUrl normalizeMulticastUrl(const QUrl &url) const;
    // 纯函数：在本机地址表中找与 device 同网段的 IPv4 网卡；找不到返回空。
    static QString selectLocalForDevice(const QString &deviceHost);
    // 实现在 cpp：前置声明类向上转型需完整类型（AGENTS 第 6 节坑）
    QObject *recorder() const;

    // 连接 rtsp://[user:pass@]host[:554]/path。空参用 sourceUrl。
    Q_INVOKABLE void start(const QUrl &url = QUrl());
    // 停止并禁用自动重连（下一次 start 重新启用）
    Q_INVOKABLE void stop();
    Q_INVOKABLE void clearFrame();

signals:
    void stateChanged();
    void sourceUrlChanged();
    void transportChanged();
    void clockHostChanged();
    void frameIdChanged();
    void statsChanged();
    // 解码出的视频帧（ImageProvider 之外，供全屏截图/测试用）
    void videoFrameDecoded(const QImage &image);
    // 音频 PCM（16bit 交错 LE）——不接扬声器，测试可写 WAV 验证
    void audioPcmDecoded(const QByteArray &pcmS16, int sampleRate,
                         int channels);
    // 统一日志（[CTRL]/[RTSP]/[RTP]/[DEC] 前缀，UI 可显示）
    void logMessage(const QString &line);

private:
    // ---- start() 的三段（R9 2026-12-03 拆分，行为逐行不变）----
    // 看门狗重新计时：首帧前的宽限从本次 start 起算（S-29）
    void armWatchdog();
    // srt:// 与 udp:// 的同一条 FFmpeg 直收通道（无 RTSP 信令）
    void startDirect(const QUrl &target, bool isSrt);
    void startRtsp(const QUrl &target);
    void finishFailure(VideoFailure code, const QString &message);
    void scheduleReconnect(const QString &reason);
    void attemptReconnect();
    void resetPipeline();
    void setStreaming(bool on);

    RtspClient *m_rtsp = nullptr;
    RtpSession *m_rtp = nullptr;
    SrtReceiver *m_srt = nullptr;      // srt:// 拉流通道（FFmpeg avformat）
    ClockSync *m_clock = nullptr;      // Pi 时钟同步（精确延迟测量）
    QString m_clockHost;
    double m_latencyMs = -1.0;
    bool m_srtMode = false;            // 当前 URL 走 SRT 而非 RTSP/RTP
    // SRT/udp 直收通道的真实编码名（avcodec_get_name）：h264/hevc/mjpeg…
    // 录像分流用：H.264/H.265 走 onFrame 正常封装 TS，不能当 TS 包直写
    QString m_srtCodecName;
    // 会话录像时间戳时钟（90kHz 刻度，供 VideoRecorder::onFrame 封装 MPEG-TS）
    QElapsedTimer m_recordClock;
    // SRT 模式码率滑动窗（SRT 无 RTP 序号统计，字节窗自算）
    QVector<qint64> m_srtRateTimesMs;
    QVector<int> m_srtRateBytes;
    qint64 m_srtRateTotal = 0;
    RtpDepacketizer *m_videoDepack = nullptr;
    RtpDepacketizer *m_audioDepack = nullptr;
    AvDecoder *m_videoDecoder = nullptr;
    AvDecoder *m_audioDecoder = nullptr;
    // 录像器（2026-10-27 视频回放功能）：组合于此而非独立 context
    // property——帧流从本类两条接线（SRT/RTP）转发，stop/断流联动收口
    VideoRecorder *m_recorder = nullptr;

    QUrl m_url;
    QString m_sourceUrl;
    QString m_statusText = QStringLiteral("未连接");
    VideoFailure m_failureCode = VideoFailure::None;
    RtspClient::Transport m_transport = RtspClient::TcpInterleaved;

    bool m_streaming = false;
    bool m_userStopped = false;
    bool m_sdpApplied = false;
    int m_videoPt = -1;
    int m_audioPt = -1;
    RtpDepacketizer::Codec m_videoCodec = RtpDepacketizer::H264;
    int m_videoInterleaveChannel = -1; // TCP 模式视频 RTP 通道
    int m_videoUdpChannel = 0;         // UDP 模式 channel 标记恒 0
    bool m_hasVideoTrack = false;
    int m_clockRate = 90000;

    QImage m_frame;
    // 帧指针的读侧在 QML 渲染线程（requestImage）、写侧在主线程
    //（解码输出 lambda）——非原子指针写读是理论数据竞争，QImage COW
    // 只保证像素缓冲不撕裂，不保证成员本身（M7）
    mutable QMutex m_frameMutex;
    quint64 m_frameId = 0;
    int m_frameCount = 0;
    QVector<qint64> m_frameTimesMs;    // 解码帧率滑动窗

    QTimer m_statsTimer;               // 1s 周期刷指标
    QTimer m_reconnectTimer;           // 重连退避
    // 无帧看门狗（S-29）：推流停发时 av_read 可能长时间不返回/画面上冻，
    // 只靠 SRT 的读超时不够（RTSP 链路没有等价兜底）。首次帧前的连接
    // 宽限与首帧后的断流判据共用同一阈值。
    QTimer m_frameWatchdog;
    qint64 m_lastFrameMs = 0;          // 最近一次解码出帧（0 = 尚无）
    qint64 m_watchdogStartMs = 0;      // 本次 start 时间（首帧前宽限起点）
    int m_reconnectAttempt = 0;
    QString m_lastFailure;
};
