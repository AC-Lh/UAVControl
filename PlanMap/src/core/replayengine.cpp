#include "replayengine.h"

#include "apppaths.h"

#include <QDebug>
#include <QFile>
#include <QFileInfo>
#include <QTimer>

#include <algorithm>
#include <cstring>

namespace {

// 单文件体积上限：tlog 常驻内存用于跳转重建，超大/异常文件直接拒绝而不是
// 把内存打满（长航时 2 小时约 20~30 MB，256 MB 余量足够）
constexpr qint64 kMaxTlogBytes = 256LL * 1024 * 1024;

// 飞行记录路径解析（2026-12-14 一次飞行一个文件夹）：
//   会话名（flight_yyyyMMdd_hhmmss）→ <flights>/<会话>/data.tlog
//   旧格式（xxx.tlog）              → <flights>/xxx.tlog
QString resolveFlightPath(const QString &name)
{
    const QString root = AppPaths::flightsDir();
    if (name.endsWith(QStringLiteral(".tlog"), Qt::CaseInsensitive)) {
        return root + QLatin1Char('/') + name;
    }
    return root + QLatin1Char('/') + name + QStringLiteral("/data.tlog");
}

// 从原始字节解出一条 mavlink_message_t。每条 tlog 记录本身就是一条完整
// 帧（阶段①用 mavlink_msg_to_send_buffer 落盘，CRC 完整），逐字节喂给
// 解析器即可还原。返回是否解析成功。
bool parsePacketBytes(const QByteArray &bytes, mavlink_message_t *out)
{
    // 用局部缓冲做帧解析（mavlink_frame_char_buffer），不占用实时链路的
    // channel 状态——回放与实时彻底隔离，互不干扰。
    mavlink_message_t rxmsg{};
    mavlink_status_t status{};
    mavlink_message_t parsed{};
    mavlink_status_t outStatus{};
    std::memset(&rxmsg, 0, sizeof(rxmsg));
    std::memset(&status, 0, sizeof(status));
    for (int i = 0; i < bytes.size(); ++i) {
        const uint8_t framing = mavlink_frame_char_buffer(
            &rxmsg, &status, static_cast<uint8_t>(bytes.at(i)),
            &parsed, &outStatus);
        if (framing == MAVLINK_FRAMING_OK) {
            *out = parsed;
            return true;
        }
    }
    return false;
}

// MAVLink 帧长（字节）：由 STX 与 LEN 字段确定，不含时间戳头。
//   v1 (0xFE)：STX..MSGID(6) + payload(len) + checksum(2) = 8 + len
//   v2 (0xFD)：STX..MSGID(10) + payload(len) + checksum(2) = 12 + len
//              （incompat 位 0 = 签名时再加 13 字节签名块）
// 返回 -1 表示头部非法或不足一帧。
int frameLength(const unsigned char *p, int remaining)
{
    if (remaining < 2) {
        return -1;
    }
    if (p[0] == 0xFE) {
        const int len = p[1];
        const int total = 8 + len;
        return remaining >= total ? total : -1;
    }
    if (p[0] == 0xFD) {
        const int len = p[1];
        int total = 12 + len;
        // 阶段①不产生签名帧，但外部工具（Mission Planner）的 tlog 可能带
        // 签名——按 incompat 位补 13 字节，保证能切开不吞下一帧
        if (remaining >= 3 && (p[2] & 0x01)) {
            total += 13;
        }
        return remaining >= total ? total : -1;
    }
    return -1;
}

} // namespace

ReplayEngine::ReplayEngine(QObject *parent)
    : QObject(parent)
{
    m_tick = new QTimer(this);
    m_tick->setInterval(20);
    connect(m_tick, &QTimer::timeout, this, [this]() { tick(); });
}

ReplayEngine::~ReplayEngine()
{
    close();
}

void ReplayEngine::setStatus(const QString &text)
{
    m_statusText = text;
    emit stateChanged();
}

void ReplayEngine::setPlaying(bool on)
{
    if (m_playing == on) {
        return;
    }
    m_playing = on;
    if (on) {
        m_tick->start();
    } else {
        m_tick->stop();
    }
    emit stateChanged();
}

QString ReplayEngine::flightsRoot() const
{
    return AppPaths::flightsDir();
}

