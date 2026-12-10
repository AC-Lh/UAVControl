#include "videorecorder.h"

#include <cstring>

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QVariantMap>

#include "../core/apppaths.h"

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
}
#endif

namespace {

// 录像根目录：放"视频"库下而非 AppData——录像与任务文件同理，是要给
// 人看、拷贝、交给别人的产物（MissionFile::missionsRoot 同一取舍）。
QString recordingsDir()
{
    return AppPaths::recordingsDir();
}

// 文件名白名单过滤（同 MissionFile::sanitize 的防穿越意图，录像名
// 由本类生成，这里主要防列表删除入口被传入路径分隔符）
bool safeRecordingName(const QString &name)
{
    if (name.isEmpty() || name.contains(QLatin1Char('/'))
            || name.contains(QLatin1Char('\\'))
            || name.contains(QStringLiteral(".."))) {
        return false;
    }
    for (const QChar &c : name) {
        const char16_t u = c.unicode();
        const bool ok = (u >= 'a' && u <= 'z') || (u >= 'A' && u <= 'Z')
                        || (u >= '0' && u <= '9')
                        || u == '_' || u == '-' || u == '.';
        if (!ok) return false;
    }
    return true;
}

// UX-ER-07：删除回收站（与录像同目录下的 .trash，listRecordings 的
// *.ts 顶层枚举天然看不到它）。7 天保留期，惰性清理——不另起定时器。
QString trashDir()
{
    return recordingsDir() + QStringLiteral("/.trash");
}

constexpr qint64 kTrashRetentionMs = 7LL * 24 * 60 * 60 * 1000;

void pruneTrash()
{
    QDir dir(trashDir());
    if (!dir.exists()) return;
    const QDateTime cutoff = QDateTime::currentDateTime().addMSecs(-kTrashRetentionMs);
    const QFileInfoList files = dir.entryInfoList(QDir::Files);
    for (const QFileInfo &fi : files) {
        if (fi.lastModified() < cutoff)
            QFile::remove(fi.absoluteFilePath());
    }
}

} // namespace

VideoRecorder::VideoRecorder(QObject *parent)
    : QObject(parent)
{
}

VideoRecorder::~VideoRecorder()
{
    stop();
}

int VideoRecorder::elapsedSec() const
{
    return m_elapsedValid ? int(m_elapsed.elapsed() / 1000) : 0;
}

void VideoRecorder::setStatus(const QString &text)
{
    m_statusText = text;
    emit stateChanged();
}

QString VideoRecorder::recordingsRoot() const
{
    return recordingsDir();
}

void VideoRecorder::setBudgetMb(int mb)
{
    // 64 MB 下限：低于一次性录制时长的预算会导致刚录就删；
    // 32 GB 上限：再大就不是"预算"而是等同永不清理。
    const int clamped = qBound(64, mb, 32768);
    if (clamped == m_budgetMb) {
        return;
    }
    m_budgetMb = clamped;
    emit budgetChanged();
}

bool VideoRecorder::start()
{
    if (m_recording) {
        return true;   // 幂等
    }
#ifdef HAVE_FFMPEG
    // 长航时录制不能把现场磁盘吃满：每次起录先按预算（设置页可配，
    // 默认 2GB）清理最旧录像。清理动作在状态行可见（删了几个文件），
    // 不是静默删除。
    const qint64 budget = static_cast<qint64>(m_budgetMb) * 1024 * 1024;
    const int pruned = pruneRecordings(budget);
    const QString stamp = QDateTime::currentDateTime()
                              .toString(QStringLiteral("yyyyMMdd_hhmmss"));
    const QString base = recordingsDir()
        + QStringLiteral("/rec_%1").arg(stamp);
    m_filePath = base + QStringLiteral(".ts");
    // 同秒内 stop→start 会生成相同文件名：追加序号避免 truncate 覆盖上一段
    // 录像（行业惯例：保留既有产物，新段另起名，不静默覆盖用户数据）。
    for (int suffix = 1; QFile::exists(m_filePath); ++suffix) {
        m_filePath = base + QStringLiteral("_%1.ts").arg(suffix);
    }
    m_recording = true;
    m_directMode = false;   // 模式由首帧入口决定（onTsPacket/onFrame）
    m_waitingKey = false;
    m_baseTimestamp = -1;
    m_bytesWritten = 0;
    m_elapsedValid = true;
    m_elapsed.restart();
    setStatus(pruned > 0
                  ? QStringLiteral("等待视频数据（已清理 %1 个旧录像）").arg(pruned)
                  : QStringLiteral("等待视频数据"));
    return true;
#else
    setStatus(QStringLiteral("解码库未启用，无法录制"));
    return false;
#endif
}

