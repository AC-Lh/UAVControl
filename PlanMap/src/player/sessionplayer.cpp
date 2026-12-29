#include "sessionplayer.h"

#include "../core/apppaths.h"
#include "../core/vehiclestate.h"
#include "../video/avdecoder.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMap>
#include <QQuickImageProvider>
#include <QVariantMap>

#include <algorithm>
#include <cstring>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
}
#endif

namespace {

// 每次泵帧最多处理的包数（含非视频包）。单次调用保持在数毫秒级，
// 未追到目标时由 0ms 单发定时器分片续泵，避免一次 seek 卡死 UI。
constexpr int kPumpBatch = 60;
// 旧版裸流无 SEI 时间戳时的兜底帧间隔（50fps，接近 Pi 路 A 实际帧率）
constexpr qint64 kRawFallbackFrameUs = 20000;

// 读取 json 侧车里的 wallStartUs（session.json / video.ts.meta）
qint64 readJsonWallStart(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    return static_cast<qint64>(o.value(QStringLiteral("wallStartUs")).toDouble());
}

// 读取 sidecar 里的 wallEndUs（该分段封口时的墙钟；旧记录无 → 0）
qint64 readJsonWallEnd(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    return static_cast<qint64>(o.value(QStringLiteral("wallEndUs")).toDouble());
}

// 旧格式单文件 tlog 的首 8 字节就是墙钟锚点（小端 uint64 微秒）
qint64 readTlogWallStart(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QByteArray head = f.read(8);
    f.close();
    if (head.size() < 8) {
        return 0;
    }
    quint64 us = 0;
    for (int i = 0; i < 8; ++i) {
        us |= quint64(static_cast<unsigned char>(head.at(i))) << (8 * i);
    }
    return static_cast<qint64>(us);
}

// 从 Annex-B H.264 帧解析 Pi 注入的 SEI 采集时间戳（monotonic ns）。
// 与 SrtReceiver 中的 h264SeiStampNs 同一格式（PLMAP-H264-TS-01 + ASCII
// 纳秒）；独立播放器工程不链接 srtreceiver.cpp，这里保留一份供旧版裸流
// 回放重建时间轴，无则返回 0。
qint64 parseH264SeiStampNs(const unsigned char *data, int size)
{
    if (!data || size < 8) {
        return 0;
    }
    static const char kUuid[] = "PLMAP-H264-TS-01";
    const int uuidLen = int(sizeof(kUuid) - 1);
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
        if (nalType != 6) {
            i = end;
            continue;
        }
        int p = hdr + 1;
        while (p + 1 < end) {
            int payloadType = data[p++];
            while (payloadType == 0xFF && p < end) {
                payloadType += data[p++];
            }
            if (p >= end) {
                break;
            }
            int payloadSize = data[p++];
            while (payloadSize == 0xFF && p < end) {
                payloadSize += data[p++];
            }
            if (payloadSize <= 0 || p + payloadSize > end) {
                break;
            }
            if (payloadType == 5 && payloadSize > uuidLen
                    && std::memcmp(data + p, kUuid, size_t(uuidLen)) == 0) {
                qint64 v = 0;
                int n = 0;
                for (int k = p + uuidLen; k < p + payloadSize; ++k) {
                    const unsigned char c = data[k];
                    if (c < '0' || c > '9') {
                        break;
                    }
                    v = v * 10 + (c - '0');
                    ++n;
                }
                if (n > 0) {
                    return v;
                }
            }
            p += payloadSize;
        }
        i = end;
    }
    return 0;
}

// 判断文件是否确实是 MPEG-TS（188 字节同步字节 0x47）。旧版异常录像
// 实际是裸 Annex-B（0x00 00 00 01 开头），若先用 mpegts 解复用器探测会
// 触发 FFmpeg 反复猜包长、刷屏并做无谓的全文件探测，所以先看文件头。
bool fileLooksLikeMpegTs(const QString &path)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        return false;
    }
    const QByteArray head = f.read(189);
    f.close();
    if (head.size() < 188) {
        return false;
    }
    const auto b0 = static_cast<unsigned char>(head.at(0));
    const auto b188 = static_cast<unsigned char>(head.at(188));
    return b0 == 0x47 && (head.size() < 189 || b188 == 0x47);
}