bool ReplayEngine::open(const QString &fileName)
{
    if (m_open) {
        close();
    }
    // 文件名防穿越（与 FlightRecorder::safeFlightName 同一意图）：只接受纯文件名
    if (fileName.isEmpty() || fileName.contains(QLatin1Char('/'))
            || fileName.contains(QLatin1Char('\\'))
            || fileName.contains(QStringLiteral(".."))) {
        setStatus(QStringLiteral("非法文件名"));
        return false;
    }
    const QString path = resolveFlightPath(fileName);
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        setStatus(QStringLiteral("无法打开记录文件"));
        return false;
    }
    const qint64 fileSize = file.size();
    if (fileSize > kMaxTlogBytes) {
        file.close();
        setStatus(QStringLiteral("记录文件过大（>%1 MB），无法回放")
                      .arg(kMaxTlogBytes / (1024 * 1024)));
        return false;
    }
    QByteArray data = file.readAll();
    file.close();

    // 解析记录流：8 字节小端时间戳 + 一帧原始报文。索引只存偏移/长度，
    // 不逐包复制（内存 = 文件内容 + 每包 16 字节索引）。
    QVector<Packet> packets;
    const int n = data.size();
    int pos = 0;
    int skipped = 0;
    while (pos + 8 <= n) {
        quint64 us = 0;
        for (int i = 0; i < 8; ++i) {
            us |= quint64(static_cast<unsigned char>(data.at(pos + i))) << (8 * i);
        }
        pos += 8;
        const auto *p = reinterpret_cast<const unsigned char *>(
            data.constData()) + pos;
        const int remaining = n - pos;
        const int flen = frameLength(p, remaining);
        if (flen <= 0) {
            ++skipped;
            break;   // 截断/损坏：停止解析，保留已读到的有效记录
        }
        Packet packet;
        packet.timestampUs = static_cast<qint64>(us);
        packet.offset = pos;
        packet.length = flen;
        packets.append(packet);
        pos += flen;
    }

    if (packets.isEmpty()) {
        setStatus(QStringLiteral("记录文件为空或格式无效"));
        return false;
    }

    // 时间戳归一：tlog 里的时间戳是"约 Unix 微秒"（起录墙钟锚点），转为
    // 相对首包的微秒——duration/position/seek 都在 [0, durationUs] 闭区间，
    // tick 的重放水位也按相对时间推进，与绝对墙钟无关。
    const qint64 firstUs = packets.first().timestampUs;
    m_firstTimestampUs = firstUs;
    for (Packet &packet : packets) {
        packet.timestampUs -= firstUs;
    }

    m_data = data;
    m_packets = packets;
    m_fileName = fileName;
    m_open = true;
    m_started = false;
    m_lastEmittedTsUs = 0;
    m_emitIndex = 0;
    m_positionUs = 0;
    m_durationUs = m_packets.last().timestampUs;
    m_playStartPosUs = 0;
    emit positionChanged();
    setStatus(skipped > 0
                  ? QStringLiteral("已打开 %1（%2 条报文，末尾 %3 条截断）")
                        .arg(fileName).arg(m_packets.size()).arg(skipped)
                  : QStringLiteral("已打开 %1（%2 条报文）")
                        .arg(fileName).arg(m_packets.size()));
    return true;
}

void ReplayEngine::close()
{
    m_tick->stop();
    m_playing = false;
    m_open = false;
    m_started = false;
    m_packets.clear();
    m_data.clear();
    m_firstTimestampUs = 0;
    m_lastEmittedTsUs = 0;
    m_emitIndex = 0;
    m_positionUs = 0;
    m_durationUs = 0;
    m_playStartPosUs = 0;
    m_fileName.clear();
    m_statusText.clear();
    emit positionChanged();
    emit stateChanged();
}

void ReplayEngine::play()
{
    if (!m_open || m_packets.isEmpty()) {
        return;
    }
    if (m_playing) {
        return;
    }
    if (m_emitIndex >= m_packets.size()) {
        // 播完再点 = 从头
        rebuildTo(0);
    } else if (!m_started) {
        // 首次播放：清空实时残留状态，从零开始
        rebuildTo(0);
    }
    m_started = true;
    m_playStartPosUs = m_positionUs;
    m_playElapsed.restart();
    setPlaying(true);
}

