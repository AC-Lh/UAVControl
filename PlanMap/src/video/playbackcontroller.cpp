#include "playbackcontroller.h"

#include "avdecoder.h"
#include "../core/apppaths.h"

#include <QDir>
#include <QFileInfo>
#include <QQuickImageProvider>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
}
#endif

namespace {

QString recordingsDir()
{
    return AppPaths::recordingsDir();
}

// 录像回放的帧供给器（与 VideoImageProvider 同模式：QML Image 每
// frameId 改一次 source 同步重取；heap 构造，引擎接管所有权）
class PlaybackImageProvider : public QQuickImageProvider
{
public:
    explicit PlaybackImageProvider(PlaybackController *controller)
        : QQuickImageProvider(QQuickImageProvider::Image)
        , m_controller(controller)
    {
    }

    QImage requestImage(const QString &, QSize *size,
                        const QSize &) override
    {
        // 退出序列里 engine 可能先于 controller 析构，provider 仍会收到
        // 一次 requestImage（QML 渲染线程）——判空避免悬垂访问
        if (!m_controller) {
            if (size) *size = QSize();
            return QImage();
        }
        const QImage img = m_controller->frame();
        if (size) *size = img.size();
        return img;
    }

private:
    PlaybackController *m_controller = nullptr;
};

} // namespace

PlaybackController::PlaybackController(QObject *parent)
    : QObject(parent)
    , m_decoder(new AvDecoder(this))
{
    m_tick.setInterval(33);
    connect(&m_tick, &QTimer::timeout, this, [this]() { pumpFrame(); });
    // 解码输出接管（缺失此连接时 m_frame 恒为空、frameId 恒 0——
    // 回放画面永远不出现，设置页一直停在"点击播放开始回放"占位）。
    // 写侧与读侧跨线程（见 m_frameMutex 注释），像素交接在锁内完成。
    connect(m_decoder, &AvDecoder::videoFrame, this,
            [this](const QImage &image, quint32) {
        {
            QMutexLocker locker(&m_frameMutex);
            m_frame = image;
        }
        ++m_frameId;
        emit frameIdChanged();
    });
}

PlaybackController::~PlaybackController()
{
    close();
}

QQuickImageProvider *PlaybackController::createImageProvider()
{
    return new PlaybackImageProvider(this);
}

QImage PlaybackController::frame() const
{
    // 读侧在 QML 图像线程（requestImage），写侧主线程（解码回调）
    QMutexLocker locker(&m_frameMutex);
    return m_frame;
}

void PlaybackController::setStatus(const QString &text)
{
    m_statusText = text;
    emit stateChanged();
}

void PlaybackController::setPlaying(bool on)
{
    if (m_playing == on) return;
    m_playing = on;
    if (on) m_tick.start(); else m_tick.stop();
    emit stateChanged();
}

bool PlaybackController::open(const QString &fileName)
{
    // 文件名防穿越：只允许纯文件名（与 VideoRecorder::removeRecording 同一白名单思路）
    if (fileName.contains(QLatin1Char('/')) || fileName.contains(QLatin1Char('\\'))
            || fileName.contains(QStringLiteral(".."))) {
        setStatus(QStringLiteral("非法文件名"));
        return false;
    }
    return openInternal(recordingsDir() + QLatin1Char('/') + fileName, fileName);
}

bool PlaybackController::openPath(const QString &absolutePath)
{
    // 会话视频在 flights 目录，手动录像在 recordings 目录；两者之外一律拒绝
    const QString f = QDir::cleanPath(absolutePath);
    const QString flightsRoot = QDir::cleanPath(AppPaths::flightsDir());
    const QString recRoot = QDir::cleanPath(recordingsDir());
    if (!f.startsWith(flightsRoot + QLatin1Char('/'))
            && !f.startsWith(recRoot + QLatin1Char('/'))) {
        setStatus(QStringLiteral("非法视频路径"));
        return false;
    }
    return openInternal(f, QFileInfo(f).fileName());
}

