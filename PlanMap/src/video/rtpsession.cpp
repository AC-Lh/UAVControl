#include "rtpsession.h"

#include <QDateTime>

#include <algorithm>

namespace {
// 大端读取
quint16 be16(const QByteArray &d, int pos)
{
    return static_cast<quint16>(
        (static_cast<quint8>(d.at(pos)) << 8) | static_cast<quint8>(d.at(pos + 1)));
}

quint32 be32(const QByteArray &d, int pos)
{
    return (static_cast<quint32>(static_cast<quint8>(d.at(pos))) << 24)
        | (static_cast<quint32>(static_cast<quint8>(d.at(pos + 1))) << 16)
        | (static_cast<quint32>(static_cast<quint8>(d.at(pos + 2))) << 8)
        | static_cast<quint32>(static_cast<quint8>(d.at(pos + 3)));
}

qint64 nowUs()
{
    return QDateTime::currentMSecsSinceEpoch() * 1000;
}

// SSRC 统计条目上限：SSRC 完全由线上包声明且 RTP 端口无源过滤，
// 封顶防止故障/恶意源每包换 SSRC 撑爆哈希（合法图传 1-2 路足够）
const int kMaxStreams = 8;
} // namespace

RtpSession::RtpSession(QObject *parent)
    : QObject(parent)
{
}

bool RtpSession::feedPacket(const QByteArray &packet)
{
    if (packet.size() < 2) {
        ++m_packetsDropped;
        return false;
    }
    // RTCP 判别（RFC 3550 §6.1）：V=2 且 payload type 落在 200-204。
    // 动态 RTP PT 也在 96-127 区间，因此必须先排除 RTCP 再按 RTP 解。
    const int pt = static_cast<quint8>(packet.at(1));
    const bool isRtcp = (static_cast<quint8>(packet.at(0)) & 0xC0) == 0x80
        && pt >= 200 && pt <= 204;
    if (isRtcp) {
        parseRtcp(packet);
        return true;
    }
    return parseRtp(packet);
}

bool RtpSession::parseRtp(const QByteArray &packet)
{
    // 固定头 12 字节（RFC 3550 §5.1）
    if (packet.size() < 12) {
        ++m_packetsDropped;
        return false;
    }
    const quint8 b0 = static_cast<quint8>(packet.at(0));
    const int version = b0 >> 6;
    if (version != 2) {
        ++m_packetsDropped;
        return false;
    }
    const bool padding = (b0 >> 5) & 0x1;
    const bool extension = (b0 >> 4) & 0x1;
    const int csrcCount = b0 & 0x0F;
    const bool marker = (static_cast<quint8>(packet.at(1)) >> 7) & 0x1;
    const int payloadType = static_cast<quint8>(packet.at(1)) & 0x7F;
    const quint16 seq = be16(packet, 2);
    const quint32 timestamp = be32(packet, 4);
    const quint32 ssrc = be32(packet, 8);

    int headerLen = 12 + csrcCount * 4;
    if (extension) {
        if (packet.size() < headerLen + 4) {
            ++m_packetsDropped;
            return false;
        }
        const int extWords = static_cast<int>(be16(packet, headerLen + 2));
        headerLen += 4 + extWords * 4;
    }
    if (packet.size() < headerLen) {
        ++m_packetsDropped;
        return false;
    }
    int payloadLen = packet.size() - headerLen;
    if (padding) {
        // 尾字节 = padding 总长（含自身）
        const int padLen = static_cast<quint8>(packet.at(packet.size() - 1));
        payloadLen -= padLen;
        if (payloadLen < 0) {
            ++m_packetsDropped;
            return false;
        }
    }
    const QByteArray payload = packet.mid(headerLen, payloadLen);

    StreamStats &s = statsFor(ssrc);
    updateSeq(s, seq);
    updateJitter(s, timestamp, nowUs());
    ++m_packetsReceived;
    m_rateTotalBytes += packet.size();
    m_rateTimesUs.append(nowUs());
    m_rateBytes.append(packet.size());
    trimRateWindow(); // 喂包路径修剪 1s 码率窗：getter 无人调用也不会无界增长

    emit payloadReceived(payloadType, ssrc, seq, timestamp, marker, payload);
    return true;
}

void RtpSession::parseRtcp(const QByteArray &packet)
{
    // 复合包：逐 RTCP 包遍历（length 字段以 32bit 字为单位，不含首 4 字节）
    int offset = 0;
    while (offset + 4 <= packet.size()) {
        const quint8 b0 = static_cast<quint8>(packet.at(offset));
        if ((b0 & 0xC0) != 0x80)
            break; // 复合包内格式坏，停
        const int packetType = static_cast<quint8>(packet.at(offset + 1));
        const int words = static_cast<int>(be16(packet, offset + 2));
        const int totalLen = (words + 1) * 4;
        if (offset + totalLen > packet.size())
            break;
        emit rtcpReceived(packetType, packet.mid(offset, totalLen));
        offset += totalLen;
    }
}