// 会话内的视频文件：主段 video.ts + 断流重连产生的 video_2.ts、video_3.ts…
// 按序号升序返回（不能按字符串排序：video_10 会排在 video_2 前面）。
QStringList findSessionVideos(const QString &sessionDir)
{
    QStringList result;
    const QFileInfoList files = QDir(sessionDir).entryInfoList(QDir::Files);
    QString primary;
    QMap<int, QString> numbered;
    for (const QFileInfo &fi : files) {
        const QString name = fi.fileName();
        if (name == QLatin1String("video.ts")) {
            primary = fi.absoluteFilePath();
            continue;
        }
        if (!name.startsWith(QLatin1String("video_"))
                || !name.endsWith(QLatin1String(".ts"))) {
            continue;
        }
        bool ok = false;
        const int idx = name.mid(6, name.size() - 6 - 3).toInt(&ok);
        if (ok && idx > 1) {
            numbered.insert(idx, fi.absoluteFilePath());
        }
    }
    if (!primary.isEmpty()) {
        result << primary;
    }
    for (auto it = numbered.constBegin(); it != numbered.constEnd(); ++it) {
        result << it.value();
    }
    return result;
}

// 跨进程判断"会话是否仍在录制"（PlanMapPlayer 列表/打开保护）：
// 只认 FlightRecorder 写过的 session.json 且 wallEndUs 尚未封口（<=0），
// 并且数据/视频文件最近 10 秒内仍有修改——崩溃/强杀留下的未封口旧会话
// 不拦回放，真正正在写入的会话拒绝打开。
bool sessionLooksRecording(const QString &sessionDir)
{
    const QString sj = sessionDir + QStringLiteral("/session.json");
    if (!QFile::exists(sj)) {
        return false;
    }
    if (readJsonWallEnd(sj) > 0) {
        return false;
    }
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    qint64 newestMs = 0;
    const QFileInfoList files = QDir(sessionDir).entryInfoList(QDir::Files);
    for (const QFileInfo &fi : files) {
        const QString n = fi.fileName();
        if (n != QLatin1String("data.tlog")
                && !n.startsWith(QLatin1String("video"))) {
            continue;
        }
        newestMs = qMax(newestMs, fi.lastModified().toMSecsSinceEpoch());
    }
    return newestMs > 0 && nowMs - newestMs < 10000;
}

