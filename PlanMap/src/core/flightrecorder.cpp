#include "flightrecorder.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QCoreApplication>
#include <QProcess>
#include <QTimer>
#include <QVariantMap>
#include <QVector>

#include <algorithm>

#include "apppaths.h"

namespace {

QString flightsDir()
{
    return AppPaths::flightsDir();
}

// 导出目录：与 flights 同级的 flights_export——现场操作员可直接把导出的
// tlog 拷走交给 Mission Planner，不碰原始归档。
QString exportDir()
{
    const QString dir = AppPaths::chartsDir() + QStringLiteral("/flights_export");
    QDir().mkpath(dir);
    return dir;
}

// 文件名白名单（同 VideoRecorder::safeRecordingName 的防穿越意图）：列表
// 删除/导出入口只接受本类生成的 "flight_yyyyMMdd_hhmmss.tlog" 这类名字。
bool safeFlightName(const QString &name)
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

// 从 tlog 首 8 字节读墙钟锚点（小端 uint64）：tlog 本身就是事实源，
// 无需 sidecar 也能拿到 wallStartUs（旧记录同样适用）。
qint64 readTlogWallStartUs(const QString &path)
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

// 从 sidecar 读 wallEndUs（停录时刻，只有阶段③起才会落盘；旧记录无 → 0）
qint64 readMetaWallEndUs(const QString &tlogPath)
{
    QFile f(tlogPath + QStringLiteral(".meta"));
    if (!f.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    return static_cast<qint64>(
        o.value(QStringLiteral("wallEndUs")).toDouble());
}

// 递归复制会话目录（导出用）：一次飞行 = 一个文件夹，导出必须整包带走
bool copyDirRecursively(const QString &src, const QString &dst)
{
    QDir dstDir(dst);
    if (!dstDir.exists() && !QDir().mkpath(dst)) {
        return false;
    }
    bool ok = true;
    const QFileInfoList entries = QDir(src).entryInfoList(
        QDir::Files | QDir::Dirs | QDir::NoDotAndDotDot);
    for (const QFileInfo &fi : entries) {
        const QString to = dst + QLatin1Char('/') + fi.fileName();
        if (fi.isDir()) {
            ok = copyDirRecursively(fi.absoluteFilePath(), to) && ok;
        } else {
            ok = QFile::copy(fi.absoluteFilePath(), to) && ok;
        }
    }
    return ok;
}

} // namespace

FlightRecorder::FlightRecorder(QObject *parent)
    : QObject(parent)
{
    m_flushTimer = new QTimer(this);
    m_flushTimer->setInterval(1000);
    connect(m_flushTimer, &QTimer::timeout, this, [this]() {
        flushNow();
        // 周期刷新：QML 重读 elapsedSec / packetCount（不逐包发信号避免风暴）
        if (m_recording) {
            emit stateChanged();
        }
    });
}

FlightRecorder::~FlightRecorder()
{
    stop();
}

int FlightRecorder::elapsedSec() const
{
    if (!m_elapsedValid) {
        return 0;
    }
    const qint64 total = m_elapsed.elapsed();
    const qint64 pausedNow = m_paused ? (total - m_pausedStartMs) : 0;
    const qint64 active = total - m_pausedAccumMs - pausedNow;
    return int(qMax<qint64>(0, active) / 1000);
}

void FlightRecorder::setStatus(const QString &text)
{
    m_statusText = text;
    emit stateChanged();
}

void FlightRecorder::setBudgetMb(int mb)
{
    // 64 MB 下限 / 32 GB 上限，与录像预算同一纪律
    const int clamped = qBound(64, mb, 32768);
    if (clamped == m_budgetMb) {
        return;
    }
    m_budgetMb = clamped;
    emit budgetChanged();
}

void FlightRecorder::setAutoRecord(bool on)
{
    if (m_autoRecord == on) {
        return;
    }
    m_autoRecord = on;
    emit autoRecordChanged();
}

bool FlightRecorder::start()
{
    if (m_recording) {
        return true;   // 幂等
    }
    // 容量管理：起录前按预算清理最旧会话，长航时现场磁盘不被吃满
    const qint64 budget = static_cast<qint64>(m_budgetMb) * 1024 * 1024;
    const int pruned = pruneFlights(budget);
    // 一次飞行一个会话文件夹：数据与同批录像都放这里，复盘时不会散落
    // 在两个目录（2026-12-14 老师要求"数据和视频放在一起"）。
    const QString stamp = QDateTime::currentDateTime()
                              .toString(QStringLiteral("yyyyMMdd_hhmmss"));
    m_sessionDir = flightsDir() + QStringLiteral("/flight_%1").arg(stamp);
    if (!QDir().mkpath(m_sessionDir)) {
        m_sessionDir.clear();
        setStatus(QStringLiteral("无法创建飞行记录目录"));
        return false;
    }
    m_filePath = m_sessionDir + QStringLiteral("/data.tlog");
    m_file.setFileName(m_filePath);
    if (!m_file.open(QIODevice::WriteOnly)) {
        m_filePath.clear();
        m_sessionDir.clear();
        setStatus(QStringLiteral("无法创建记录文件：%1").arg(m_file.errorString()));
        return false;
    }
    m_recording = true;
    m_paused = false;
    m_pausedAccumMs = 0;
    m_pausedStartMs = 0;
    m_packetCount = 0;
    m_monoStart = std::chrono::steady_clock::now();
    m_wallStartUs = static_cast<qint64>(
        std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::system_clock::now().time_since_epoch()).count());
    m_wallEndUs = 0;
    m_elapsedValid = true;
    m_elapsed.restart();
    m_flushTimer->start();
    setStatus(pruned > 0
                  ? QStringLiteral("记录中（已清理 %1 个旧记录）").arg(pruned)
                  : QStringLiteral("记录中"));
    // 启动即写初始元数据：崩溃/强杀后仍保留墙钟起点，回放对齐不丢锚点
    //（停录时会用最终值覆盖回填）。旧实现只在 stop() 落盘，异常终止即丢。
    writeMetaFile();
    writeSessionFile();
    // 装配层据此让录像器把视频写进同一目录（数据先行，视频随后）
    emit sessionStarted(m_sessionDir);
    return true;
}

