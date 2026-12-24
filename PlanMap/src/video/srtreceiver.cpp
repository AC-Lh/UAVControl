#include "srtreceiver.h"

#include "../core/startupconfig.h"

#include <QDebug>
#include <QDateTime>

#include <cstring>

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

namespace {
// 解析 Pi 写在 JPEG COM(FFFE) 段的 PLMAP_TS=<monotonic_ns>；无则返回 0。
// 只读 JPEG 头段，不依赖编解码器；H.264 包直接返回 0。
qint64 jpegStampNs(const unsigned char *data, int size)
{
    if (!data || size < 4 || data[0] != 0xFF || data[1] != 0xD8)
        return 0;
    int i = 2;
    while (i + 4 <= size) {
        if (data[i] != 0xFF)
            break;
        const int marker = data[i + 1];
        if (marker == 0xDA || marker == 0xD9)   // SOS / EOI
            break;
        const int len = (data[i + 2] << 8) | data[i + 3];
        if (len < 2 || i + 2 + len > size)
            break;
        if (marker == 0xFE && len > 2) {        // COM
            const char *p = reinterpret_cast<const char *>(data + i + 4);
            const int n = len - 2;
            static const char kPrefix[] = "PLMAP_TS=";
            const int plen = int(sizeof(kPrefix) - 1);
            if (n > plen && std::memcmp(p, kPrefix, size_t(plen)) == 0) {
                bool ok = false;
                const qint64 v = QByteArray(p + plen, n - plen)
                                     .toLongLong(&ok);
                if (ok)
                    return v;
            }
        }
        i += 2 + len;
    }
    return 0;
}
} // namespace

// H.264 SEI 时间戳（2026-12-07）：Pi 每帧在首个 VCL NALU 前插入
// user_data_unregistered(5) SEI，payload = "PLMAP-H264-TS-01" + ASCII 纳秒。
// 字节全为可打印字符（无 0x00），无需去 emulation prevention。
// 在 Annex-B 包内扫描 SEI NALU；无则返回 0。
qint64 h264SeiStampNs(const unsigned char *data, int size)
{
    if (!data || size < 8)
        return 0;
    static const char kUuid[] = "PLMAP-H264-TS-01";
    const int uuidLen = int(sizeof(kUuid) - 1);   // 16
    int i = 0;
    while (i + 4 < size) {
        int hdr = -1;
        if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) {
            hdr = i + 3;
        } else if (i + 4 < size && data[i] == 0 && data[i + 1] == 0
                   && data[i + 2] == 0 && data[i + 3] == 1) {
            hdr = i + 4;
        }
        if (hdr < 0 || hdr >= size) {
            ++i;
            continue;
        }
        const int nalType = data[hdr] & 0x1F;
        // NAL 结束位置 = 下一个起始码（找不到则到包尾）
        int end = size;
        for (int k = hdr + 1; k + 3 <= size; ++k) {
            if (data[k] == 0 && data[k + 1] == 0
                    && (data[k + 2] == 1
                        || (k + 3 < size && data[k + 2] == 0
                            && data[k + 3] == 1))) {
                end = k;
                break;
            }
        }
        if (nalType != 6) {          // 6 = SEI
            i = end;
            continue;
        }
        int p = hdr + 1;
        while (p + 1 < end) {
            int payloadType = data[p++];
            while (payloadType == 0xFF && p < end)     // 长格式累加
                payloadType += data[p++];
            if (p >= end)
                break;
            int payloadSize = data[p++];
            while (payloadSize == 0xFF && p < end)
                payloadSize += data[p++];
            if (payloadSize <= 0 || p + payloadSize > end)
                break;
            if (payloadType == 5 && payloadSize > uuidLen
                    && std::memcmp(data + p, kUuid, size_t(uuidLen)) == 0) {
                qint64 v = 0;
                int n = 0;
                for (int k = p + uuidLen; k < p + payloadSize; ++k) {
                    const unsigned char c = data[k];
                    if (c < '0' || c > '9')
                        break;
                    v = v * 10 + (c - '0');
                    ++n;
                }
                if (n > 0)
                    return v;
            }
            p += payloadSize;
        }
        i = end;
    }
    return 0;
}

SrtReceiver::SrtReceiver(QObject *parent)
    : QThread(parent)
{
}

SrtReceiver::~SrtReceiver()
{
    stop();
    if (!wait(kStopWaitMs)) {
        // 运行中的 QThread 被析构会 qFatal 终止进程（Qt 5.12）：宁可强制
        // 终止不可中断的阻塞段，也要把退出路径走完（2026-12-02 审查 S-09）
        qWarning() << "[SRT] 拉流线程未在" << kStopWaitMs
                   << "ms 内退出，强制终止";
        terminate();
        if (!wait(1000)) {
            qWarning() << "[SRT] 终止后线程仍未退出";
        }
    }
}