void VideoRecorder::stop()
{
    if (!m_recording) {
        return;
    }
    m_recording = false;
    m_waitingKey = false;
#ifdef HAVE_FFMPEG
    if (m_fmt) {
        av_write_frame(m_fmt, nullptr);   // 冲刷包队列
        av_write_trailer(m_fmt);
        if (m_fmt->pb) avio_closep(&m_fmt->pb);
        avformat_free_context(m_fmt);
        m_fmt = nullptr;
    }
#endif
    if (m_directFile.isOpen()) {
        m_directFile.close();
    }
    const bool wroteData = m_bytesWritten > 0;
    if (!m_pendingFailure.isEmpty()) {
        // 失败收口：保留错误文案，禁止被"已录制 N 秒"覆盖成成功假象
        setStatus(m_pendingFailure);
        m_pendingFailure.clear();
    } else if (!wroteData) {
        // 未等到任何数据（没等到关键帧就停/流没出图）——不落空文件
        QFile::remove(m_filePath);
        m_filePath.clear();
        setStatus(QStringLiteral("已停止（未录制到数据）"));
    } else {
        setStatus(QStringLiteral("已录制 %1 秒 → %2")
                      .arg(elapsedSec()).arg(QFileInfo(m_filePath).fileName()));
    }
    m_elapsedValid = false;
    m_bytesWritten = 0;
    emit stateChanged();
}

void VideoRecorder::onTsPacket(const QByteArray &packet)
{
    if (!m_recording) {
        return;
    }
    if (!m_directFile.isOpen()) {
        // SRT 首包到达：从 mux 模式切直写模式
        m_directFile.setFileName(m_filePath);
        if (!m_directFile.open(QIODevice::WriteOnly)) {
            m_pendingFailure = QStringLiteral("无法创建录像文件：%1")
                                   .arg(m_directFile.errorString());
            stop();
            return;
        }
        m_directMode = true;
        m_waitingKey = false;
        setStatus(QStringLiteral("录制中"));
        emit stateChanged();
    }
    const qint64 written = m_directFile.write(packet);
    if (written != packet.size()) {
        // 磁盘满/权限丢失：必须显式收口，否则界面仍显示"录制中"而数据已丢
        m_pendingFailure = QStringLiteral("录像写入失败：%1")
                               .arg(m_directFile.errorString());
        stop();
        return;
    }
    m_bytesWritten += packet.size();
}

int VideoRecorder::pruneRecordings(qint64 maxBytes)
{
    if (maxBytes <= 0) {
        return 0;
    }
    QDir dir(recordingsDir());
    // QDir::Time 默认新→旧；Reversed 得到旧→新，从最旧开始删
    const QFileInfoList files = dir.entryInfoList(
        QStringList() << QStringLiteral("*.ts"),
        QDir::Files, QDir::Time | QDir::Reversed);
    qint64 total = 0;
    for (const QFileInfo &fi : files) {
        total += fi.size();
    }
    int removed = 0;
    for (const QFileInfo &fi : files) {
        if (total <= maxBytes) {
            break;
        }
        if (fi.fileName() == QFileInfo(m_filePath).fileName()) {
            continue;   // 不删正在录制的文件（start 前调用时通常不存在）
        }
        const qint64 size = fi.size();
        if (QFile::remove(fi.absoluteFilePath())) {
            total -= size;
            ++removed;
            qInfo() << "[Recorder] pruned old recording:" << fi.fileName()
                    << size << "bytes";
        }
    }
    if (removed > 0) {
        emit stateChanged();
    }
    return removed;
}

