#pragma once

#include <QObject>

class TestRtpSession : public QObject
{
    Q_OBJECT
private slots:
    // 最小 RTP 头字段解析（PT/seq/timestamp/SSRC/marker/payload）
    void parsesMinimalHeader();
    // extension 与 padding 正确跳过、剥离
    void skipsExtensionAndStripsPadding();
    // 非版本 2 / 过短包拒绝
    void rejectsMalformedPackets();
    // 序号跳号 → 丢包计数
    void countsLossAcrossGap();
    // 序号回绕（65535→0）不产生假丢包
    void handlesWraparound();
    // 重复/乱序包不重复计数也不算丢包膨胀（近似语义：不计 received）
    void duplicatesNotDoubleCounted();
    // 码率滑动窗（1s）
    void bitrateWindow();
    // RTP 与 RTCP 混流正确分流
    void rtcpDemuxedFromRtp();
    // resetStats 清零
    void resetClearsEverything();
};