// 探测一段视频的时间长度（微秒）：只读容器时长，不解码。
// 用途 = 总时长收口（2026-12-21 用户要求"录了多久就显示多久"）：
// 停录后图传若仍连着，数据会一直记到断链，tlog 跨度远大于实际录制时长；
// 视频分段才是"实际录了多久"的事实源，所以用视频覆盖范围给总时长封口。
// 旧版裸 Annex-B 无容器时长，返回 0 时由调用方跳过该段（不影响其它段）。
qint64 probeMediaDurationUs(const QString &path)
{
#ifdef HAVE_FFMPEG
    AVFormatContext *fmt = nullptr;
    const AVInputFormat *tsFmt = av_find_input_format("mpegts");
    if (avformat_open_input(&fmt, path.toUtf8().constData(),
                            tsFmt, nullptr) < 0 || !fmt) {
        if (fmt) {
            avformat_close_input(&fmt);
        }
        return 0;
    }
    const qint64 us = avformat_find_stream_info(fmt, nullptr) < 0
            ? 0 : static_cast<qint64>(fmt->duration);
    avformat_close_input(&fmt);
    return us > 0 ? us : 0;
#else
    Q_UNUSED(path)
    return 0;
#endif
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
    // 数据注入复用地面站同一解算路径：回放报文进 VehicleState。
    // 但 tlog 是双向录制的（含地面站自己 sysid=255 的命令/心跳），必须
    // 先过滤：否则系统号会在 1/255 间跳、GCS 心跳会把飞行模式/解锁状态
    // 覆盖成 STABILIZE/未解锁（2026-12-16 实测真实会话 96s 跳变 197 次）。
    connect(&m_replay, &ReplayEngine::messageReplayed, this,
            [this](const mavlink_message_t &msg) {
        if (msg.sysid == 255) {
            return;   // 地面站下行/上行自身报文，不属于被回放飞机状态
        }
        if (msg.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
            mavlink_heartbeat_t hb{};
            mavlink_msg_heartbeat_decode(&msg, &hb);
            if (hb.type == MAV_TYPE_GCS
                    || hb.autopilot == MAV_AUTOPILOT_INVALID) {
                return;
            }
        }
        if (m_vehicleSysId == 0) {
            m_vehicleSysId = msg.sysid;
        } else if (msg.sysid != m_vehicleSysId) {
            return;   // 恒单机回放：锁定首个飞控 sysid，忽略其它来源
        }
        // 断档判定只认被接受的飞控报文：GCS(255) 报文即使持续出现
        // 也不能把飞控旧读数续命成“新鲜”（ReplayEngine 在发信号前已更新
        // lastEmittedTimestampUs，这里读到的是当前这条的报文时刻）。
        m_lastVehicleMsgUs = m_replay.lastEmittedTimestampUs();
        if (m_dataStale) {
            m_dataStale = false;
            emit dataStaleChanged();
        }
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
        m_vehicleSysId = 0;
        m_lastVehicleMsgUs = 0;
        emit currentVehicleChanged();
    });

    // 解码帧交接（写侧主线程，读侧 QML 渲染线程 → 锁内换帧）。
    // 追帧批量中只更新最新帧并合并成一次 frameIdChanged，避免一次 seek
    // 解码数百帧时逐帧触发 QML Image 重载。
    connect(m_decoder, &AvDecoder::videoFrame, this,
            [this](const QImage &image, quint32) {
        {
            QMutexLocker locker(&m_frameMutex);
            m_frame = image;
            m_frameReady = true;
        }
        m_decodeErrorStreak = 0;
        ++m_frameId;
        if (m_decodingBatch) {
            m_batchFrameDirty = true;
        } else {
            emit frameIdChanged();
        }
    });
    connect(m_decoder, &AvDecoder::decodeError, this,
            [this](const QString &message) {
        qWarning() << "[SessionPlayer] video decode error:" << message;
        ++m_decodeErrorStreak;
        // 连续解码失败达到阈值才提示，避免旧版裸流开头 P 帧的个别告警刷屏
        if (m_decodeErrorStreak == 10) {
            setStatus(QStringLiteral("视频解码异常：录像可能损坏，可尝试重新打开或导出排查"));
        }
    });

    m_tick.setInterval(int(1000.0 / m_fps));
    connect(&m_tick, &QTimer::timeout, this, [this]() { tick(); });

    // 追帧续泵：0ms 单发，把一次大跨度 seek 拆成多个事件循环可响应的片
    m_chaseTimer = new QTimer(this);
    m_chaseTimer->setSingleShot(true);
    m_chaseTimer->setInterval(0);
    connect(m_chaseTimer, &QTimer::timeout, this, [this]() {
        m_chaseTimer->stop();
        if (!m_open || !m_hasVideo || m_videoEof || !m_fmt) {
            return;
        }
        if (!pumpVideoTo(m_pumpTargetUs) && m_hasVideo && !m_videoEof) {
            m_chaseTimer->start();
        }
    });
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
    if (on) {
        // 以进入播放态的真实时间起步，后续 tick 用真实经过时间推进
        m_tickClock.restart();
        m_lastTickNs = 0;
        m_tick.start();
    } else {
        m_tick.stop();
    }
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

        const QStringList videos = findSessionVideos(base);
        const bool hasVideo = !videos.isEmpty();
        qint64 total = QFileInfo(tlog).size();
        for (const QString &v : videos) {
            total += QFileInfo(v).size();
        }

        // session.json 提供起止墙钟；缺失时用 tlog 首字节兜底
        qint64 wallStart = 0, wallEnd = 0;
        QFile sf(base + QStringLiteral("/session.json"));
        if (sf.open(QIODevice::ReadOnly)) {
            const QJsonObject o = QJsonDocument::fromJson(sf.readAll()).object();
            wallStart = qint64(o.value(QStringLiteral("wallStartUs")).toDouble());
            wallEnd = qint64(o.value(QStringLiteral("wallEndUs")).toDouble());
        }
        if (wallStart <= 0) {
            wallStart = readTlogWallStart(tlog);
        }
        const QDateTime tlogMod = QFileInfo(tlog).lastModified();

        QVariantMap m;
        m.insert(QStringLiteral("name"), si.fileName());
        m.insert(QStringLiteral("hasVideo"), hasVideo);
        m.insert(QStringLiteral("sizeText"),
                 total >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(total / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(total / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 tlogMod.toString(QStringLiteral("MM-dd hh:mm")));
        m.insert(QStringLiteral("modifiedMs"),
                 QVariant::fromValue(tlogMod.toMSecsSinceEpoch()));
        m.insert(QStringLiteral("wallStartUs"), QVariant::fromValue(wallStart));
        m.insert(QStringLiteral("wallEndUs"), QVariant::fromValue(wallEnd));
        m.insert(QStringLiteral("recording"), sessionLooksRecording(base));
        list.append(m);
    }

    // 旧格式单文件 tlog 兼容（升级前录的，独立播放器同样需要可见）
    const QFileInfoList legacy = dir.entryInfoList(
        QStringList() << QStringLiteral("*.tlog"), QDir::Files, QDir::Time);
    for (const QFileInfo &fi : legacy) {
        const qint64 wallStart = readTlogWallStart(fi.absoluteFilePath());
        const qint64 wallEnd = readJsonWallStart(
            fi.absoluteFilePath() + QStringLiteral(".meta"));
        QVariantMap m;
        m.insert(QStringLiteral("name"), fi.fileName());
        m.insert(QStringLiteral("hasVideo"), false);
        m.insert(QStringLiteral("sizeText"),
                 fi.size() >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(fi.size() / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(fi.size() / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 fi.lastModified().toString(QStringLiteral("MM-dd hh:mm")));
        m.insert(QStringLiteral("modifiedMs"),
                 QVariant::fromValue(fi.lastModified().toMSecsSinceEpoch()));
        m.insert(QStringLiteral("wallStartUs"), QVariant::fromValue(wallStart));
        m.insert(QStringLiteral("wallEndUs"), QVariant::fromValue(wallEnd));
        m.insert(QStringLiteral("recording"), false);
        list.append(m);
    }
    // 会话目录与旧 tlog 按修改时间全局归并（不能把旧格式统一排在末尾）
    std::sort(list.begin(), list.end(),
              [](const QVariant &a, const QVariant &b) {
        return a.toMap().value(QStringLiteral("modifiedMs")).toLongLong()
             > b.toMap().value(QStringLiteral("modifiedMs")).toLongLong();
    });
    return list;
}

qint64 SessionPlayer::segmentBaseOffsetUs(int index) const
{
    if (index < 0 || index >= m_videoPaths.size()) {
        return 0;
    }
    const qint64 videoWall = readJsonWallStart(m_videoPaths.at(index)
                                               + QStringLiteral(".meta"));
    if (videoWall > 0) {
        qint64 dataWall = m_dataFirstUs;
        if (dataWall <= 0 && !m_sessionName.isEmpty()) {
            dataWall = readJsonWallStart(
                sessionsRoot() + QLatin1Char('/') + m_sessionName
                + QStringLiteral("/session.json"));
        }
        if (dataWall > 0) {
            return videoWall - dataWall;
        }
    }
    if (index == 0) {
        return 0;
    }
    // 后续分段无 meta 时退化为接续上一段已解出的最新时刻
    return m_lastVideoPosUs;
}

void SessionPlayer::releaseVideoFormat()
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
    m_pendingPtsUs = -1;
    m_videoEof = false;
    m_videoEnded = false;
    m_pendingValid = false;
    m_decodeErrorStreak = 0;
    if (m_decoder) {
        m_decoder->close();
    }
}

void SessionPlayer::closeVideo()
{
    if (m_chaseTimer) {
        m_chaseTimer->stop();
    }
    releaseVideoFormat();
    m_videoIndex = -1;
    m_videoEof = false;
    m_rawVideo = false;
    m_hasVideo = false;
    m_decodingBatch = false;
    m_batchFrameDirty = false;
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
        m_frameReady = false;
    }
    ++m_frameId;
    emit frameIdChanged();
}

bool SessionPlayer::openVideoSegment(int index, bool resetRawOrigin,
                                     qint64 seekTargetUs)
{
    if (index < 0 || index >= m_videoPaths.size()) {
        return false;
    }
    releaseVideoFormat();
    const QString path = m_videoPaths.at(index);
    // 分段起点优先用 openSession 预算好的数组（缺 .meta 的续段按上一段末
    // 衔接），数组缺失/未就绪时退回逐次读 meta。
    qint64 base = segmentBaseOffsetUs(index);
    if (index >= 0 && index < m_videoSegStartUs.size()) {
        base = m_videoSegStartUs.at(index);
    }
#ifdef HAVE_FFMPEG
    if (!QFile::exists(path)) {
        return false;
    }
    AVFormatContext *fmt = nullptr;
    bool opened = false;
    bool raw = false;
    int vs = -1;

    // 1) 标准路径：MPEG-TS（新录制格式）
    auto tryOpenTs = [&]() -> bool {
        if (fmt) {
            avformat_close_input(&fmt);
            fmt = nullptr;
        }
        const AVInputFormat *tsFmt = av_find_input_format("mpegts");
        if (avformat_open_input(&fmt, path.toUtf8().constData(),
                                tsFmt, nullptr) < 0 || !fmt) {
            fmt = nullptr;
            return false;
        }
        if (avformat_find_stream_info(fmt, nullptr) < 0) {
            avformat_close_input(&fmt);
            return false;
        }
        const int cand = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO,
                                             -1, -1, nullptr, 0);
        if (cand < 0) {
            avformat_close_input(&fmt);
            return false;
        }
        const AVCodecID cid = fmt->streams[cand]->codecpar->codec_id;
        // H264/H265 之外，SRT MJPEG 录像（VideoController::onFrame 重封装 TS）
        // 也必须可放——与录制侧口径一致（2026-12-28）
        if (cid != AV_CODEC_ID_H264 && cid != AV_CODEC_ID_H265
                && cid != AV_CODEC_ID_MJPEG) {
            avformat_close_input(&fmt);
            return false;
        }
        vs = cand;
        raw = false;
        return true;
    };

    // 2) 兼容旧版异常录像：实为裸 Annex-B H.264（无容器 PTS），
    //    用 raw h264 demuxer 打开，时间戳从每帧 SEI 的 Pi 采集时刻解析。
    auto tryOpenRaw = [&]() -> bool {
        if (fmt) {
            avformat_close_input(&fmt);
            fmt = nullptr;
        }
        const AVInputFormat *rawFmt = av_find_input_format("h264");
        if (!rawFmt) {
            return false;
        }
        if (avformat_open_input(&fmt, path.toUtf8().constData(),
                                rawFmt, nullptr) < 0 || !fmt) {
            fmt = nullptr;
            return false;
        }
        if (avformat_find_stream_info(fmt, nullptr) < 0) {
            avformat_close_input(&fmt);
            return false;
        }
        const int cand = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO,
                                             -1, -1, nullptr, 0);
        if (cand < 0
                || fmt->streams[cand]->codecpar->codec_id != AV_CODEC_ID_H264) {
            avformat_close_input(&fmt);
            return false;
        }
        vs = cand;
        raw = true;
        return true;
    };

    // 按文件头特征决定首选解复用器，失败再尝试另一种（兼容截断文件）
    if (fileLooksLikeMpegTs(path)) {
        opened = tryOpenTs() || tryOpenRaw();
    } else {
        opened = tryOpenRaw() || tryOpenTs();
    }
    if (!opened) {
        return false;
    }

    const AVCodecID cid = fmt->streams[vs]->codecpar->codec_id;
    const AvDecoder::Codec codec = (cid == AV_CODEC_ID_H265)
            ? AvDecoder::H265
            : (cid == AV_CODEC_ID_MJPEG ? AvDecoder::MJPEG : AvDecoder::H264);
    QString error;
    if (!m_decoder->open(codec, QByteArray(), &error)) {
        avformat_close_input(&fmt);
        return false;
    }
    m_fmt = fmt;
    m_videoStream = vs;
    m_basePts = -1;
    m_pendingPtsUs = -1;
    m_videoEof = false;
    m_pendingValid = false;
    m_rawVideo = raw;
    if (!m_pkt) {
        m_pkt = av_packet_alloc();
    }
    if (raw) {
        if (resetRawOrigin || m_rawOriginStampNs < 0) {
            m_rawOriginStampNs = -1;
            m_rawBaseUs = base;
        }
        // 裸流各分段的 SEI 来自同一 Pi 单调钟：共用全局原点，避免分段漂移
        m_segmentBaseUs = m_rawBaseUs;
    } else {
        m_segmentBaseUs = base;
        // 关键帧定位（2026-12-28）：跳到目标分段内部时，先读首包拿到该段
        // PTS 原点，再用 av_seek_frame 退到目标前最近关键帧起解，避免从
        // 分段落头逐帧解码整段（长录像一次 seek 可省数万帧）。裸流无容器
        // PTS，仍走原顺序读路径。
        if (seekTargetUs >= 0 && seekTargetUs > m_segmentBaseUs
                && m_fmt && m_videoStream >= 0 && m_pkt) {
            qint64 firstPts = AV_NOPTS_VALUE;
            bool havePkt = false;
            while (av_read_frame(m_fmt, m_pkt) >= 0) {
                if (m_pkt->stream_index != m_videoStream) {
                    av_packet_unref(m_pkt);
                    continue;
                }
                havePkt = true;
                if (m_pkt->pts != AV_NOPTS_VALUE) {
                    firstPts = m_pkt->pts;
                }
                break;
            }
            if (firstPts != AV_NOPTS_VALUE) {
                av_packet_unref(m_pkt);
                const AVStream *vs = m_fmt->streams[m_videoStream];
                const qint64 den = qint64(vs->time_base.den);
                const qint64 num = qint64(vs->time_base.num);
                bool seeked = false;
                if (den > 0 && num > 0) {
                    const qint64 relUs = seekTargetUs - m_segmentBaseUs;
                    const qint64 seekPts = firstPts
                        + relUs * den / (num * 1000000LL);
                    if (av_seek_frame(m_fmt, m_videoStream, seekPts,
                                      AVSEEK_FLAG_BACKWARD) >= 0) {
                        // 归零基准保持为分段首包 PTS（与 seek 前一致）
                        m_basePts = firstPts;
                        m_pendingPtsUs = -1;
                        m_pendingValid = false;
                        m_videoEof = false;
                        seeked = true;
                    }
                }
                if (!seeked) {
                    // 无索引/seek 失败：回到分段开头顺序解（正确性优先）
                    releaseVideoFormat();
                    return openVideoSegment(index, resetRawOrigin, -1);
                }
            } else if (havePkt) {
                // 首包无 PTS：原样留作待处理包，从分段开头正常解
                m_pendingValid = true;
                m_pendingPtsUs = -1;
            }
        }
    }
    m_videoIndex = index;
    return true;