void FlightRecorder::pause()
{
    if (!m_recording || m_paused) {
        return;
    }
    m_paused = true;
    m_pausedStartMs = m_elapsed.elapsed();
    flushNow();
    setStatus(QStringLiteral("已暂停录制"));
    emit pausedChanged();
}

void FlightRecorder::resume()
{
    if (!m_recording || !m_paused) {
        return;
    }
    m_pausedAccumMs += m_elapsed.elapsed() - m_pausedStartMs;
    m_pausedStartMs = 0;
    m_paused = false;
    setStatus(QStringLiteral("记录中"));
    emit pausedChanged();
}

void FlightRecorder::togglePause()
{
    if (m_paused) {
        resume();
    } else {
        pause();
    }
}

void FlightRecorder::stop()
{
    if (!m_recording) {
        return;
    }
    const bool wasPaused = m_paused;
    if (m_stopDelay) {
        m_stopDelay->stop();   // 手动/到期收口时取消待停定时器
    }
    m_recording = false;
    m_flushTimer->stop();
    flushNow();
    m_file.close();
    // 与 recordMessage 同一时间轴：tlog 时间戳 = 起录墙钟锚点 + 单调时钟
    // 增量（文件内单调、约 Unix 微秒）。wallEndUs 也用该公式，避免
    // system_clock 与 steady_clock 的微小漂移/静止导致 wallEndUs < 首条
    // 报文时间戳（阶段③对齐依赖 wallStartUs ≤ wallEndUs 恒成立）。
    m_wallEndUs = m_wallStartUs
        + std::chrono::duration_cast<std::chrono::microseconds>(
              std::chrono::steady_clock::now() - m_monoStart).count();
    // 先保存会话目录：无数据分支会清空 m_sessionDir，但视频仍需收口
    const QString finishedDir = m_sessionDir;
    if (m_packetCount == 0) {
        // 连上即断的瞬间会话：不落空数据文件（与录像器同取舍）。
        // start() 已预写 .meta/session.json，这里一并清掉，避免留下空壳。
        if (!m_filePath.isEmpty()) {
            QFile::remove(m_filePath + QStringLiteral(".meta"));
        }
        QFile::remove(m_filePath);
        QFile::remove(m_sessionDir + QStringLiteral("/session.json"));
        m_filePath.clear();
        setStatus(QStringLiteral("已停止（未记录到数据）"));
    } else {
        writeMetaFile();      // 阶段③：落 wallEndUs 供回放与录像对齐
        writeSessionFile();   // 会话清单：让独立播放器整包识别一次飞行
        setStatus(QStringLiteral("已记录 %1 秒 · %2 条报文 → %3")
                      .arg(elapsedSec())
                      .arg(m_packetCount)
                      .arg(QFileInfo(m_sessionDir).fileName()));
    }
    // 先收口同批录像（无论是否录到数据都要发，避免视频空转），
    // 再判断会话目录是否为空——顺序不能反：视频还在写时删目录会丢视频。
    if (!finishedDir.isEmpty()) {
        emit sessionFinished(finishedDir);
    }
    if (m_packetCount == 0 && !m_sessionDir.isEmpty()) {
        // rmdir 只删空目录：若视频已落盘则保留整个会话
        QDir().rmdir(m_sessionDir);
        m_sessionDir.clear();
    }
    m_elapsedValid = false;
    m_paused = false;
    m_pausedAccumMs = 0;
    m_pausedStartMs = 0;
    if (wasPaused) {
        emit pausedChanged();
    }
    emit stateChanged();
}

