#pragma once

#include <QByteArray>
#include <QImage>
#include <QObject>

// 前置声明隔离 FFmpeg 头：FFmpeg 只出现在 .cpp（HAVE_FFMPEG 分支内），
// 头文件可被无 FFmpeg 环境的测试工程直接编译。
struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;

// 编码帧 → 像素/PCM 解码器（FFmpeg avcodec 封装）。
//
// 编译门禁：.pro 探测 third_party/ffmpeg 后定义 HAVE_FFMPEG。
// 未定义时本类退化为桩（open 报"解码库未启用"），协议栈与监控
// 链路照常可测——这是"骨架始终可编译"纪律的视频版。
//
// 输入契约：
//   H264/H265 —— Annex-B 流（RtpDepacketizer 的输出），extradata
//                传 SDP 带外参数集（同为 Annex-B，可空）
//   AAC       —— raw AAC 帧，extradata 传 AudioSpecificConfig
//                （RtpDepacketizer::aacConfigHex 解 hex，可空：
//                AAC raw 块无带外配置无法起解，但 ADTS 打包的
//                流可自描述——本类不做 ADTS 剥离，要求 extradata）
//
// 低延迟取向：单线程解码 + LOW_DELAY 标志 + 收帧即出（不等参考帧
// 缓冲填满），配合最小 jitter 缓冲满足 <500ms 端到端目标。
class AvDecoder : public QObject
{
    Q_OBJECT
public:
    // MJPEG 追加在尾部：前面三项与 RtpDepacketizer 的序号对齐（static_assert）
    enum Codec { H264, H265, AAC, MJPEG };
    Q_ENUM(Codec)

    explicit AvDecoder(QObject *parent = nullptr);
    ~AvDecoder() override;

    // 打开解码器。extradata 语义见上（可为空）。失败返回 false 并填 error。
    bool open(Codec codec, const QByteArray &extradata, QString *error = nullptr);
    void close();
    bool isOpen() const;
    Codec codec() const { return m_codec; }

    // 喂入一帧编码数据（Annex-B / AAC raw）
    void feed(const QByteArray &frame, quint32 rtpTimestamp);

signals:
    // 解码出的视频帧（RGB888）。rtpTimestamp 原样透传（延迟估算锚点）
    void videoFrame(const QImage &image, quint32 rtpTimestamp);
    // 解码出的音频 PCM：16bit 交错小端
    void audioPcm(const QByteArray &pcmS16, int sampleRate, int channels);
    // 单帧解码失败（不断流，计数后继续）
    void decodeError(const QString &message);

private:
    struct Impl;
    Impl *m_impl = nullptr;      // FFmpeg 上下文（HAVE_FFMPEG 下有效）
    Codec m_codec = H264;
    bool m_open = false;
    quint64 m_decodedFrames = 0;
    quint64 m_failedFrames = 0;
};