bool PlaybackController::openInternal(const QString &path, const QString &displayName)
{
#ifdef HAVE_FFMPEG
    if (m_open) close();
    // 显式 mpegts demuxer：录像都是本应用产的 TS（小文件走自动探测会
    // 被低分误判成 mpeg 格式，读出 0 流——实测）
    const AVInputFormat *tsFmt = av_find_input_format("mpegts");
    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, path.toUtf8().constData(),
                            tsFmt, nullptr) < 0 || fmt == nullptr) {
        setStatus(QStringLiteral("无法打开录像文件"));
        return false;
    }
    if (avformat_find_stream_info(fmt, nullptr) < 0) {
        avformat_close_input(&fmt);
        setStatus(QStringLiteral("无法解析录像流信息"));
        return false;
    }
    int videoStream = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1,
                                          nullptr, 0);
    if (videoStream < 0) {
        avformat_close_input(&fmt);
        setStatus(QStringLiteral("录像中没有视频轨"));
        return false;
    }
    const AVStream *vs = fmt->streams[videoStream];
    AvDecoder::Codec codec;
    if (vs->codecpar->codec_id == AV_CODEC_ID_H264) {
        codec = AvDecoder::H264;
    } else if (vs->codecpar->codec_id == AV_CODEC_ID_H265) {
        codec = AvDecoder::H265;
    } else {
        avformat_close_input(&fmt);
        setStatus(QStringLiteral("不支持的录像编码"));
        return false;
    }
    QString error;
    if (!m_decoder->open(codec, QByteArray(), &error)) {
        avformat_close_input(&fmt);
        setStatus(error);
        return false;
    }

    m_fmt = fmt;
    m_videoStream = videoStream;
    m_open = true;
    m_fileName = displayName;
    // duration（time_base → ms；TS 的 duration 可能为估算值，够进度条用）
    m_durationMs = fmt->duration > 0
        ? int(fmt->duration * 1000 / AV_TIME_BASE) : 0;
    m_positionMs = 0;
    m_basePts = -1;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
    }
    emit positionChanged();
    // 打开即预读首帧（暂停态显示首帧画面，而不是黑窗）
    pumpFrame();
    setStatus(QStringLiteral("已打开 %1").arg(displayName));
    return true;
#else
    Q_UNUSED(path)
    Q_UNUSED(displayName)
    setStatus(QStringLiteral("解码库未启用，无法回放"));
    return false;
#endif
}

void PlaybackController::close()
{
    m_tick.stop();
    m_playing = false;
    m_open = false;
#ifdef HAVE_FFMPEG
    if (m_fmt) {
        avformat_close_input(&m_fmt);
        m_fmt = nullptr;
    }
#endif
    m_videoStream = -1;
    m_decoder->close();
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
    }
    m_durationMs = 0;
    m_positionMs = 0;
    m_fileName.clear();
    emit positionChanged();
    emit stateChanged();
    emit frameIdChanged();
}

void PlaybackController::play()
{
    if (m_open && !m_playing) {
        if (m_durationMs > 0 && m_positionMs >= m_durationMs) {
            seekMs(0);   // 播完再点播放 = 从头
        }
        setPlaying(true);
    }
}

void PlaybackController::pause()
{
    setPlaying(false);
}

void PlaybackController::togglePlayPause()
{
    if (m_playing) pause(); else play();
}