// Annex-B 关键帧检测：扫描起始码后的 NAL 头字节。
// H264：NAL type = 低 5 位，5 = IDR；
// H265：NAL type = (首字节 >> 1) & 0x3F，19/20 = IDR（IRAP）。
bool VideoRecorder::annexbHasKeyFrame(const QByteArray &data, bool h265)
{
    const int n = data.size();
    for (int i = 0; i + 3 < n; ++i) {
        if (quint8(data[i]) != 0x00 || quint8(data[i + 1]) != 0x00)
            continue;
        int nalStart = -1;
        if (quint8(data[i + 2]) == 0x01) {
            nalStart = i + 3;
        } else if (i + 4 < n && quint8(data[i + 2]) == 0x00
                   && quint8(data[i + 3]) == 0x01) {
            nalStart = i + 4;
        }
        if (nalStart >= n) continue;
        const int type = h265
            ? int((quint8(data[nalStart]) >> 1) & 0x3F)
            : int(quint8(data[nalStart]) & 0x1F);
        if (h265 ? (type == 19 || type == 20) : (type == 5)) {
            return true;
        }
    }
    return false;
}

void VideoRecorder::onFrame(StreamCodec codec, const QByteArray &annexb,
                            qint64 timestamp)
{
    if (!m_recording) {
        return;
    }
#ifdef HAVE_FFMPEG
    const bool h265 = (codec == CodecH265);
    // 等关键帧：H264/H265 从 IDR 起录（P 帧开头解不出来）；其他编码
    // （测试用 mpeg4 等，无 Annex-B NAL 语义）首帧即写
    if (m_fmt == nullptr) {
        if (codec == CodecH264 || codec == CodecH265) {
            if (!m_waitingKey) {
                m_waitingKey = true;
                setStatus(QStringLiteral("等待关键帧"));
                emit stateChanged();
            }
            if (!annexbHasKeyFrame(annexb, h265)) {
                return;
            }
        }
        m_waitingKey = false;

        const AVCodecID codecId = h265 ? AV_CODEC_ID_H265 : AV_CODEC_ID_H264;
        if (codec == CodecOther) {
            // CodecOther 只用于测试直写回环，mux 上下文无法按裸数据
            // 建流——直接走直写文件兜底
            onTsPacket(annexb);
            return;
        }
        if (avformat_alloc_output_context2(&m_fmt, nullptr,
                                           QStringLiteral("mpegts").toUtf8().constData(),
                                           m_filePath.toUtf8().constData()) < 0
                || m_fmt == nullptr) {
            m_pendingFailure = QStringLiteral("无法创建录像封装");
            stop();
            return;
        }
        AVStream *stream = avformat_new_stream(m_fmt, nullptr);
        if (stream == nullptr) {
            m_pendingFailure = QStringLiteral("无法创建录像流");
            stop();
            return;
        }
        stream->id = 0;
        stream->time_base = AVRational{ 1, 90000 };   // RTP 时钟
        stream->codecpar->codec_type = AVMEDIA_TYPE_VIDEO;
        stream->codecpar->codec_id = codecId;
        if (!(m_fmt->oformat->flags & AVFMT_NOFILE)) {
            if (avio_open(&m_fmt->pb, m_filePath.toUtf8().constData(),
                          AVIO_FLAG_WRITE) < 0) {
                m_pendingFailure = QStringLiteral("无法创建录像文件");
                stop();
                return;
            }
        }
        if (avformat_write_header(m_fmt, nullptr) < 0) {
            m_pendingFailure = QStringLiteral("录像头写入失败");
            stop();
            return;
        }
        m_baseTimestamp = timestamp;
        setStatus(QStringLiteral("录制中"));
        emit stateChanged();
    }

    // 写帧：拷贝进 refcounted packet——旧式"裸 data 指针 + av_init_packet"
    // 在新版 FFmpeg 上 av_interleaved_write_frame 会失败/触发 av_assert
    // （独立 repro 实测 fastfail）。每帧 ~10KB 的一次 memcpy 可忽略
    AVPacket *pkt = av_packet_alloc();
    if (pkt == nullptr) {
        m_pendingFailure = QStringLiteral("录像分配失败，已停止");
        stop();
        return;
    }
    if (av_new_packet(pkt, annexb.size()) == 0) {
        memcpy(pkt->data, annexb.constData(), size_t(annexb.size()));
        pkt->pts = pkt->dts = qMax<qint64>(0, timestamp - m_baseTimestamp);
        pkt->flags = AV_PKT_FLAG_KEY;
        pkt->stream_index = 0;
        // av_write_frame 直写（无交织缓冲）：单视频流没有多流交错需求，
        // 交织器的缓冲在本 FFmpeg 版本上 stop flush 不把帧写出文件
        //（实测文件只有 PAT/PMT 头 1316 字节，帧全滞留内存）
        if (av_write_frame(m_fmt, pkt) < 0) {
            av_packet_free(&pkt);
            m_pendingFailure = QStringLiteral("录像写入失败，已停止");
            stop();
            return;
        }
        m_bytesWritten += annexb.size();
    }
    av_packet_free(&pkt);
#else
    Q_UNUSED(codec)
    Q_UNUSED(annexb)
    Q_UNUSED(timestamp)
#endif
}