void ReplayEngine::pause()
{
    if (m_playing) {
        setPlaying(false);
    }
}

void ReplayEngine::togglePlayPause()
{
    if (m_playing) {
        pause();
    } else {
        play();
    }
}

void ReplayEngine::seekMs(qint64 ms)
{
    if (!m_open || m_packets.isEmpty()) {
        return;
    }
    const qint64 targetUs = qBound<qint64>(0, ms * 1000, m_durationUs);
    rebuildTo(targetUs);
    if (m_playing) {
        m_playStartPosUs = targetUs;
        m_playElapsed.restart();
    }
    setStatus(QStringLiteral("已跳转到 %1 s").arg(targetUs / 1000));
}

void ReplayEngine::advanceToUs(qint64 posUs)
{
    if (!m_open || m_packets.isEmpty()) {
        return;
    }
    const qint64 target = qBound<qint64>(0, posUs, m_durationUs);
    // 首次推进或往回走：raw 流无快照，必须清空后从头重建到目标位置
    if (!m_started || target < m_positionUs) {
        rebuildTo(target);
        m_started = true;
        return;
    }
    // 向前：只补发 (当前水位, 目标] 区间内的报文
    while (m_emitIndex < m_packets.size()
           && m_packets.at(m_emitIndex).timestampUs <= target) {
        emitPacket(m_packets.at(m_emitIndex));
        ++m_emitIndex;
    }
    if (m_positionUs != target) {
        m_positionUs = target;
        emit positionChanged();
    }
}

void ReplayEngine::setSpeed(double speed)
{
    const double clamped = qBound(0.1, speed, 8.0);
    if (qFuzzyCompare(clamped, m_speed)) {
        return;
    }
    m_speed = clamped;
    // 变速从当前播放头生效（重设起算点，不改变已重放水位）
    if (m_playing) {
        m_playStartPosUs = m_positionUs;
        m_playElapsed.restart();
    }
    emit speedChanged();
}

void ReplayEngine::tick()
{
    if (!m_playing || !m_open || m_packets.isEmpty()) {
        return;
    }
    const qint64 elapsedUs = static_cast<qint64>(
        static_cast<double>(m_playElapsed.elapsed()) * 1000.0 * m_speed);
    const qint64 targetUs = qMin<qint64>(m_playStartPosUs + elapsedUs, m_durationUs);

    while (m_emitIndex < m_packets.size()
           && m_packets.at(m_emitIndex).timestampUs <= targetUs) {
        emitPacket(m_packets.at(m_emitIndex));
        ++m_emitIndex;
    }

    if (m_positionUs != targetUs) {
        m_positionUs = targetUs;
        emit positionChanged();
    }

    if (m_emitIndex >= m_packets.size()) {
        setPlaying(false);
        m_positionUs = m_durationUs;
        emit positionChanged();
        setStatus(QStringLiteral("播放结束"));
    }
}

void ReplayEngine::rebuildTo(qint64 positionUs)
{
    // raw 流回放没有增量快照：跳转必须清空状态后从头快进，保证与当时一致。
    // 重放区间取 [0, target)，target = 首个 timestampUs > positionUs ——
    // 即把"到达时刻 ≤ positionUs"的报文全部重放，跳转处状态才与当时一致。
    emit resetRequested();
    const int target = firstIndexAfter(positionUs);
    for (int i = 0; i < target; ++i) {
        emitPacket(m_packets.at(i));
    }
    m_emitIndex = target;
    m_positionUs = positionUs;
    emit positionChanged();
}

int ReplayEngine::firstIndexAfter(qint64 us) const
{
    auto it = std::upper_bound(
        m_packets.cbegin(), m_packets.cend(), us,
        [](qint64 value, const Packet &p) { return value < p.timestampUs; });
    return static_cast<int>(it - m_packets.cbegin());
}

void ReplayEngine::emitPacket(const Packet &packet)
{
    mavlink_message_t msg{};
    if (packet.offset < 0 || packet.length <= 0
            || packet.offset + packet.length > m_data.size()) {
        return;
    }
    const QByteArray view = QByteArray::fromRawData(
        m_data.constData() + packet.offset, packet.length);
    if (parsePacketBytes(view, &msg)) {
        m_lastEmittedTsUs = packet.timestampUs;
        emit messageReplayed(msg);
    }
}