bool SrtReceiver::start(const QUrl &url)
{
    // join 判据必须用 QThread 自身运行态：m_running 在 run() 内部才置位，
    // QThread::start() 之后、run() 执行前的窗口内它还是 false——快速重连
    // 会跳过 join，与旧线程并发写 m_url（数据竞争）
    if (QThread::isRunning()) {
        stop();
        if (!wait(kStopWaitMs)) {
            // wait 超时后旧 run() 仍持有 m_url 读取路径，此刻覆写是竞争；
            // 拒绝本次启动并交由上层重连逻辑重试
            qWarning() << "[SRT] 旧拉流线程未在" << kStopWaitMs
                       << "ms 内退出，拒绝本次 start";
            return false;
        }
    }
    m_url = url;
    m_stop = false;
    QThread::start();
    return true;
}

void SrtReceiver::stop()
{
    m_stop = true;
}

int SrtReceiver::interruptCallback(void *opaque)
{
    auto *self = static_cast<SrtReceiver *>(opaque);
    return self && self->m_stop.load() ? 1 : 0;
}

void SrtReceiver::run()
{
#ifdef HAVE_FFMPEG
    // FFmpeg 网络层初始化（Winsock 等）：缺失会在首次 open 时
    // 以 DLL/网络初始化错误崩溃——AvDecoder 不用网络所以此前没调
    avformat_network_init();
    m_running = true;
    // 线程内自持 URL 副本：此后主线程对 m_url 的任何写入都不再影响本循环
    const QUrl url = m_url;

    AVFormatContext *ctx = nullptr;
    QString openError;
    VideoFailure openCode = VideoFailure::Unknown;
    if (!openInput(buildFfmpegUrl(url), url, &ctx, &openError, &openCode)) {
        m_running = false;
        // 空串 = 上下文分配失败（原有实现此处静默返回，不发失败信号）
        if (!m_stop && !openError.isEmpty())
            emit failed(openCode, openError);
        return;
    }

    int videoIndex = -1;
    int codecId = 0;
    QString probeError;
    VideoFailure probeCode = VideoFailure::Unknown;
    if (!probeStreams(ctx, &videoIndex, &codecId, &probeError, &probeCode)) {
        avformat_close_input(&ctx);
        m_running = false;
        if (!m_stop)
            emit failed(probeCode, probeError);
        return;
    }

    readLoop(ctx, videoIndex, codecId);

    avformat_close_input(&ctx);
    m_running = false;
    if (!m_stop)
        emit failed(VideoFailure::Media, QStringLiteral("SRT 流已断开"));
#else
    m_running = false;
    emit failed(VideoFailure::Decoder,
                QStringLiteral("解码库未启用：third_party/ffmpeg 缺失"));
#endif
}

#ifdef HAVE_FFMPEG

// 用户 URL → FFmpeg URL。
// srt://host:port?streamid=<id>&mode=caller&timeout=3000000
// streamid 走 mediamtx 约定：`read:<path>` 拉流 / `publish:<path>` 推流，
// 裸 path 会被 mediamtx 当成推流请求——与已有 RTSP 推流冲突，
// 握手被拒（实测 "Peer rejected connection"）。QML 传
// srt://host:port/stream 时自动补 read:；显式带 : 的（read:x /
// publish:x）原样尊重，便于对接非 mediamtx 源
//
// udp:// 直通：WSL 侧 ffmpeg 以 MPEG-TS 推裸 UDP（udp://@:5000 = 监听任意
// 地址收流），无需 RTSP/SRT 服务器，FFmpeg 自己就是 demuxer
QString SrtReceiver::buildFfmpegUrl(const QUrl &url) const
{
    if (url.scheme().compare(QStringLiteral("udp"), Qt::CaseInsensitive) == 0) {
        // 空 host（udp://@:5000）在 Windows 下 FFmpeg 优先绑 IPv6 ::，而推流
        // 侧是 IPv4（WSL/NAT 172.x）——包会被全部丢弃且不报错。显式绑
        // 0.0.0.0 归一为 IPv4 监听（实测 5000 端口归属从 :: 变 0.0.0.0）
        QUrl listenUrl = url;
        if (listenUrl.host().isEmpty())
            listenUrl.setHost(QStringLiteral("0.0.0.0"));
        return listenUrl.toString();
    }
    const QString path = url.path().startsWith(QLatin1Char('/'))
                             ? url.path().mid(1)
                             : url.path();
    const QString raw = path.isEmpty() ? QStringLiteral("stream") : path;
    const QString streamId = raw.contains(QLatin1Char(':'))
                                 ? raw
                                 : QStringLiteral("read:") + raw;
    // streamid 是 query 参数值：& % # 等字符会破坏参数串，百分号编码；
    //  ":" 保留（mediamtx 期望 read:path 原样可见）
    const QByteArray streamIdParam = streamId.toUtf8()
        .toPercentEncoding(QByteArrayLiteral(":"),
                           QByteArrayLiteral("=&%#"));
    return QStringLiteral("srt://%1:%2?streamid=%3&mode=caller&timeout=%4")
        .arg(url.host())
        .arg(url.port(StartupConfig::srtDefaultPort()))
        .arg(QString::fromLatin1(streamIdParam))
        .arg(StartupConfig::srtTimeoutUs());
}