#else
    Q_UNUSED(base)
    Q_UNUSED(resetRawOrigin)
    Q_UNUSED(seekTargetUs)
    return false;
#endif
}

bool SessionPlayer::openNextVideoSegment()
{
    for (int next = m_videoIndex + 1; next < m_videoPaths.size(); ++next) {
        if (openVideoSegment(next, false)) {
            m_videoEof = false;
            return true;
        }
    }
    return false;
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
    const QString sessionDir = sessionsRoot() + QLatin1Char('/') + name;
    // 录制中会话允许打开（同进程"回放本次"在着陆后仍可看当前已落盘内容；
    // 列表/独立播放器侧用 listSessions 的 recording 标记自行禁用入口）。
    if (!m_replay.open(name)) {
        setStatus(QStringLiteral("无法打开飞行数据：%1").arg(m_replay.statusText()));
        return false;
    }
    m_sessionName = name;
    m_durationUs = qint64(m_replay.durationMs()) * 1000;
    if (m_durationUs <= 0) {
        m_durationUs = 1;   // 单包记录：给一个非零时长，避免除零/立刻结束
    }

    // 数据时间轴零点 = 首条报文时间（ReplayEngine 内部已归一到该点）；
    // 视频偏移补偿也必须用同一基准，不能用 session.json 的起录墙钟。
    m_dataFirstUs = m_replay.firstTimestampUs();
    if (m_dataFirstUs <= 0) {
        m_dataFirstUs = readJsonWallStart(
            sessionsRoot() + QLatin1Char('/') + name
            + QStringLiteral("/session.json"));
    }

    m_videoPaths = findSessionVideos(sessionDir);
    m_videoFilesPresent = !m_videoPaths.isEmpty();

    // 各分段起止预算（2026-12-28）：只服务"选目标所在分段做关键帧定位"
    // 与"视频尚未开始"提示；不再用视频末尾截断数据回放总时长——视频因
    // 断流/超时早于遥测结束时只影响画面，数据尾段仍必须可回放。
    // 每段起点 = 该段 .meta 墙钟 - 数据首包墙钟（与播放同一基准）；
    // 无 .meta 的续段接在上一段结束处，避免各段都被当成 0 起点。
    // 段长优先取容器时长（TS）；旧版裸 Annex-B 退回 sidecar 录制窗口。
    m_videoSegStartUs.clear();
    m_videoSegEndUs.clear();
    m_videoStartUs = 0;
    if (m_videoFilesPresent) {
        qint64 runningEndUs = 0;
        for (int i = 0; i < m_videoPaths.size(); ++i) {
            const QString path = m_videoPaths.at(i);
            qint64 startUs = segmentBaseOffsetUs(i);
            if (i > 0 && startUs <= 0) {
                startUs = runningEndUs;
            }
            qint64 segUs = 0;
            if (fileLooksLikeMpegTs(path)) {
                segUs = probeMediaDurationUs(path);
            }
            if (segUs <= 0) {
                const QString meta = path + QStringLiteral(".meta");
                const qint64 metaStart = readJsonWallStart(meta);
                const qint64 metaEnd = readJsonWallEnd(meta);
                if (metaStart > 0 && metaEnd > metaStart) {
                    segUs = metaEnd - metaStart;
                }
            }
            // 无法解析（截断/无侧车）的段仍占位（下标与 m_videoPaths 对齐），
            // 只是未知时长，选段时不会命中它。
            const qint64 endUs = segUs > 0 ? startUs + segUs : startUs;
            m_videoSegStartUs.append(startUs);
            m_videoSegEndUs.append(endUs);
            runningEndUs = qMax(runningEndUs, endUs);
            if (i == 0) {
                m_videoStartUs = qMax<qint64>(0, startUs);
            }
        }
    }

    m_hasVideo = false;
    m_dataStale = false;
    m_lastVehicleMsgUs = 0;
    m_videoEnded = false;
    m_open = true;
    m_positionUs = 0;
    m_lastTickNs = 0;

    // 定位到 0：数据从首包建起，视频按需打开（视频起点晚于 0 时由 QML
    // 依据 videoStartMs 显示"视频尚未开始"，不假装有画面）
    applyPosition(0);

    if (m_hasVideo) {
        setStatus(QStringLiteral("已打开 %1（数据 + 视频）").arg(name));
    } else if (m_videoFilesPresent) {
        setStatus(QStringLiteral("已打开 %1（视频文件无法解析，仅回放数据）").arg(name));
    } else {
        setStatus(QStringLiteral("已打开 %1（仅数据，无视频）").arg(name));
    }
    emit stateChanged();
    return true;
}