RtpSession::StreamStats &RtpSession::statsFor(quint32 ssrc)
{
    auto it = m_streams.find(ssrc);
    if (it != m_streams.end())
        return it.value();
    if (m_streams.size() >= kMaxStreams) {
        // 驱逐最久未活跃的条目（主源持续活跃不会被驱逐）
        auto oldest = m_streams.begin();
        for (auto s = m_streams.begin(); s != m_streams.end(); ++s) {
            if (s.value().lastArrivalUs < oldest.value().lastArrivalUs)
                oldest = s;
        }
        m_streams.erase(oldest);
    }
    return m_streams[ssrc];
}

void RtpSession::updateSeq(StreamStats &s, quint16 seq)
{
    if (!s.initialized) {
        s.initialized = true;
        s.baseSeq = seq;
        s.maxSeq = seq;
        s.cycles = 0;
        s.received = 1;
        return;
    }
    // 序号差按 16bit 回绕语义解读（int16 侧移）
    const int delta = static_cast<int>(static_cast<quint16>(seq - s.maxSeq));
    if (delta > 0 && delta < 0x8000) {
        // 前进（含跳号=丢包，lost 由 expected-received 推出）
        if (seq < s.maxSeq) // 跨过 65535→0 边界
            ++s.cycles;
        s.maxSeq = seq;
        ++s.received;
        return;
    }
    // delta <= 0（乱序/重复包）：不计 received，也不推进 maxSeq。
    // 重复包会让 lost 偏大（expected 不变而 received 少记），
    // 属可接受的统计近似；负向大跳（网络重置）由上层重连逻辑兜底。
}

void RtpSession::updateJitter(StreamStats &s, quint32 timestamp, qint64 arrivalUs)
{
    // RFC 3550 A.1：transit = 到达时刻 - RTP 时间戳（统一到 µs）
    const qint64 transit = arrivalUs
        - static_cast<qint64>(timestamp) * 1000000LL / m_clockRate;
    if (s.lastArrivalUs == 0) {
        s.lastTransit = transit;
        s.lastTimestamp = timestamp;
        s.lastArrivalUs = arrivalUs;
        return;
    }
    const qint64 d = transit - s.lastTransit;
    s.jitter += (static_cast<double>(qAbs(d)) - s.jitter) / 16.0;
    s.lastTransit = transit;
    s.lastTimestamp = timestamp;
    s.lastArrivalUs = arrivalUs;
}

quint64 RtpSession::packetsLost() const
{
    quint64 lost = 0;
    for (auto it = m_streams.constBegin(); it != m_streams.constEnd(); ++it) {
        const StreamStats &s = it.value();
        const quint64 extendedMax =
            static_cast<quint64>(s.cycles) * 65536ULL + s.maxSeq;
        const quint64 expected = extendedMax - s.baseSeq + 1;
        lost += expected > s.received ? expected - s.received : 0;
    }
    return lost;
}

double RtpSession::packetLossPercent() const
{
    quint64 expected = 0;
    quint64 received = 0;
    for (auto it = m_streams.constBegin(); it != m_streams.constEnd(); ++it) {
        const StreamStats &s = it.value();
        const quint64 extendedMax =
            static_cast<quint64>(s.cycles) * 65536ULL + s.maxSeq;
        expected += extendedMax - s.baseSeq + 1;
        received += s.received;
    }
    if (expected == 0)
        return -1.0;
    const quint64 lost = expected > received ? expected - received : 0;
    return static_cast<double>(lost) * 100.0 / static_cast<double>(expected);
}

void RtpSession::trimRateWindow()
{
    const qint64 cutoff = nowUs() - 1000000LL;
    while (!m_rateTimesUs.isEmpty() && m_rateTimesUs.first() < cutoff) {
        m_rateTotalBytes -= m_rateBytes.first();
        m_rateTimesUs.removeFirst();
        m_rateBytes.removeFirst();
    }
}

int RtpSession::bitrateKbps()
{
    trimRateWindow();
    return static_cast<int>(m_rateTotalBytes * 8 / 1000);
}

double RtpSession::jitterMs() const
{
    double sum = 0.0;
    for (auto it = m_streams.constBegin(); it != m_streams.constEnd(); ++it)
        sum = qMax(sum, it.value().jitter);
    return sum / 1000.0; // RTP 时钟单位 → ms
}

void RtpSession::resetStats()
{
    m_streams.clear();
    m_rateTimesUs.clear();
    m_rateBytes.clear();
    m_rateTotalBytes = 0;
    m_packetsReceived = 0;
    m_packetsDropped = 0;
}
