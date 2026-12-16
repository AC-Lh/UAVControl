#include "rtpdepacketizer.h"

#include <QVector>

namespace {
// Annex-B 起始码。不能用 "\x00\x00\x00\x01" 字面量——C 字符串遇 \x00
// 截断（strlen=0），必须显式长度构造（本项目第二次踩 \x00 字面量坑）
const QByteArray kStartCode(QByteArray::fromRawData("\x00\x00\x00\x01", 4));

// 重组缓冲上限（对照 rtspclient 对 m_rxBuffer 的 4MB 上限）：FU 分片收不到
// 结束位 / 帧聚合收不到 marker 时若不封顶，损坏或恶意流可致内存无限增长
const int kMaxFragBytes = 2 * 1024 * 1024;   // 单 NALU 重组上限
const int kMaxAccumBytes = 4 * 1024 * 1024;  // 单帧聚合上限

QByteArray fromBase64Trimmed(const QString &b64)
{
    return QByteArray::fromBase64(b64.trimmed().toLatin1());
}

// a=fmtp 参数串解析为 key=value 列表（分号分隔，值可能含逗号）
QVector<QPair<QString, QString>> parseFmtp(const QString &fmtp)
{
    QVector<QPair<QString, QString>> out;
    const QStringList parts = fmtp.split(QLatin1Char(';'));
    for (QString part : parts) {
        part = part.trimmed();
        const int eq = part.indexOf(QLatin1Char('='));
        if (eq <= 0)
            continue;
        out.append({ part.left(eq).trimmed(), part.mid(eq + 1).trimmed() });
    }
    return out;
}
} // namespace

RtpDepacketizer::RtpDepacketizer(QObject *parent)
    : QObject(parent)
{
}

void RtpDepacketizer::setCodec(Codec codec)
{
    m_codec = codec;
}

void RtpDepacketizer::setFmtp(const QString &fmtp)
{
    const auto fields = parseFmtp(fmtp);
    for (const auto &kv : fields) {
        const QString &key = kv.first;
        const QString &value = kv.second;
        if (key == QStringLiteral("sprop-parameter-sets")) {
            // H264: <SPS b64>,<PPS b64>
            const QStringList seps = value.split(QLatin1Char(','));
            if (seps.size() >= 2) {
                m_annexbPrelude += kStartCode + fromBase64Trimmed(seps.at(0))
                    + kStartCode + fromBase64Trimmed(seps.at(1));
            }
        } else if (key == QStringLiteral("sprop-vps")) {
            m_annexbPrelude += kStartCode + fromBase64Trimmed(value);
        } else if (key == QStringLiteral("sprop-sps")) {
            m_annexbPrelude += kStartCode + fromBase64Trimmed(value);
        } else if (key == QStringLiteral("sprop-pps")) {
            m_annexbPrelude += kStartCode + fromBase64Trimmed(value);
        } else if (key == QStringLiteral("config")) {
            m_aacConfigHex = value;
        }
    }
}

void RtpDepacketizer::reset()
{
    m_frag.clear();
    m_fragActive = false;
    m_accum.clear();
    m_accumTs = 0;
    m_accumHasTs = false;
    m_preludeUsed = false;
}

void RtpDepacketizer::feed(const QByteArray &rtpPayload, bool marker,
                           quint32 timestamp)
{
    switch (m_codec) {
    case H264: feedH264(rtpPayload, marker, timestamp); break;
    case H265: feedH265(rtpPayload, marker, timestamp); break;
    case AAC:  feedAac(rtpPayload, timestamp); break;
    }
}

// ============ H.264（RFC 6184）============