void SessionPlayer::close()
{
    m_tick.stop();
    m_playing = false;
    m_open = false;
    m_tickClock.invalidate();
    m_lastTickNs = 0;
    if (m_chaseTimer) {
        m_chaseTimer->stop();
    }
    closeVideo();
    m_videoPaths.clear();
    m_videoFilesPresent = false;
    m_videoSegStartUs.clear();
    m_videoSegEndUs.clear();
    m_videoStartUs = 0;
    m_videoIndex = -1;
    m_rawVideo = false;
    m_rawOriginStampNs = -1;
    m_rawBaseUs = 0;
    m_rawFrameIndex = 0;
    m_lastVideoPosUs = 0;
    m_dataFirstUs = 0;
    m_segmentBaseUs = 0;
    m_replay.close();
    if (m_vehicle) {
        delete m_vehicle;
        m_vehicle = nullptr;
    }
    m_vehicleSysId = 0;
    m_sessionName.clear();
    m_statusText.clear();
    m_durationUs = 0;
    m_positionUs = 0;
    m_lastVehicleMsgUs = 0;
    if (m_dataStale) {
        m_dataStale = false;
        emit dataStaleChanged();
    }
    m_videoEnded = false;
    emit currentVehicleChanged();
    emit positionChanged();
    emit stateChanged();
}