QVariantList VideoRecorder::listRecordings() const
{
    QVariantList list;
    QDir dir(recordingsDir());
    const QFileInfoList files = dir.entryInfoList(
        QStringList() << QStringLiteral("*.ts"), QDir::Files, QDir::Time);
    for (const QFileInfo &fi : files) {
        QVariantMap m;
        m.insert(QStringLiteral("name"), fi.fileName());
        m.insert(QStringLiteral("sizeBytes"), QVariant::fromValue(fi.size()));
        m.insert(QStringLiteral("sizeText"),
                 fi.size() >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(fi.size() / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(fi.size() / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 fi.lastModified().toString(QStringLiteral("MM-dd hh:mm")));
        // UX-EF-08：本次飞行分段筛选需要 epoch 毫秒（展示串不可比较）
        m.insert(QStringLiteral("modifiedMs"),
                 QVariant::fromValue(fi.lastModified().toMSecsSinceEpoch()));
        list.append(m);
    }
    return list;
}

bool VideoRecorder::removeRecording(const QString &fileName)
{
    if (!safeRecordingName(fileName)) {
        return false;
    }
    const QString src = recordingsDir() + QLatin1Char('/') + fileName;
    if (!QFile::exists(src)) {
        return false;
    }
    QDir().mkpath(trashDir());
    // 时间戳前缀：同名多次删除不互相覆盖，restore 取最新一条
    const QString dst = trashDir() + QLatin1Char('/')
        + QString::number(QDateTime::currentMSecsSinceEpoch())
        + QLatin1Char('_') + fileName;
    if (!QFile::rename(src, dst)) {
        return false;
    }
    pruneTrash();
    return true;
}

bool VideoRecorder::restoreRecording(const QString &fileName)
{
    if (!safeRecordingName(fileName)) {
        return false;
    }
    QDir dir(trashDir());
    if (!dir.exists()) {
        return false;
    }
    const QString suffix = QLatin1Char('_') + fileName;
    // QDir::Time = 修改时间倒序（最新在前）；取最近一次删除
    const QFileInfoList files = dir.entryInfoList(QDir::Files, QDir::Time);
    for (const QFileInfo &fi : files) {
        if (!fi.fileName().endsWith(suffix)) {
            continue;
        }
        const QString dst = recordingsDir() + QLatin1Char('/') + fileName;
        if (QFile::exists(dst)) {
            return false;   // 不覆盖同名现有录像
        }
        return QFile::rename(fi.absoluteFilePath(), dst);
    }
    return false;
}
