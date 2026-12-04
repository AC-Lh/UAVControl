#include "avdecoder.h"

#include <QDebug>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}
#include <string>
#endif

// FFmpeg 错误码 → 可读文本（av_err2str 在 MinGW 下依赖 VLA 复合字面量，
// 部分编译选项会炸，手写一层更稳）
#ifdef HAVE_FFMPEG
static QString avErr(int errnum)
{
    char buf[AV_ERROR_MAX_STRING_SIZE] = {0};
    av_strerror(errnum, buf, sizeof(buf));
    return QString::fromLatin1(buf);
}
#endif

struct AvDecoder::Impl
{
#ifdef HAVE_FFMPEG
    AVCodecContext *ctx = nullptr;
    AVFrame *frame = nullptr;
    AVPacket *packet = nullptr;
    SwsContext *sws = nullptr;
    int swsSrcW = 0;
    int swsSrcH = 0;
    int swsSrcFmt = -1;
#endif
};

AvDecoder::AvDecoder(QObject *parent)
    : QObject(parent)
    , m_impl(new Impl)
{
}

AvDecoder::~AvDecoder()
{
    close();
    delete m_impl;
}

bool AvDecoder::isOpen() const
{
    return m_open;
}

bool AvDecoder::open(Codec codec, const QByteArray &extradata, QString *error)
{
    close();
    m_codec = codec;
    auto fail = [this, error](const QString &message) {
        if (error)
            *error = message;
        qWarning() << "[DEC]" << message;
        close();
        return false;
    };
#ifdef HAVE_FFMPEG
    AVCodecID id = AV_CODEC_ID_NONE;
    // 不写 default：新增 Codec 枚举值时靠 -Wswitch 编译告警兜住
    switch (codec) {
    case H264: id = AV_CODEC_ID_H264; break;
    case H265: id = AV_CODEC_ID_HEVC; break;
    case AAC:  id = AV_CODEC_ID_AAC;  break;
    // 裸 MJPEG（Pi 路B：一帧一报文，无容器）——完整 JPEG 直接送解码器
    case MJPEG: id = AV_CODEC_ID_MJPEG; break;
    }
    if (id == AV_CODEC_ID_NONE)
        return fail(QStringLiteral("未知编码类型"));
    const AVCodec *decoder = avcodec_find_decoder(id);
    if (!decoder)
        return fail(QStringLiteral("FFmpeg 未内置 %1 解码器").arg(int(id)));

    Impl &impl = *m_impl;
    impl.ctx = avcodec_alloc_context3(decoder);
    if (!impl.ctx)
        return fail(QStringLiteral("avcodec_alloc_context3 失败"));
    if (!extradata.isEmpty()) {
        // avcodec 约定：extradata 末尾补 AV_INPUT_BUFFER_PADDING_SIZE 零
        impl.ctx->extradata = static_cast<uint8_t *>(
            av_mallocz(extradata.size() + AV_INPUT_BUFFER_PADDING_SIZE));
        if (!impl.ctx->extradata)
            return fail(QStringLiteral("extradata 分配失败"));
        memcpy(impl.ctx->extradata, extradata.constData(), extradata.size());
        impl.ctx->extradata_size = extradata.size();
    }
    // 低延迟：流式场景等不起解码器攒参考帧缓冲
    impl.ctx->flags |= AV_CODEC_FLAG_LOW_DELAY;
    impl.ctx->thread_count = 1;   // 延迟优先，不为吞吐开多线程
    if (codec == AAC)
        impl.ctx->request_sample_fmt = AV_SAMPLE_FMT_FLTP;

    const int ret = avcodec_open2(impl.ctx, decoder, nullptr);
    if (ret < 0)
        return fail(QStringLiteral("avcodec_open2 失败：%1").arg(avErr(ret)));
    impl.frame = av_frame_alloc();
    impl.packet = av_packet_alloc();
    if (!impl.frame || !impl.packet)
        return fail(QStringLiteral("AVFrame/AVPacket 分配失败"));
    m_open = true;
    qInfo() << "[DEC] decoder opened:" << int(codec)
            << "extradata" << extradata.size() << "bytes";
    return true;
#else
    Q_UNUSED(codec)
    Q_UNUSED(extradata)
    return fail(QStringLiteral(
        "解码库未启用：third_party/ffmpeg 缺失（见 PlanMap.pro HAVE_FFMPEG 段）"));
#endif
}

void AvDecoder::close()
{
#ifdef HAVE_FFMPEG
    Impl &impl = *m_impl;
    if (impl.sws) {
        sws_freeContext(impl.sws);
        impl.sws = nullptr;
    }
    if (impl.packet) {
        av_packet_free(&impl.packet);
    }
    if (impl.frame) {
        av_frame_free(&impl.frame);
    }
    if (impl.ctx) {
        avcodec_free_context(&impl.ctx);
    }
#endif
    m_open = false;
}