void RtpDepacketizer::feedH264(const QByteArray &p, bool marker, quint32 ts)
{
    if (p.isEmpty()) {
        emit malformed(QStringLiteral("H264 空 RTP payload"));
        return;
    }
    const int type = static_cast<quint8>(p.at(0)) & 0x1F;
    if (type >= 1 && type <= 23) {
        // 单 NALU：直通
        accumulateNalu(p, ts, marker);
        return;
    }
    if (type == 24) {
        // STAP-A：[size(2B)][NALU] 重复
        int pos = 1;
        while (pos + 2 <= p.size()) {
            const int size = (static_cast<quint8>(p.at(pos)) << 8)
                | static_cast<quint8>(p.at(pos + 1));
            if (pos + 2 + size > p.size()) {
                emit malformed(QStringLiteral("STAP-A 长度越界"));
                return;
            }
            accumulateNalu(p.mid(pos + 2, size), ts, false);
            pos += 2 + size;
        }
        if (marker)
            flushAccum();
        return;
    }
    if (type == 28) {
        // FU-A：[FU indicator(1B)][FU header(1B)][分片载荷]
        if (p.size() < 2) {
            emit malformed(QStringLiteral("FU-A 头不完整"));
            return;
        }
        const quint8 fuHeader = static_cast<quint8>(p.at(1));
        const bool start = (fuHeader >> 7) & 0x1;
        const bool end = (fuHeader >> 6) & 0x1;
        const int fuType = fuHeader & 0x1F;
        if (start) {
            // 重拼 NAL 头：原 indicator 的 NRI/F 位 + FU type
            const quint8 naluHdr = static_cast<quint8>(p.at(0))
                & static_cast<quint8>(0xE0);
            m_frag.clear();
            m_frag.append(static_cast<char>(naluHdr | fuType));
            m_frag.append(p.constData() + 2, p.size() - 2);
            m_fragActive = true;
        } else if (m_fragActive) {
            if (m_frag.size() + p.size() - 2 > kMaxFragBytes) {
                emit malformed(QStringLiteral("FU-A 重组缓冲超限"));
                reset();
                return;
            }
            m_frag.append(p.constData() + 2, p.size() - 2);
        } else {
            emit malformed(QStringLiteral("FU-A 无起始分片，丢弃续片"));
            return;
        }
        if (end) {
            accumulateNalu(m_frag, ts, marker);
            m_frag.clear();
            m_fragActive = false;
        }
        return;
    }
    // 25/26/27/29（STAP-B/MTAP/FU-B）仅 interleaved 模式使用，
    // 我们只用非 interleaved 打包模式，出现即说明对端配置异常
    emit malformed(QStringLiteral("不支持的 H264 RTP payload 类型 %1").arg(type));
}

// ============ H.265（RFC 7798）============

void RtpDepacketizer::feedH265(const QByteArray &p, bool marker, quint32 ts)
{
    if (p.size() < 2) {
        emit malformed(QStringLiteral("H265 RTP payload 过短"));
        return;
    }
    // PayloadHdr：F(1) Type(6) LayerId(6)
    const int type = (static_cast<quint8>(p.at(0)) & 0x7E) >> 1;
    if (type <= 40) {
        // 单 NALU：直通（含 2 字节头）
        accumulateNalu(p, ts, marker);
        return;
    }
    if (type == 48) {
        // AP：[size(2B)][NALU] 重复，NALU 自带 2 字节头
        int pos = 2;
        while (pos + 2 <= p.size()) {
            const int size = (static_cast<quint8>(p.at(pos)) << 8)
                | static_cast<quint8>(p.at(pos + 1));
            if (pos + 2 + size > p.size()) {
                emit malformed(QStringLiteral("AP 长度越界"));
                return;
            }
            accumulateNalu(p.mid(pos + 2, size), ts, false);
            pos += 2 + size;
        }
        if (marker)
            flushAccum();
        return;
    }
    if (type == 49) {
        // FU：[PayloadHdr(2B)][FU header(1B)][载荷]
        if (p.size() < 3) {
            emit malformed(QStringLiteral("H265 FU 头不完整"));
            return;
        }
        const quint8 fuHeader = static_cast<quint8>(p.at(2));
        const bool start = (fuHeader >> 7) & 0x1;
        const bool end = (fuHeader >> 6) & 0x1;
        // RFC 7798 §4.4.2：FU header = S(1) | E(1) | FuType(6)
        const int fuType = fuHeader & 0x3F;
        if (start) {
            // 重拼 2 字节 NAL 头：F 位 + 原 Type 换成 FU 类型 + LayerId/TID 原样
            const quint8 hdr0 = static_cast<quint8>((static_cast<quint8>(p.at(0)) & 0x81)
                | (fuType << 1));
            const quint8 hdr1 = static_cast<quint8>(p.at(1));
            m_frag.clear();
            m_frag.append(static_cast<char>(hdr0));
            m_frag.append(static_cast<char>(hdr1));
            m_frag.append(p.constData() + 3, p.size() - 3);
            m_fragActive = true;
        } else if (m_fragActive) {
            if (m_frag.size() + p.size() - 3 > kMaxFragBytes) {
                emit malformed(QStringLiteral("H265 FU 重组缓冲超限"));
                reset();
                return;
            }
            m_frag.append(p.constData() + 3, p.size() - 3);
        } else {
            emit malformed(QStringLiteral("H265 FU 无起始分片"));
            return;
        }
        if (end) {
            accumulateNalu(m_frag, ts, marker);
            m_frag.clear();
            m_fragActive = false;
        }
        return;
    }
    emit malformed(QStringLiteral("不支持的 H265 RTP payload 类型 %1").arg(type));
}

