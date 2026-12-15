#include "sessionplayer.h"

#include "../core/apppaths.h"
#include "../core/vehiclestate.h"
#include "../video/avdecoder.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQuickImageProvider>
#include <QVariantMap>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
}
#endif

namespace {

// 读取 json 侧车里的 wallStartUs（分钟：session.json / video.ts.meta）
qint64 readJsonWallStart(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    return static_cast<qint64>(o.value(QStringLiteral("wallStartUs")).toDouble());
}

// 会话内的视频文件：优先 video.ts，断流重连产生的分段取 video_2.ts…
QString findSessionVideo(const QString &sessionDir)
{
    const QString primary = sessionDir + QStringLiteral("/video.ts");
    if (QFile::exists(primary)) {
        return primary;
    }
    const QFileInfoList files = QDir(sessionDir).entryInfoList(
        QStringList() << QStringLiteral("video_*.ts"), QDir::Files, QDir::Name);
    return files.isEmpty() ? QString() : files.first().absoluteFilePath();
}

// 会话视频的帧供给器（与 VideoImageProvider/PlaybackImageProvider 同模式）
class SessionImageProvider : public QQuickImageProvider
{
public:
    explicit SessionImageProvider(SessionPlayer *player)
        : QQuickImageProvider(QQuickImageProvider::Image), m_player(player)
    {
    }
    QImage requestImage(const QString &, QSize *size,
                        const QSize &) override
    {
        if (!m_player) {
            if (size) *size = QSize();
            return QImage();
        }
        const QImage img = m_player->frame();
        if (size) *size = img.size();
        return img;
    }

private:
    SessionPlayer *m_player = nullptr;
};

} // namespace

SessionPlayer::SessionPlayer(QObject *parent)
    : QObject(parent)
    , m_replay(this)
    , m_decoder(new AvDecoder(this))
{
    // 数据注入复用地面站同一解算路径：回放报文进 VehicleState
    connect(&m_replay, &ReplayEngine::messageReplayed, this,
            [this](const mavlink_message_t &msg) {
        if (!m_vehicle) {
            m_vehicle = new VehicleState(msg.sysid, this);
            emit currentVehicleChanged();
        }
        m_vehicle->handleMessage(msg);
    });
    connect(&m_replay, &ReplayEngine::resetRequested, this,
            [this]() {
        if (m_vehicle) {
            delete m_vehicle;
            m_vehicle = nullptr;
        }
        emit currentVehicleChanged();
    });

    // 解码帧交接（写侧主线程，读侧 QML 渲染线程 → 锁内换帧）
    connect(m_decoder, &AvDecoder::videoFrame, this,
            [this](const QImage &image, quint32) {
        {
            QMutexLocker locker(&m_frameMutex);
            m_frame = image;
        }
        ++m_frameId;
        emit frameIdChanged();
    });

    m_tick.setInterval(int(1000.0 / m_fps));
    connect(&m_tick, &QTimer::timeout, this, [this]() { tick(); });
}

SessionPlayer::~SessionPlayer()
{
    close();
}

QImage SessionPlayer::frame() const
{
    QMutexLocker locker(&m_frameMutex);
    return m_frame;
}

QObject *SessionPlayer::currentVehicle() const
{
    return m_vehicle;
}

QQuickImageProvider *SessionPlayer::createImageProvider()
{
    return new SessionImageProvider(this);
}

void SessionPlayer::setStatus(const QString &text)
{
    m_statusText = text;
    emit stateChanged();
}

void SessionPlayer::setPlaying(bool on)
{
    if (m_playing == on) {
        return;
    }
    m_playing = on;
    if (on) m_tick.start(); else m_tick.stop();
    emit stateChanged();
}

void SessionPlayer::setSpeed(double speed)
{
    const double clamped = qBound(0.25, speed, 8.0);
    if (qFuzzyCompare(clamped, m_speed)) return;
    m_speed = clamped;
    emit speedChanged();
}

void SessionPlayer::setFps(double fps)
{
    // 老师要求的"一秒 25 帧"为默认；允许 15/25/30 切换做对比演示
    const double clamped = qBound(5.0, fps, 60.0);
    if (qFuzzyCompare(clamped, m_fps)) return;
    m_fps = clamped;
    m_tick.setInterval(int(1000.0 / m_fps));
    emit fpsChanged();
}

QString SessionPlayer::sessionsRoot() const
{
    return AppPaths::flightsDir();
}