void AvDecoder::feed(const QByteArray &frame, quint32 rtpTimestamp)
{
    if (!m_open)
        return;
#ifdef HAVE_FFMPEG
    Impl &impl = *m_impl;
    if (av_new_packet(impl.packet, frame.size()) < 0) {
        ++m_failedFrames;
        return;
    }
    memcpy(impl.packet->data, frame.constData(), frame.size());
    impl.packet->pts = rtpTimestamp;

    // 排空解码器输出；receive 出错时已计数并上报
    auto drainFrames = [&]() {
        for (;;) {
            const int recvRet = avcodec_receive_frame(impl.ctx, impl.frame);
            if (recvRet == AVERROR(EAGAIN) || recvRet == AVERROR_EOF)
                return;
            if (recvRet < 0) {
                ++m_failedFrames;
                emit decodeError(QStringLiteral("receive_frame: %1").arg(avErr(recvRet)));
                return;
            }
            ++m_decodedFrames;
            if (m_codec == AAC) {
                // FLTP 平面 float → 16bit 交错小端
                const int channels = impl.frame->ch_layout.nb_channels;
                const int samples = impl.frame->nb_samples;
                // 图传链路只消费单声道/立体声：多声道流钳制输出到 2 声道，
                // 避免交错缓冲第 3 起声道携带未初始化内存
                const int outChannels = qBound(1, channels, 2);
                QByteArray pcm;
                pcm.resize(samples * outChannels * 2);
                auto *out = reinterpret_cast<int16_t *>(pcm.data());
                const float *left = reinterpret_cast<const float *>(impl.frame->data[0]);
                const float *right = outChannels > 1
                    ? reinterpret_cast<const float *>(impl.frame->data[1]) : nullptr;
                for (int i = 0; i < samples; ++i) {
                    out[i * outChannels] = int16_t(qBound(-32768.0f,
                        left[i] * 32767.0f, 32767.0f));
                    if (right)
                        out[i * outChannels + 1] = int16_t(qBound(-32768.0f,
                            right[i] * 32767.0f, 32767.0f));
                }
                emit audioPcm(pcm, impl.frame->sample_rate, outChannels);
            } else {
                // YUV → RGB888：QImage stride 直接作 sws 目标步长，零二次拷贝
                const int srcW = impl.frame->width;
                const int srcH = impl.frame->height;
                const int srcFmt = impl.frame->format;
                if (!impl.sws || impl.swsSrcW != srcW || impl.swsSrcH != srcH
                        || impl.swsSrcFmt != srcFmt) {
                    if (impl.sws)
                        sws_freeContext(impl.sws);
                    impl.sws = sws_getContext(srcW, srcH, AVPixelFormat(srcFmt),
                                              srcW, srcH, AV_PIX_FMT_RGB24,
                                              SWS_BILINEAR, nullptr, nullptr, nullptr);
                    impl.swsSrcW = srcW;
                    impl.swsSrcH = srcH;
                    impl.swsSrcFmt = srcFmt;
                    if (!impl.sws) {
                        emit decodeError(QStringLiteral("sws_getContext 失败"));
                        av_frame_unref(impl.frame);
                        return;
                    }
                }
                QImage image(srcW, srcH, QImage::Format_RGB888);
                uint8_t *dstData[1] = { image.bits() };
                const int dstStride[1] = { image.bytesPerLine() };
                // 转换失败时 image 像素是未初始化堆内存，绝不能上屏
                if (sws_scale(impl.sws, impl.frame->data, impl.frame->linesize,
                              0, srcH, dstData, dstStride) < 0) {
                    ++m_failedFrames;
                    emit decodeError(QStringLiteral("sws_scale 失败"));
                    av_frame_unref(impl.frame);
                    return;
                }
                emit videoFrame(image, rtpTimestamp);
            }
            av_frame_unref(impl.frame);
        }
    };

    int sendRet = avcodec_send_packet(impl.ctx, impl.packet);
    if (sendRet == AVERROR(EAGAIN)) {
        // FFmpeg 契约：EAGAIN = 输出缓冲满，须先排空 receive_frame，再重发
        // 同一个包。包数据此刻尚未 unref，重发是安全的——否则该包会被
        // 静默丢弃，解码器积压时表现为周期性丢帧
        drainFrames();
        sendRet = avcodec_send_packet(impl.ctx, impl.packet);
    }
    av_packet_unref(impl.packet);
    if (sendRet < 0) {
        ++m_failedFrames;
        // 坏帧不断流（RTP 丢包导致的引用错乱很常见），计数继续
        emit decodeError(QStringLiteral("send_packet: %1").arg(avErr(sendRet)));
        return;
    }
    drainFrames();
#else
    Q_UNUSED(frame)
    Q_UNUSED(rtpTimestamp)
#endif
}