bool SrtReceiver::openInput(const QString &ffUrl, const QUrl &url,
                            AVFormatContext **ctxOut, QString *error,
                            VideoFailure *code)
{
    AVFormatContext *ctx = avformat_alloc_context();
    if (!ctx)
        return false;   // *error 留空：与拆分前一致，不发失败信号
    // 中断回调必须挂在手动分配的 ctx 上（avformat_open_input 内部分配的
    // ctx 拿不到这个挂载点）：udp://@:port 监听式打开等首包会一直阻塞，
    // stop() 只置标志位唤不醒 FFmpeg——回调让阻塞 IO 每轮都能查标志
    ctx->interrupt_callback.callback = &SrtReceiver::interruptCallback;
    ctx->interrupt_callback.opaque = this;
    AVDictionary *opts = nullptr;
    // SRT latency（µs 之外该参数单位是 ms）：缓冲 120ms 吸收无线链路抖动
    // 可经 PLANMAP_SRT_LATENCY_US 覆盖（默认 120000）。
    const QByteArray latency = QByteArray::number(StartupConfig::srtLatencyUs());
    av_dict_set(&opts, "latency", latency.constData(), 0);
    // 注：ffmpeg srt 协议的 latency 参数单位为 µs（内部 /1000 传给 libsrt 的 ms）
    if (url.scheme().compare(QStringLiteral("udp"), Qt::CaseInsensitive) == 0) {
        // udp:// 无读超时：推流停发后 av_read_frame 会永久阻塞，画面冻结
        // 且状态仍显示"已连接"。5s 无数据即返回错误，交给重连（S-09）
        // 可经 PLANMAP_UDP_TIMEOUT_US 覆盖（默认 5000000）。
        const QByteArray udpTimeout =
            QByteArray::number(StartupConfig::udpReadTimeoutUs());
        av_dict_set(&opts, "timeout", udpTimeout.constData(), 0);
    }

    const int ret = avformat_open_input(&ctx, ffUrl.toUtf8().constData(),
                                        nullptr, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        if (error)
            *error = QStringLiteral("SRT 连接失败：%1").arg(srtAvErr(ret));
        if (code)
            *code = VideoFailure::Network;
        return false;
    }
    *ctxOut = ctx;
    return true;
}

bool SrtReceiver::probeStreams(AVFormatContext *ctx, int *videoIndex,
                               int *codecIdOut, QString *error,
                               VideoFailure *code)
{
    if (avformat_find_stream_info(ctx, nullptr) < 0) {
        if (error)
            *error = QStringLiteral("SRT 流信息探测失败");
        if (code)
            *code = VideoFailure::Media;
        return false;
    }
    const int vidx = av_find_best_stream(ctx, AVMEDIA_TYPE_VIDEO, -1, -1,
                                         nullptr, 0);
    if (vidx < 0) {
        if (error)
            *error = QStringLiteral("SRT 流中无视频轨");
        if (code)
            *code = VideoFailure::NoVideo;
        return false;
    }

    // 让上层在首帧到达前按真实 codec 选解码器（Pi 路B 是裸 MJPEG，
    // 与路A 的 H.264 共用同一条 udp:// 直收通道）
    const AVCodecID codecId = ctx->streams[vidx]->codecpar->codec_id;
    if (const AVCodecParameters *par = ctx->streams[vidx]->codecpar) {
        emit codecDetected(QString::fromLatin1(avcodec_get_name(par->codec_id)));
    }
    *videoIndex = vidx;
    *codecIdOut = static_cast<int>(codecId);
    return true;
}

void SrtReceiver::readLoop(AVFormatContext *ctx, int videoIndex, int codecId)
{
    AVPacket *pkt = av_packet_alloc();
    while (!m_stop) {
        const int ret = av_read_frame(ctx, pkt);
        if (ret < 0) {
            if (ret == AVERROR(EAGAIN)) {
                av_usleep(10 * 1000);
                continue;
            }
            av_packet_unref(pkt);
            break; // 断流/超时 → 收口走重连
        }
        if (pkt->stream_index == videoIndex && pkt->size > 0) {
            // emit 前复查停止标志：stop() 后不再向已收口的管线投递
            if (!m_stop) {
                const QByteArray bytes(
                    reinterpret_cast<const char *>(pkt->data), pkt->size);
                // 时间戳：MJPEG 取 JPEG COM 段，H.264 取 SEI（Pi 每帧注入）
                qint64 stampNs = 0;
                if (codecId == static_cast<int>(AV_CODEC_ID_MJPEG))
                    stampNs = jpegStampNs(pkt->data, pkt->size);
                else if (codecId == static_cast<int>(AV_CODEC_ID_H264))
                    stampNs = h264SeiStampNs(pkt->data, pkt->size);
                emit frameReady(bytes, pkt->pts, stampNs);
                emit bytesReceived(pkt->size);
            }
        }
        av_packet_unref(pkt);
    }
    av_packet_free(&pkt);
}

#endif // HAVE_FFMPEG
