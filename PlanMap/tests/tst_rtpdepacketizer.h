#pragma once

#include <QObject>

class TestRtpDepacketizer : public QObject
{
    Q_OBJECT
private slots:
    // H264 单 NALU 直通（Annex-B 输出）
    void h264SingleNaluPassThrough();
    // H264 FU-A 三分片重组为完整 NALU（头重拼）
    void h264FuAReassembly();
    // H264 STAP-A 多 NALU 拆包进同一帧
    void h264StapAUnpacked();
    // H265 FU 重组（2 字节头重拼）
    void h265FuReassembly();
    // H265 AP 聚合包拆分
    void h265ApUnpacked();
    // AAC AU 头解析与多 AU 拆帧
    void aacAuUnpacking();
    // 帧边界：marker 位为主，timestamp 变化兜底
    void frameBoundaryRules();
    // SDP sprop 参数集前置到首帧
    void spropPreludePrepended();
    // 重连复用时 setFmtp 必须幂等重建（不得累积 SPS/PPS/AAC config）
    void setFmtpIsIdempotentAcrossReconnect();
    // 跨包续片在无起始分片时丢弃并恢复
    void orphanFragmentRecovered();
    // FU 重组无结束位时缓冲封顶、报畸形并复位
    void fragmentOverflowGuarded();
};