void SessionPlayer::play()
{
    if (!m_open) return;
    if (m_positionUs >= m_durationUs) {
        applyPosition(0);   // 播完再点 = 从头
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
    // 先更新提示：若视频重建失败，applyPosition 会以错误文案覆盖它
    setStatus(QStringLiteral("已跳转到 %1 s").arg(target / 1000000));
    // 任意跳转都重建视频：TS 按目标分段经关键帧定位（不会从第一段开头
    // 全量解码），裸流仍顺序读完；数据侧 advanceToUs 自行判往回重建。
    applyPosition(target);
    if (m_playing) {
        m_tickClock.restart();
        m_lastTickNs = 0;
    }
}

void SessionPlayer::restartVideoAt(qint64 targetUs)
{
    const bool hadEnded = m_videoEnded;
    const bool hadVideo = m_hasVideo;
    if (m_chaseTimer) {
        m_chaseTimer->stop();
    }
    releaseVideoFormat();
    m_videoIndex = -1;
    m_rawVideo = false;
    m_rawOriginStampNs = -1;
    m_rawBaseUs = 0;
    m_rawFrameIndex = 0;
    m_lastVideoPosUs = 0;
    m_videoEof = false;
    m_videoEnded = false;
    m_hasVideo = false;

    // 清空旧帧并推进 id：QML Image 会重取（空图），避免旧画面在
    // 跳转追帧期间滞留造成"进度已跳、画面还是旧的"。
    {
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
        m_frameReady = false;
    }
    ++m_frameId;
    emit frameIdChanged();

    // 选包含目标时刻的分段（有预算起止时）；无时长信息时从第 0 段起。
    int startIndex = 0;
    for (int i = 0; i < m_videoPaths.size() && i < m_videoSegEndUs.size(); ++i) {
        if (m_videoSegEndUs.at(i) > targetUs) {
            startIndex = i;
            break;
        }
    }
    if (startIndex >= m_videoPaths.size()) {
        startIndex = qMax(0, m_videoPaths.size() - 1);
    }

    bool opened = false;
    for (int i = startIndex; i < m_videoPaths.size() && !opened; ++i) {
        opened = openVideoSegment(i, i == 0, targetUs);
    }
    // 目标段不可解析时向前回退（至少保证有可播视频，而不是整段放弃）
    for (int i = 0; i < startIndex && !opened; ++i) {
        opened = openVideoSegment(i, i == 0, targetUs);
    }
    if (!opened) {
        m_videoFilesPresent = !m_videoPaths.isEmpty();
        setStatus(QStringLiteral("视频文件无法解析或已不存在，仅回放数据"));
        return;
    }
    m_hasVideo = true;
    m_videoEof = false;
    requestVideoPump(targetUs);
    if (hadEnded || hadVideo != m_hasVideo) {
        emit stateChanged();
    }
}

void SessionPlayer::requestVideoPump(qint64 targetUs)
{
    m_pumpTargetUs = targetUs;
    if (!m_hasVideo || !m_fmt) {
        return;
    }
    if (m_chaseTimer) {
        m_chaseTimer->stop();
    }
    if (!pumpVideoTo(targetUs) && m_hasVideo && !m_videoEof && m_chaseTimer) {
        m_chaseTimer->start();
    }
}

void SessionPlayer::updateDataStale(qint64 posUs)
{
    const bool stale = m_vehicle != nullptr && m_replay.packetCount() > 0
            && (posUs - m_lastVehicleMsgUs) > 1000000;
    if (m_dataStale != stale) {
        m_dataStale = stale;
        emit dataStaleChanged();
    }
}

void SessionPlayer::applyPosition(qint64 posUs)
{
    // 数据：advanceToUs 内部处理"首次/往回=重建，向前=补发"
    m_replay.advanceToUs(posUs);
    m_positionUs = posUs;
    updateDataStale(posUs);

    // 视频：按目标分段重建（TS 关键帧定位），不沿用旧解码位置顺序追
    if (!m_videoPaths.isEmpty()) {
        restartVideoAt(posUs);
    }

    emit positionChanged();
    emit currentVehicleChanged();
}

bool SessionPlayer::pumpVideoTo(qint64 targetUs)
{
#ifdef HAVE_FFMPEG
    if (!m_fmt || m_videoStream < 0 || !m_pkt) {
        return true;
    }
    int budget = kPumpBatch;
    m_decodingBatch = true;
    m_batchFrameDirty = false;
    bool caughtUp = false;
    while (budget-- > 0) {
        if (!m_pendingValid) {
            if (m_videoEof) {
                caughtUp = true;
                break;
            }
            if (av_read_frame(m_fmt, m_pkt) < 0) {
                av_packet_unref(m_pkt);
                m_pendingValid = false;
                // 当前分段读完 → 切下一段（断流重连产生的 video_N.ts）
                if (openNextVideoSegment()) {
                    continue;
                }
                m_videoEof = true;
                if (!m_videoEnded) {
                    m_videoEnded = true;
                    emit stateChanged();
                }
                caughtUp = true;
                break;
            }
            if (m_pkt->stream_index != m_videoStream) {
                av_packet_unref(m_pkt);
                continue;
            }
            m_pendingValid = true;
            if (m_rawVideo) {
                qint64 stampNs = 0;
                if (m_fmt->streams[m_videoStream]->codecpar->codec_id
                        == AV_CODEC_ID_H264) {
                    stampNs = parseH264SeiStampNs(m_pkt->data, m_pkt->size);
                }
                if (stampNs > 0) {
                    if (m_rawOriginStampNs < 0) {
                        m_rawOriginStampNs = stampNs;
                    }
                    m_pendingPtsUs = (stampNs - m_rawOriginStampNs) / 1000
                                     + m_segmentBaseUs;
                } else {
                    m_pendingPtsUs = m_rawFrameIndex * kRawFallbackFrameUs
                                     + m_segmentBaseUs;
                }
            } else if (m_pkt->pts != AV_NOPTS_VALUE) {
                if (m_basePts < 0) {
                    m_basePts = m_pkt->pts;
                }
                const AVStream *vs = m_fmt->streams[m_videoStream];
                const qint64 rel = m_pkt->pts - m_basePts;
                m_pendingPtsUs = rel * 1000000LL * vs->time_base.num
                                 / vs->time_base.den + m_segmentBaseUs;
            } else {
                m_pendingPtsUs = -1;
            }
        }
        // 还没到目标时刻：留着，下个节拍/下个追帧片再判断
        if (m_pendingPtsUs > targetUs && m_pendingPtsUs >= 0) {
            caughtUp = true;
            break;
        }
        if (m_pendingPtsUs > m_lastVideoPosUs) {
            m_lastVideoPosUs = m_pendingPtsUs;
        }
        m_decoder->feed(
            QByteArray(reinterpret_cast<const char *>(m_pkt->data),
                       m_pkt->size),
            quint32(qMax<qint64>(0, m_pendingPtsUs)));
        av_packet_unref(m_pkt);
        m_pendingValid = false;
        ++m_rawFrameIndex;
    }
    if (m_batchFrameDirty) {
        emit frameIdChanged();
    }
    m_batchFrameDirty = false;
    m_decodingBatch = false;
    return caughtUp;
#else
    Q_UNUSED(targetUs)
    return true;
#endif
}

void SessionPlayer::tick()
{
    if (!m_playing || !m_open) {
        return;
    }
    // 真实经过时间推进（按墙钟速度运行，不被 QTimer 抖动/阻塞永久拖慢）；
    // 单拍上限 500ms，避免长卡顿后大跳。
    const qint64 nowNs = m_tickClock.nsecsElapsed();
    const qint64 dtNs = qMax<qint64>(0, nowNs - m_lastTickNs);
    m_lastTickNs = nowNs;
    const qint64 dtUs = qBound<qint64>(1000, dtNs / 1000, 500000);
    const qint64 next = qMin<qint64>(
        m_durationUs, m_positionUs + qMax<qint64>(1, qint64(dtUs * m_speed)));
    m_replay.advanceToUs(next);
    m_positionUs = next;
    updateDataStale(next);
    if (m_hasVideo) {
        requestVideoPump(next);
    }
    emit positionChanged();

    if (m_positionUs >= m_durationUs) {
        setPlaying(false);
        setStatus(QStringLiteral("播放结束"));
    }
}