void FlightRecorder::writeMetaFile()
{
    if (m_filePath.isEmpty() || m_wallStartUs <= 0) {
        return;
    }
    QJsonObject o;
    o.insert(QStringLiteral("wallStartUs"), static_cast<double>(m_wallStartUs));
    o.insert(QStringLiteral("wallEndUs"), static_cast<double>(m_wallEndUs));
    QFile f(m_filePath + QStringLiteral(".meta"));
    if (f.open(QIODevice::WriteOnly)) {
        f.write(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }
}

void FlightRecorder::writeSessionFile()
{
    if (m_sessionDir.isEmpty() || m_wallStartUs <= 0) {
        return;
    }
    QJsonObject o;
    o.insert(QStringLiteral("version"), 1);
    o.insert(QStringLiteral("session"), QFileInfo(m_sessionDir).fileName());
    o.insert(QStringLiteral("wallStartUs"), static_cast<double>(m_wallStartUs));
    o.insert(QStringLiteral("wallEndUs"), static_cast<double>(m_wallEndUs));
    o.insert(QStringLiteral("packetCount"),
             static_cast<double>(m_packetCount));
    o.insert(QStringLiteral("tlog"), QStringLiteral("data.tlog"));
    // 视频是否已落盘由录像器决定，这里只登记约定文件名；播放器打开时
    // 以文件实际存在为准（没有视频也能单独回放数据）。
    o.insert(QStringLiteral("video"), QStringLiteral("video.ts"));
    QFile f(m_sessionDir + QStringLiteral("/session.json"));
    if (f.open(QIODevice::WriteOnly)) {
        f.write(QJsonDocument(o).toJson(QJsonDocument::Indented));
    }
}

void FlightRecorder::recordMessage(const mavlink_message_t &msg)
{
    if (!m_recording || m_paused || !m_file.isOpen()) {
        return;
    }
    // 时间戳 = 起录墙钟锚点 + 单调时钟增量（微秒，小端 uint64）
    const qint64 us = m_wallStartUs
        + std::chrono::duration_cast<std::chrono::microseconds>(
              std::chrono::steady_clock::now() - m_monoStart).count();
    unsigned char buf[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t len = mavlink_msg_to_send_buffer(buf, &msg);
    if (len == 0) {
        return;
    }
    QByteArray record;
    record.reserve(8 + len);
    for (int i = 0; i < 8; ++i) {
        record.append(char((us >> (8 * i)) & 0xFF));
    }
    record.append(reinterpret_cast<const char *>(buf), len);
    if (m_file.write(record) != record.size()) {
        qWarning() << "[FlightRecorder] write failed:" << m_file.errorString();
        stop();
        return;
    }
    ++m_packetCount;
}

void FlightRecorder::flushNow()
{
    if (m_file.isOpen()) {
        m_file.flush();
    }
}

void FlightRecorder::onLinkStateChanged(int linkState)
{
    m_lastLinkState = linkState;
    if (!m_autoRecord) {
        return;
    }
    // 2 = Connected（与 MavlinkLink::LinkState / 聚合刻度同值）
    if (linkState == 2) {
        // 链路恢复：取消待停，短暂抖动继续写同一文件（2026-12-14）
        if (m_stopDelay) {
            m_stopDelay->stop();
        }
        if (!m_recording) {
            start();
        }
    } else if (m_recording) {
        // 断链不立即封口：给 5 秒宽限。弱信号/图传抖动常在一两秒内恢复，
        // 立即封口会把一次飞行切成十几个碎片（真实测试暴露）。
        if (!m_stopDelay) {
            m_stopDelay = new QTimer(this);
            m_stopDelay->setSingleShot(true);
            m_stopDelay->setInterval(5000);
            connect(m_stopDelay, &QTimer::timeout, this, [this]() {
                // 到期复核：期间未恢复 Connected 才真正收口
                if (m_recording && m_lastLinkState != 2) {
                    stop();
                }
            });
        }
        if (!m_stopDelay->isActive()) {
            m_stopDelay->start();
        }
    }
}

QString FlightRecorder::flightsRoot() const
{
    return flightsDir();
}

QVariantList FlightRecorder::listFlights() const
{
    QVariantList list;
    QDir dir(flightsDir());

    // 新格式：一次飞行一个会话目录（2026-12-14），内含 data.tlog + video.ts
    const QFileInfoList sessions = dir.entryInfoList(
        QStringList() << QStringLiteral("flight_*"), QDir::Dirs, QDir::Time);
    for (const QFileInfo &si : sessions) {
        const QString sessionDir = si.absoluteFilePath();
        const QString tlog = sessionDir + QStringLiteral("/data.tlog");
        if (!QFile::exists(tlog)) {
            continue;   // 非本类产生的目录（或无数据的残留）
        }
        const QFileInfo tlogInfo(tlog);
        // 视频可能因断流重连拆成 video.ts / video_2.ts / video_3.ts…：
        // 列表大小需汇总全部分段，hasVideo 按任一存在判定。
        qint64 videoBytes = 0;
        bool hasVideo = false;
        const QFileInfoList vids = QDir(sessionDir).entryInfoList(
            QStringList() << QStringLiteral("video.ts")
                          << QStringLiteral("video_*.ts"),
            QDir::Files, QDir::Name);
        for (const QFileInfo &vi : vids) {
            videoBytes += vi.size();
            hasVideo = true;
        }
        const qint64 totalBytes = tlogInfo.size() + videoBytes;

        QVariantMap m;
        m.insert(QStringLiteral("name"), si.fileName());   // 会话目录名
        m.insert(QStringLiteral("sessionDir"), sessionDir);
        m.insert(QStringLiteral("sizeBytes"), QVariant::fromValue(totalBytes));
        m.insert(QStringLiteral("sizeText"),
                 totalBytes >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(totalBytes / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(totalBytes / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 tlogInfo.lastModified().toString(QStringLiteral("MM-dd hh:mm")));
        m.insert(QStringLiteral("modifiedMs"),
                 QVariant::fromValue(tlogInfo.lastModified().toMSecsSinceEpoch()));
        m.insert(QStringLiteral("wallStartUs"),
                 QVariant::fromValue(readTlogWallStartUs(tlog)));
        m.insert(QStringLiteral("wallEndUs"),
                 QVariant::fromValue(readMetaWallEndUs(tlog)));
        m.insert(QStringLiteral("hasVideo"), hasVideo);
        m.insert(QStringLiteral("videoBytes"), QVariant::fromValue(videoBytes));
        m.insert(QStringLiteral("recording"),
                 m_recording && !m_sessionDir.isEmpty()
                     && si.fileName() == QFileInfo(m_sessionDir).fileName());
        list.append(m);
    }

    // 旧格式兼容：单文件 *.tlog（升级前录的，仍可回放）
    const QFileInfoList legacy = dir.entryInfoList(
        QStringList() << QStringLiteral("*.tlog"), QDir::Files, QDir::Time);
    for (const QFileInfo &fi : legacy) {
        QVariantMap m;
        m.insert(QStringLiteral("name"), fi.fileName());
        m.insert(QStringLiteral("sessionDir"), QString());
        m.insert(QStringLiteral("sizeBytes"), QVariant::fromValue(fi.size()));
        m.insert(QStringLiteral("sizeText"),
                 fi.size() >= 1024 * 1024
                     ? QStringLiteral("%1 MB").arg(fi.size() / (1024 * 1024))
                     : QStringLiteral("%1 KB").arg(fi.size() / 1024));
        m.insert(QStringLiteral("modifiedText"),
                 fi.lastModified().toString(QStringLiteral("MM-dd hh:mm")));
        m.insert(QStringLiteral("modifiedMs"),
                 QVariant::fromValue(fi.lastModified().toMSecsSinceEpoch()));
        const QString abs = fi.absoluteFilePath();
        m.insert(QStringLiteral("wallStartUs"),
                 QVariant::fromValue(readTlogWallStartUs(abs)));
        m.insert(QStringLiteral("wallEndUs"),
                 QVariant::fromValue(readMetaWallEndUs(abs)));
        m.insert(QStringLiteral("hasVideo"), false);
        m.insert(QStringLiteral("videoBytes"), QVariant::fromValue(qint64(0)));
        m.insert(QStringLiteral("recording"), false);
        list.append(m);
    }
    // 会话目录与旧格式 tlog 按修改时间全局归并：旧实现把旧 tlog 统一追加在
    // 末尾，openFlightReplayLatest() 取首项会选错"最近一次"（2026-12-28）
    std::sort(list.begin(), list.end(),
              [](const QVariant &a, const QVariant &b) {
        return a.toMap().value(QStringLiteral("modifiedMs")).toLongLong()
             > b.toMap().value(QStringLiteral("modifiedMs")).toLongLong();
    });
    return list;
}

bool FlightRecorder::removeFlight(const QString &fileName)
{
    if (!safeFlightName(fileName)) {
        return false;
    }
    // 正在录制的会话不能删（现场误点删除保护）
    if (m_recording && !m_sessionDir.isEmpty()
            && fileName == QFileInfo(m_sessionDir).fileName()) {
        return false;
    }
    // 新格式：整目录删除（数据 + 视频 + 清单一起走）
    const QString sessionDir = flightsDir() + QLatin1Char('/') + fileName;
    if (QFileInfo(sessionDir).isDir()) {
        return QDir(sessionDir).removeRecursively();
    }
    // 旧格式：单文件 + sidecar
    const QString path = flightsDir() + QLatin1Char('/') + fileName;
    if (!QFile::exists(path)) {
        return false;
    }
    QFile::remove(path + QStringLiteral(".meta"));
    return QFile::remove(path);
}

QString FlightRecorder::exportFlight(const QString &fileName)
{
    if (!safeFlightName(fileName)) {
        return QString();
    }
    // 新格式：整个会话目录复制出去（数据 + 视频 + 清单完整带走）
    const QString sessionSrc = flightsDir() + QLatin1Char('/') + fileName;
    if (QFileInfo(sessionSrc).isDir()) {
        const QString sessionDst = exportDir() + QLatin1Char('/') + fileName;
        if (QDir(sessionDst).exists()) {
            return sessionDst;   // 幂等：已导出过
        }
        if (copyDirRecursively(sessionSrc, sessionDst)) {
            qInfo() << "[FlightRecorder] exported session" << fileName
                    << "->" << sessionDst;
            return sessionDst;
        }
        return QString();
    }
    // 旧格式：单文件
    const QString src = flightsDir() + QLatin1Char('/') + fileName;
    if (!QFile::exists(src)) {
        return QString();
    }
    const QString dst = exportDir() + QLatin1Char('/') + fileName;
    if (QFile::copy(src, dst)) {
        qInfo() << "[FlightRecorder] exported" << fileName << "->" << dst;
        return dst;
    }
    if (QFile::exists(dst)) {
        return dst;
    }
    return QString();
}

bool FlightRecorder::openInPlayer(const QString &sessionName) const
{
    if (!safeFlightName(sessionName)) {
        return false;
    }
    const QString sessionDir = flightsDir() + QLatin1Char('/') + sessionName;
    // 新格式（会话目录）要求 data.tlog；旧格式（单文件 xxx.tlog）同样支持，
    // 由 PlanMapPlayer 的 ReplayEngine 兼容解析（原先只认 data.tlog，旧记录
    // 点"播放器"会误报"未找到播放器程序"）。
    const bool sessionOk = QFile::exists(sessionDir + QStringLiteral("/data.tlog"));
    const bool legacyOk = QFileInfo(sessionDir).isFile();
    if (!sessionOk && !legacyOk) {
        return false;
    }
    // 正在录制的会话文件尚未封口/可能被占用，拒绝直接交给播放器
    if (m_recording && !m_sessionDir.isEmpty()
            && sessionName == QFileInfo(m_sessionDir).fileName()) {
        return false;
    }
    // 播放器查找顺序：与地面站同目录（部署形态）→ 开发构建目录
    const QString appDir = QCoreApplication::applicationDirPath();
    const QStringList candidates = {
        appDir + QStringLiteral("/PlanMapPlayer.exe"),
        appDir + QStringLiteral("/../../build-player/release/PlanMapPlayer.exe"),
        appDir + QStringLiteral("/../../build-player/debug/PlanMapPlayer.exe")
    };
    for (const QString &exe : candidates) {
        const QString clean = QDir::cleanPath(exe);
        if (QFileInfo(clean).isFile()) {
            return QProcess::startDetached(clean,
                                           QStringList() << QStringLiteral("--open")
                                                         << sessionName);
        }
    }
    return false;
}

int FlightRecorder::pruneFlights(qint64 maxBytes)
{
    if (maxBytes <= 0) {
        return 0;
    }
    QDir dir(flightsDir());
    struct Entry { QString path; qint64 size; bool isDir; QString name; };
    QVector<Entry> entries;

    // 会话目录（新格式）：大小 = data.tlog + video.ts
    const QFileInfoList sessions = dir.entryInfoList(
        QStringList() << QStringLiteral("flight_*"), QDir::Dirs, QDir::Time);
    for (const QFileInfo &si : sessions) {
        const QString base = si.absoluteFilePath();
        const QString tlog = base + QStringLiteral("/data.tlog");
        if (!QFile::exists(tlog)) {
            continue;
        }
        qint64 size = QFileInfo(tlog).size();
        // 断流重连/暂停继续产生的 video.ts + video_2.ts… 全部计入，
        // 不能只算主分段（否则预算清理低估会话大小、误删回放数据）
        const QFileInfoList vids = QDir(base).entryInfoList(
            QStringList() << QStringLiteral("video.ts")
                          << QStringLiteral("video_*.ts"),
            QDir::Files);
        for (const QFileInfo &vi : vids) {
            size += vi.size();
        }
        entries.append({base, size, true, si.fileName()});
    }
    // 旧格式单文件
    const QFileInfoList files = dir.entryInfoList(
        QStringList() << QStringLiteral("*.tlog"), QDir::Files, QDir::Time);
    for (const QFileInfo &fi : files) {
        entries.append({fi.absoluteFilePath(), fi.size(), false, fi.fileName()});
    }
    // 旧→新排序（按修改时间由旧到新），从最旧开始删
    std::sort(entries.begin(), entries.end(), [](const Entry &a, const Entry &b) {
        const QFileInfo fa(a.path), fb(b.path);
        return fa.lastModified() < fb.lastModified();
    });

    qint64 total = 0;
    for (const Entry &e : entries) {
        total += e.size;
    }
    int removed = 0;
    for (const Entry &e : entries) {
        if (total <= maxBytes) {
            break;
        }
        if (m_recording && !m_sessionDir.isEmpty()
                && e.name == QFileInfo(m_sessionDir).fileName()) {
            continue;   // 不删正在录制的会话
        }
        bool ok = false;
        if (e.isDir) {
            ok = QDir(e.path).removeRecursively();
        } else {
            QFile::remove(e.path + QStringLiteral(".meta"));
            ok = QFile::remove(e.path);
        }
        if (ok) {
            total -= e.size;
            ++removed;
            qInfo() << "[FlightRecorder] pruned old flight:" << e.name
                    << e.size << "bytes";
        }
    }
    return removed;
}