QVariantList SessionPlayer::listSessions() const
{
    QVariantList list;
    QDir dir(sessionsRoot());
    const QFileInfoList sessions = dir.entryInfoList(
        QStringList() << QStringLiteral("flight_*"), QDir::Dirs, QDir::Time);
    for (const QFileInfo &si : sessions) {
        const QString base = si.absoluteFilePath();
        const QString tlog = base + QStringLiteral("/data.tlog");
        if (!QFile::exists(tlog)) continue;

        const QString video = findSessionVideo(base);
        const bool hasVideo = !video.isEmpty();
        qint64 total = QFileInfo(tlog).size();
        if (hasVideo) total += QFileInfo(video).size();

        // session.json 提供起止墙钟；缺失时用 tlog 首字节兜底
        qint64 wallStart = 0, wallEnd = 0;
        QFile sf(base + QStringLiteral("/session.json"));
        if (sf.open(QIODevice::ReadOnly)) {
            const QJsonObject o = QJsonDocument::fromJson(sf.readAll()).object();
            wallStart = qint64(o.value(QStringLiteral("wallStartUs")).toDouble());
            wallEnd = qint64(o.value(QStringLiteral("wallEndUs")).toDouble());
        }

        QVariantMap m;
        m.insert(QStringLiteral("name"), si.fileName());
        m.insert(QStringLiteral("hasVideo"), hasVideo);
        m.insert(QStringLiteral("sizeText"),
                 total >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(total / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(total / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 si.lastModified().toString(QStringLiteral("MM-dd hh:mm")));
        m.insert(QStringLiteral("wallStartUs"), QVariant::fromValue(wallStart));
        m.insert(QStringLiteral("wallEndUs"), QVariant::fromValue(wallEnd));
        list.append(m);
    }
    return list;
}

bool SessionPlayer::openVideo(const QString &path)
{
#ifdef HAVE_FFMPEG
    if (!QFile::exists(path)) {
        return false;
    }
    const AVInputFormat *tsFmt = av_find_input_format("mpegts");
    AVFormatContext *fmt = nullptr;
    if (avformat_open_input(&fmt, path.toUtf8().constData(), tsFmt, nullptr) < 0
            || fmt == nullptr) {
        return false;
    }
    if (avformat_find_stream_info(fmt, nullptr) < 0) {
        avformat_close_input(&fmt);
        return false;
    }
    const int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (vs < 0) {
        avformat_close_input(&fmt);
        return false;
    }
    AvDecoder::Codec codec;
    const AVCodecID cid = fmt->streams[vs]->codecpar->codec_id;
    if (cid == AV_CODEC_ID_H264) {
        codec = AvDecoder::H264;
    } else if (cid == AV_CODEC_ID_H265) {
        codec = AvDecoder::H265;
    } else {
        avformat_close_input(&fmt);
        return false;
    }
    QString error;
    if (!m_decoder->open(codec, QByteArray(), &error)) {
        avformat_close_input(&fmt);
        return false;
    }
    m_fmt = fmt;
    m_videoStream = vs;
    m_basePts = -1;
    m_videoEof = false;
    m_pendingValid = false;
    if (!m_pkt) {
        m_pkt = av_packet_alloc();
    }
    return true;
#else
    Q_UNUSED(path)
    return false;
#endif
}

void SessionPlayer::closeVideo()
{
#ifdef HAVE_FFMPEG
    if (m_fmt) {
        avformat_close_input(&m_fmt);
        m_fmt = nullptr;
    }
    if (m_pkt) {
        av_packet_free(&m_pkt);
        m_pkt = nullptr;
    }
#endif
    m_videoStream = -1;
    m_basePts = -1;
    m_videoEof = false;
    m_pendingValid = false;
    m_decoder->close();
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
    }
}

bool SessionPlayer::openSession(const QString &name)
{
    close();
    if (name.isEmpty() || name.contains(QLatin1Char('/'))
            || name.contains(QLatin1Char('\\'))
            || name.contains(QStringLiteral(".."))) {
        setStatus(QStringLiteral("非法会话名"));
        return false;
    }
    if (!m_replay.open(name)) {
        setStatus(QStringLiteral("无法打开飞行数据：%1").arg(m_replay.statusText()));
        return false;
    }
    m_sessionName = name;
    m_durationUs = qint64(m_replay.durationMs()) * 1000;
    if (m_durationUs <= 0) {
        m_durationUs = 1;   // 单包记录：给一个非零时长，避免除零/立刻结束
    }

    const QString videoPath = findSessionVideo(
        sessionsRoot() + QLatin1Char('/') + name);
    m_hasVideo = openVideo(videoPath);

    // 视频与数据的起点补偿：视频要等首个关键帧才写盘，起点常晚于数据。
    // 用两边记录的墙钟起点求差，回放时把视频放回数据时间轴的正确位置。
    m_videoOffsetUs = 0;
    if (m_hasVideo) {
        const qint64 dataWall = readJsonWallStart(
            sessionsRoot() + QLatin1Char('/') + name
            + QStringLiteral("/session.json"));
        const qint64 videoWall = readJsonWallStart(
            videoPath + QStringLiteral(".meta"));
        if (dataWall > 0 && videoWall > 0) {
            m_videoOffsetUs = videoWall - dataWall;
        }
        if (qAbs(m_videoOffsetUs) > 10000) {
            qInfo() << "[SessionPlayer] video offset" << m_videoOffsetUs
                    << "us (data" << dataWall << "video" << videoWall << ")";
        }
    }

    m_open = true;
    m_positionUs = 0;
    // 定位到 0：数据从首包建起，视频解出首帧
    applyPosition(0, true);

    setStatus(m_hasVideo
                  ? QStringLiteral("已打开 %1（数据 + 视频）").arg(name)
                  : QStringLiteral("已打开 %1（仅数据，无视频）").arg(name));
    emit stateChanged();
    return true;
}

void SessionPlayer::close()
{
    m_tick.stop();
    m_playing = false;
    m_open = false;
    closeVideo();
    m_replay.close();
    if (m_vehicle) {
        delete m_vehicle;
        m_vehicle = nullptr;
    }
    m_sessionName.clear();
    m_statusText.clear();
    m_durationUs = 0;
    m_positionUs = 0;
    m_hasVideo = false;
    ++m_frameId;
    emit frameIdChanged();
    emit currentVehicleChanged();
    emit positionChanged();
    emit stateChanged();
}

void SessionPlayer::play()
{
    if (!m_open) return;
    if (m_positionUs >= m_durationUs) {
        applyPosition(0, true);   // 播完再点 = 从头
    }
    setPlaying(true);
}

void SessionPlayer::pause()
{
    setPlaying(false);
}

void SessionPlayer::togglePlayPause()
{
    if (m_playing) pause(); else play();
}

void SessionPlayer::seekMs(int ms)
{
    if (!m_open) return;
    const qint64 target = qBound<qint64>(0, qint64(ms) * 1000, m_durationUs);
    // 往回拖必须重建（raw 流无快照）；视频也要重新解码到目标时刻
    applyPosition(target, target < m_positionUs);
    setStatus(QStringLiteral("已跳转到 %1 s").arg(target / 1000000));
}

void SessionPlayer::applyPosition(qint64 posUs, bool forceRebuild)
{
    // 数据：advanceToUs 内部处理"首次/往回=重建，向前=补发"
    m_replay.advanceToUs(posUs);
    m_positionUs = posUs;

    if (m_hasVideo && forceRebuild) {
        // 视频不能精确 seek：重开文件后顺序解到目标时刻（有预算保护）
        const QString path = findSessionVideo(
            sessionsRoot() + QLatin1Char('/') + m_sessionName);
        closeVideo();
        if (!path.isEmpty() && openVideo(path)) {
            pumpVideoTo(posUs);
        }
    } else if (m_hasVideo) {
        pumpVideoTo(posUs);
    }

    emit positionChanged();
    emit currentVehicleChanged();
}

void SessionPlayer::pumpVideoTo(qint64 targetUs)
{
#ifdef HAVE_FFMPEG
    if (!m_fmt || m_videoStream < 0 || !m_pkt) return;
    const AVStream *vs = m_fmt->streams[m_videoStream];
    // 追帧化：一次 tick 内最多读若干包，防坏文件/大跨度卡死 UI
    int budget = 400;
    while (budget-- > 0) {
        if (!m_pendingValid) {
            if (m_videoEof) return;
            if (av_read_frame(m_fmt, m_pkt) < 0) {
                m_videoEof = true;
                return;
            }
            if (m_pkt->stream_index != m_videoStream) {
                av_packet_unref(m_pkt);
                continue;
            }
            m_pendingValid = true;
        }
        qint64 ptsUs = -1;
        if (m_pkt->pts != AV_NOPTS_VALUE) {
            if (m_basePts < 0) m_basePts = m_pkt->pts;
            const qint64 rel = m_pkt->pts - m_basePts;
            // 流内 PTS 只是视频自己的相对时间；加上墙钟起点补偿后，
            // 才是这一帧在数据时间轴上的位置（m_videoOffsetUs）。
            ptsUs = rel * 1000000LL * vs->time_base.num / vs->time_base.den
                    + m_videoOffsetUs;
        }
        // 还没到目标时刻：留着，下个节拍再判断（保证 25fps 不多解帧）
        if (ptsUs > targetUs && ptsUs >= 0) {
            return;
        }
        m_decoder->feed(QByteArray(reinterpret_cast<const char *>(m_pkt->data),
                                   m_pkt->size),
                        quint32(qMax<qint64>(0, ptsUs)));
        av_packet_unref(m_pkt);
        m_pendingValid = false;
    }
#else
    Q_UNUSED(targetUs)
#endif
}

void SessionPlayer::tick()
{
    if (!m_playing || !m_open) return;
    // 固定帧步进：每节拍前进 1000/fps 毫秒 × 倍速（默认 25 帧 → 40ms）
    const qint64 stepUs = qint64(1000000.0 / m_fps * m_speed);
    qint64 next = m_positionUs + qMax<qint64>(1, stepUs);
    if (next >= m_durationUs) {
        next = m_durationUs;
    }
    m_replay.advanceToUs(next);
    m_positionUs = next;
    if (m_hasVideo) {
        pumpVideoTo(next);
    }
    emit positionChanged();

    if (m_positionUs >= m_durationUs) {
        setPlaying(false);
        setStatus(QStringLiteral("播放结束"));
    }
}