void PlaybackController::seekMs(int ms)
{
#ifdef HAVE_FFMPEG
    if (!m_open || m_fmt == nullptr || m_videoStream < 0) return;
    const AVStream *vs = m_fmt->streams[m_videoStream];
    const qint64 target = qint64(ms) * vs->time_base.den
                          / (qint64(vs->time_base.num) * 1000);
    // 回退到目标前的最近关键帧（TS 无精确 seek index，见类注释）
    if (av_seek_frame(m_fmt, m_videoStream, target,
                      AVSEEK_FLAG_BACKWARD) < 0) {
        return;
    }
    m_decoder->close();
    QString error;
    m_decoder->open(m_decoder->codec(), QByteArray(), &error);
    m_basePts = -1;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
    }
    // 追帧：读到 target（暂停态也要出画面）。pumpFrame 每次只读一包，
    // 由本循环驱动；带 150ms 墙钟预算——大文件/慢盘上向前拖进度条
    // 不能长时间冻结 UI，预算耗尽就停在最近一帧（接受关键帧级精度）。
    m_decoding = true;
    m_seekTargetMs = ms;
    const bool wasPlaying = m_playing;
    setPlaying(false);
    const int maxFrames = 600;      // 追帧上限（防坏文件无限读）
    QElapsedTimer seekClock;
    seekClock.start();
    for (int i = 0; i < maxFrames; ++i) {
        pumpFrame();
        if (!m_decoding) break;
        if (seekClock.elapsed() > 150) {
            m_decoding = false;     // 停止追帧：显示最近解出的帧
            break;
        }
    }
    setPlaying(wasPlaying);
    emit frameIdChanged();
#else
    Q_UNUSED(ms)
#endif
}

// 读一包并喂解码器。播放态由 tick 驱动；seek 追帧态由 seekMs 循环驱动。
void PlaybackController::pumpFrame()
{
#ifdef HAVE_FFMPEG
    if (!m_open || m_fmt == nullptr) return;
    AVPacket pkt;
    av_init_packet(&pkt);
    while (true) {
        if (av_read_frame(m_fmt, &pkt) < 0) {
            handleEof();
            return;
        }
        if (pkt.stream_index != m_videoStream) {
            av_packet_unref(&pkt);
            continue;
        }
        // pts 归零（TS 起始 pts 任意）+ 90kHz → ms
        if (m_basePts < 0 && pkt.pts != AV_NOPTS_VALUE) {
            m_basePts = pkt.pts;
        }
        if (pkt.pts != AV_NOPTS_VALUE) {
            const AVStream *vs = m_fmt->streams[m_videoStream];
            const qint64 relPts = qMax<qint64>(0, pkt.pts - m_basePts);
            const int positionMs = int(relPts * 1000 * vs->time_base.num
                                       / vs->time_base.den);
            // 逐包推进进度条（独立 NOTIFY，只在实际变化时发——
            // 100ms 级别的 PTS 步进不该每包重估 QML 绑定）
            if (positionMs != m_positionMs) {
                m_positionMs = positionMs;
                emit positionChanged();
            }
        }
        // TS 包是流分段而非完整帧：AvDecoder 的 avcodec_send_packet
        // 自带跨包聚合（解码器缓冲），直接整包喂入
        m_decoder->feed(QByteArray(reinterpret_cast<const char *>(pkt.data),
                                   pkt.size),
                        quint32(qMax<qint64>(0, pkt.pts - m_basePts)));
        av_packet_unref(&pkt);

        if (m_decoding) {
            // 追帧：解码出的最新帧达到目标位（±1 帧窗口）即停
            if (m_seekTargetMs <= 0
                    || m_positionMs >= m_seekTargetMs
                    || m_positionMs >= m_seekTargetMs - 40) {
                m_decoding = false;
                emit frameIdChanged();
            }
            // 每次只读一包返回，由 seekMs 的循环（带墙钟预算）驱动下一步
            return;
        }
        return;   // 播放态：一 tick 一包，帧率由 tick 间隔近似
    }
#endif
}

void PlaybackController::handleEof()
{
    // EOF：停在本片末尾（保留最后一帧画面）
    setPlaying(false);
    if (m_durationMs > 0) {
        m_positionMs = m_durationMs;
        emit positionChanged();
    }
    setStatus(QStringLiteral("播放结束"));
    emit stateChanged();
}
