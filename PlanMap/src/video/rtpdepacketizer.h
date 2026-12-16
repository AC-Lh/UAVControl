#pragma once

#include <QByteArray>
#include <QObject>

// RTP payload → 编码帧重组器（RFC 6184 / 7798 / 3640）。
//
// 输出契约（frameReady）：
//   H264/H265 —— Annex-B 流（00 00 00 01 分隔），可直接喂 avcodec
//   AAC       —— 单个 raw AAC 帧（extradata/AudioSpecificConfig 另经
//                aacConfigHex() 提供给解码器）
//
// 帧边界策略：H26x 以 RTP marker 位为主，timestamp 变化为兜底
//（个别相机不发 marker；timestamp 是权威的帧时钟）。
//
// feed 为纯输入函数，不依赖网络状态，单测可直接构造 RTP payload 驱动。
class RtpDepacketizer : public QObject
{
    Q_OBJECT
public:
    enum Codec { H264, H265, AAC };
    Q_ENUM(Codec)

    explicit RtpDepacketizer(QObject *parent = nullptr);

    void setCodec(Codec codec);
    Codec codecEnum() const { return m_codec; }
    // 从 SDP a=fmtp 提取带外参数：
    //   H264  sprop-parameter-sets=SPS_b64,PPS_b64
    //   H265  sprop-vps=...;sprop-sps=...;sprop-pps=...
    //   AAC   config=<AudioSpecificConfig hex>
    // 提取的参数集会在首个媒体 NALU 前自动以 Annex-B 前置（部分流
    // 只在 SDP 里携带 SPS/PPS，缺了它解码器无法起解）。
    void setFmtp(const QString &fmtp);
    const QString &aacConfigHex() const { return m_aacConfigHex; }
    // AAC AU-header 区越界的丢包计数（诊断/单测用；不改变解码状态）。
    int aacTruncatedPackets() const { return m_aacTruncatedPackets; }
    void reset();

    void feed(const QByteArray &rtpPayload, bool marker, quint32 timestamp);

signals:
    void frameReady(QByteArray frame, quint32 timestamp);
    void malformed(const QString &reason);

private:
    void feedH264(const QByteArray &p, bool marker, quint32 ts);
    void feedH265(const QByteArray &p, bool marker, quint32 ts);
    void feedAac(const QByteArray &p, quint32 ts);
    // H26x 通用：accum 收一个完整 NALU（起始码+NALU），marker/ts 变化时出帧
    void accumulateNalu(const QByteArray &nalu, quint32 ts, bool flushAfter);
    void flushAccum();

    Codec m_codec = H264;
    QByteArray m_annexbPrelude;  // SDP 参数集（00 00 00 01 + NALU...）
    QString m_aacConfigHex;
    bool m_preludeUsed = false;
    int m_aacTruncatedPackets = 0;   // AAC 头区越界整包丢弃计数

    // FU 分片重组状态
    QByteArray m_frag;           // 重组中的 NALU（含重拼的头，无起始码）
    bool m_fragActive = false;

    // 帧聚合状态
    QByteArray m_accum;          // 00 00 00 01 NALU [00 00 00 01 NALU...]
    quint32 m_accumTs = 0;
    bool m_accumHasTs = false;
};
