#include "srtreceiver.h"

#include <QDebug>
#include <QDateTime>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavformat/avformat.h>
#include <libavutil/error.h>
#include <libavutil/time.h>
}
#endif

static QString srtAvErr(int errnum)
{
#ifdef HAVE_FFMPEG
    char buf[AV_ERROR_MAX_STRING_SIZE] = {0};
    av_strerror(errnum, buf, sizeof(buf));
    return QString::fromLatin1(buf);
#else
    Q_UNUSED(errnum)
    return QString();
#endif
}

SrtReceiver::SrtReceiver(QObject *parent)
    : QThread(parent)
{
}

SrtReceiver::~SrtReceiver()
{
    stop();
    wait(kStopWaitMs);
}

void SrtReceiver::start(const QUrl &url)
{
    if (isRunning()) {
        stop();
        wait(kStopWaitMs);
    }
    m_url = url;
    m_stop = false;
    QThread::start();
}

void SrtReceiver::stop()
{
    m_stop = true;
}

void SrtReceiver::run()
{
#ifdef HAVE_FFMPEG
    // FFmpeg 网络层初始化（Winsock 等）：缺失会在首次 open 时
    // 以 DLL/网络初始化错误崩溃——AvDecoder 不用网络所以此前没调
    avformat_network_init();
    m_running = true;

    // srt://host:port?streamid=<id>&mode=caller&timeout=3000000
    // streamid 走 mediamtx 约定：`read:<path>` 拉流 / `publish:<path>` 推流，
    // 裸 path 会被 mediamtx 当成推流请求——与已有 RTSP 推流冲突，
    // 握手被拒（实测 "Peer rejected connection"）。QML 传
    // srt://host:port/stream 时自动补 read:；显式带 : 的（read:x /
    // publish:x）原样尊重，便于对接非 mediamtx 源
    const QString path = m_url.path().startsWith(QLatin1Char('/'))
                             ? m_url.path().mid(1)
                             : m_url.path();
    const QString raw = path.isEmpty() ? QStringLiteral("stream") : path;
    const QString streamId = raw.contains(QLatin1Char(':'))
                                 ? raw
                                 : QStringLiteral("read:") + raw;
    QString ffUrl = QStringLiteral("srt://%1:%2?streamid=%3&mode=caller&timeout=3000000")
                        .arg(m_url.host())
                        .arg(m_url.port(8890))
                        .arg(streamId);

    AVFormatContext *ctx = nullptr;
    AVDictionary *opts = nullptr;
    // SRT latency（µs 之外该参数单位是 ms）：缓冲 120ms 吸收无线链路抖动
    av_dict_set(&opts, "latency", "120000", 0); // libavformat srt: latency µs? 见下注
    // 注：ffmpeg srt 协议的 latency 参数单位为 µs（内部 /1000 传给 libsrt 的 ms）

    int ret = avformat_open_input(&ctx, ffUrl.toUtf8().constData(),
                                  nullptr, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        m_running = false;
        emit failed(QStringLiteral("SRT 连接失败：%1").arg(srtAvErr(ret)));
        return;
    }
    if (avformat_find_stream_info(ctx, nullptr) < 0) {
        avformat_close_input(&ctx);
        m_running = false;
        emit failed(QStringLiteral("SRT 流信息探测失败"));
        return;
    }
    const int vidx = av_find_best_stream(ctx, AVMEDIA_TYPE_VIDEO, -1, -1,
                                         nullptr, 0);
    if (vidx < 0) {
        avformat_close_input(&ctx);
        m_running = false;
        emit failed(QStringLiteral("SRT 流中无视频轨"));
        return;
    }

    AVPacket *pkt = av_packet_alloc();
    while (!m_stop) {
        ret = av_read_frame(ctx, pkt);
        if (ret < 0) {
            if (ret == AVERROR(EAGAIN)) {
                av_usleep(10 * 1000);
                continue;
            }
            av_packet_unref(pkt);
            break; // 断流/超时 → 收口走重连
        }
        if (pkt->stream_index == vidx && pkt->size > 0) {
            emit frameReady(
                QByteArray(reinterpret_cast<const char *>(pkt->data),
                           pkt->size),
                pkt->pts);
            emit bytesReceived(pkt->size);
        }
        av_packet_unref(pkt);
    }
    av_packet_free(&pkt);
    avformat_close_input(&ctx);
    m_running = false;
    if (!m_stop)
        emit failed(QStringLiteral("SRT 流已断开"));
#else
    m_running = false;
    emit failed(QStringLiteral("解码库未启用：third_party/ffmpeg 缺失"));
#endif
}
