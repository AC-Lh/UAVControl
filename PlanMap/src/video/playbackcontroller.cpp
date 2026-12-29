#include "playbackcontroller.h"

#include "avdecoder.h"
#include "../core/apppaths.h"

#include <QDir>
#include <QFileInfo>
#include <QQuickImageProvider>

#include <limits>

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
    connect(&m_tick, &QTimer::timeout, this, [this]() { tick(); });
    // 解码输出接管（缺失此连接时 m_frame 恒为空、frameId 恒 0——
    // 回放画面永远不出现，设置页一直停在"点击播放开始回放"占位）。
    // 写侧与读侧跨线程（见 m_frameMutex 注释），像素交接在锁内完成。
    connect(m_decoder, &AvDecoder::videoFrame, this,
            [this](const QImage &image, quint32) {
        {
            QMutexLocker locker(&m_frameMutex);
            m_frame = image;
            m_hasFrame = true;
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
    if (on) {
        // 以进入播放态的真实时间起算，后续按真实经过时间推进水位
        m_playClock.restart();
        m_playTargetMs = m_positionMs;
        m_tick.start();
    } else {
        m_tick.stop();
    }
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
    } else if (vs->codecpar->codec_id == AV_CODEC_ID_MJPEG) {
        // SRT MJPEG 现已走 onFrame 重封装 MPEG-TS，回放需同口径支持
        codec = AvDecoder::MJPEG;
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
    if (!m_pkt) {
        m_pkt = av_packet_alloc();
        if (!m_pkt) {
            m_decoder->close();
            avformat_close_input(&fmt);
            setStatus(QStringLiteral("回放资源分配失败"));
            return false;
        }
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
    m_pendingValid = false;
    m_pendingPosMs = 0;
    m_eof = false;
    m_playTargetMs = 0;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
        m_hasFrame = false;
    }
    ++m_frameId;
    emit positionChanged();
    emit frameIdChanged();
    // 打开即预解码首个到时刻的帧（暂停态显示首帧画面，而不是黑窗）
    pumpTo(0, 150);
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
#ifdef HAVE_FFMPEG
    if (m_pkt) {
        av_packet_free(&m_pkt);
        m_pkt = nullptr;
    }
#endif
    m_decoder->close();
    m_basePts = -1;
    m_pendingValid = false;
    m_pendingPosMs = 0;
    m_eof = false;
    m_playTargetMs = 0;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
        m_hasFrame = false;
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
        if (m_eof || (m_durationMs > 0 && m_positionMs >= m_durationMs)) {
            seekMs(0);   // 播完再点播放 = 从头
            if (m_eof) {
                return;  // seek 失败（文件损坏）：保持停止态
            }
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
    if (!m_open || m_fmt == nullptr || m_videoStream < 0 || !m_pkt) return;
    const AVStream *vs = m_fmt->streams[m_videoStream];
    qint64 targetMs = qMax<qint64>(0, ms);
    if (m_durationMs > 0) {
        targetMs = qMin<qint64>(targetMs, m_durationMs);
    }
    // 时间基准取打开/首包读出的 m_basePts（seek 后不清零，否则进度会回 0）
    const qint64 base = m_basePts >= 0 ? m_basePts : 0;
    const qint64 targetPts = base + targetMs * vs->time_base.den
                             / (qint64(vs->time_base.num) * 1000);
    // 回退到目标前的最近关键帧（TS 无精确 seek index，见类注释）
    if (av_seek_frame(m_fmt, m_videoStream, targetPts,
                      AVSEEK_FLAG_BACKWARD) < 0) {
        return;
    }
    // 解码器从关键帧重新起解（丢弃 seek 前的参考帧状态）
    m_decoder->close();
    QString error;
    m_decoder->open(m_decoder->codec(), QByteArray(), &error);
    av_packet_unref(m_pkt);
    m_pendingValid = false;
    m_pendingPosMs = 0;
    m_eof = false;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
        m_hasFrame = false;
    }
    ++m_frameId;
    emit frameIdChanged();
    const bool wasPlaying = m_playing;
    setPlaying(false);
    // 追帧到目标（带 150ms 墙钟预算，避免慢盘/大跨度长时冻结 UI；
    // 预算用尽后停在最近解出的帧，播放态由后续 tick 继续追）。
    // 目标在末尾时放宽到 INT64_MAX：容器时长可能略小于末包 PTS，
    // 否则末包会被 pending 卡住、永远到不了 EOF。
    const qint64 pumpTarget = (m_durationMs > 0 && targetMs >= m_durationMs)
            ? std::numeric_limits<qint64>::max() : targetMs;
    pumpTo(pumpTarget, 150);
    const bool keepPlaying = wasPlaying && !m_eof;
    setPlaying(keepPlaying);
    if (keepPlaying) {
        // 以目标位续跑（预算用尽时由后续 tick 继续追到目标）
        m_playClock.restart();
        m_playTargetMs = targetMs;
    }
#else
    Q_UNUSED(ms)
#endif
}

// 真实经过时间驱动播放水位：吞吐由 PTS 决定，不受 QTimer 抖动影响
void PlaybackController::tick()
{
    if (!m_playing || !m_open) return;
    m_playTargetMs += m_playClock.restart();
    if (m_durationMs > 0) {
        m_playTargetMs = qMin<qint64>(m_playTargetMs, m_durationMs);
    }
    const qint64 target = (m_durationMs > 0 && m_playTargetMs >= m_durationMs)
            ? std::numeric_limits<qint64>::max() : m_playTargetMs;
    pumpTo(target);
}

bool PlaybackController::readNextVideoPacket()
{
#ifdef HAVE_FFMPEG
    if (!m_fmt || !m_pkt) return false;
    while (av_read_frame(m_fmt, m_pkt) >= 0) {
        if (m_pkt->stream_index != m_videoStream) {
            av_packet_unref(m_pkt);
            continue;
        }
        if (m_pkt->pts != AV_NOPTS_VALUE) {
            if (m_basePts < 0) m_basePts = m_pkt->pts;
            const AVStream *vs = m_fmt->streams[m_videoStream];
            const qint64 relPts = qMax<qint64>(0, m_pkt->pts - m_basePts);
            m_pendingPosMs = relPts * 1000 * vs->time_base.num
                             / vs->time_base.den;
        } else {
            m_pendingPosMs = m_positionMs;
        }
        m_pendingValid = true;
        return true;
    }
#endif
    return false;
}

void PlaybackController::pumpTo(qint64 targetMs, int budgetMs)
{
#ifdef HAVE_FFMPEG
    if (!m_open || !m_fmt || !m_pkt) return;
    QElapsedTimer budget;
    if (budgetMs >= 0) budget.start();
    while (true) {
        if (budgetMs >= 0 && budget.elapsed() >= budgetMs) return;
        if (!m_pendingValid) {
            if (m_eof) return;
            if (!readNextVideoPacket()) {
                m_eof = true;
                handleEof();
                return;
            }
        }
        if (m_pendingPosMs > targetMs) return;
        if (int(m_pendingPosMs) != m_positionMs) {
            m_positionMs = int(m_pendingPosMs);
            emit positionChanged();
        }
        // TS 包是流分段而非完整帧：AvDecoder 的 avcodec_send_packet
        // 自带跨包聚合（解码器缓冲），直接整包喂入
        const qint64 ts = (m_pkt->pts == AV_NOPTS_VALUE || m_basePts < 0)
                ? 0 : qMax<qint64>(0, m_pkt->pts - m_basePts);
        m_decoder->feed(QByteArray(reinterpret_cast<const char *>(m_pkt->data),
                                   m_pkt->size),
                        quint32(ts));
        av_packet_unref(m_pkt);
        m_pendingValid = false;
    }
#else
    Q_UNUSED(targetMs)
    Q_UNUSED(budgetMs)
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
}