// ============ AAC（RFC 3640 mpeg4-generic，AAC-hbr）============

void RtpDepacketizer::feedAac(const QByteArray &p, quint32 ts)
{
    // [AU-headers-length(2B, bit 数)][AU header: size(13b)+index(3b)][AU 数据]
    if (p.size() < 4) {
        emit malformed(QStringLiteral("AAC RTP payload 过短"));
        return;
    }
    const int headerBits = (static_cast<quint8>(p.at(0)) << 8)
        | static_cast<quint8>(p.at(1));
    const int auCount = headerBits / 16; // 标准 AU header = 16 bit
    if (auCount < 1) {
        emit malformed(QStringLiteral("AAC AU header 长度异常"));
        return;
    }
    // AU-headers-length 是攻击面：0xFFFF 声称 4095 个 AU header（8190 字节），
    // 而 RTP payload 可能只有几字节。不先验证头区完整就逐头读 p.at()，
    // 会越界读（QByteArray::at 在 release 下不保证边界检查）。整包丢弃。
    const int auHeaderBytes = auCount * 2;
    if (2 + auHeaderBytes > p.size()) {
        ++m_aacTruncatedPackets;
        qWarning("[RTP] AAC AU-header 区越界，整包丢弃: headerBits=%d auCount=%d payload=%d",
                 headerBits, auCount, p.size());
        emit malformed(QStringLiteral("AAC AU-header 区越界"));
        return;
    }
    int pos = 2 + auHeaderBytes; // 跳过 AU-headers 区
    for (int i = 0; i < auCount; ++i) {
        const int hdrPos = 2 + i * 2;
        // 每个 AU header 16 bit：size 高 13 bit + index 低 3 bit
        const int size = ((static_cast<quint8>(p.at(hdrPos)) << 8)
            | static_cast<quint8>(p.at(hdrPos + 1))) >> 3;
        if (pos + size > p.size()) {
            emit malformed(QStringLiteral("AAC AU 数据越界"));
            return;
        }
        emit frameReady(p.mid(pos, size), ts);
        pos += size;
    }
}

// ============ 聚合 ============

void RtpDepacketizer::accumulateNalu(const QByteArray &nalu, quint32 ts,
                                     bool flushAfter)
{
    // timestamp 变化 = 新帧开始：先把上一帧交出去（对不发 marker 的流的兜底）
    if (m_accumHasTs && ts != m_accumTs && !m_accum.isEmpty())
        flushAccum();
    if (m_accum.isEmpty()) {
        // 帧首：若 SDP 带了带外参数集且尚未用掉，前置之
        if (!m_preludeUsed && !m_annexbPrelude.isEmpty()) {
            m_accum += m_annexbPrelude;
            m_preludeUsed = true;
        }
        m_accumTs = ts;
        m_accumHasTs = true;
    }
    if (m_accum.size() + kStartCode.size() + nalu.size() > kMaxAccumBytes) {
        emit malformed(QStringLiteral("帧聚合缓冲超限"));
        reset();
        return;
    }
    m_accum.append(kStartCode);
    m_accum.append(nalu);
    if (flushAfter)
        flushAccum();
}

void RtpDepacketizer::flushAccum()
{
    if (m_accum.isEmpty())
        return;
    emit frameReady(m_accum, m_accumTs);
    m_accum.clear();
    m_accumHasTs = false;
}
