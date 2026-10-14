#include "tst_rtpsession.h"

#include "../src/video/rtpsession.h"

#include <QtTest>

namespace {
// 构造最小 RTP 包（RFC 3550 §5.1）
QByteArray buildRtp(int pt, quint16 seq, quint32 timestamp, quint32 ssrc,
                    bool marker = false, const QByteArray &payload = QByteArray(),
                    bool withPadding = false, bool withExtension = false)
{
    QByteArray p;
    quint8 b0 = 0x80; // V=2
    if (withPadding) b0 |= 0x20;
    if (withExtension) b0 |= 0x10;
    p.append(char(b0));
    p.append(char((marker ? 0x80 : 0x00) | (pt & 0x7F)));
    p.append(char((seq >> 8) & 0xFF));
    p.append(char(seq & 0xFF));
    p.append(char((timestamp >> 24) & 0xFF));
    p.append(char((timestamp >> 16) & 0xFF));
    p.append(char((timestamp >> 8) & 0xFF));
    p.append(char(timestamp & 0xFF));
    p.append(char((ssrc >> 24) & 0xFF));
    p.append(char((ssrc >> 16) & 0xFF));
    p.append(char((ssrc >> 8) & 0xFF));
    p.append(char(ssrc & 0xFF));
    if (withExtension) {
        p.append(char(0)); p.append(char(1));      // profile
        p.append(char(0)); p.append(char(1));      // 1 个 32bit 扩展字
        p.append(char(0xAB)); p.append(char(0xCD));
        p.append(char(0xEF)); p.append(char(0x01));
    }
    p.append(payload);
    if (withPadding) {
        p.append(char(0)); p.append(char(0)); p.append(char(0)); // 填充体
        p.append(char(4));                                       // 尾字节=填充总长
    }
    return p;
}

QByteArray buildRtcpSdeS()
{
    // 最小复合 RTCP：SDES（PT=202，1 chunk）
    QByteArray p;
    p.append(char(0x81)); // V=2, P=0, SC=1
    p.append(char(202));
    p.append(char(0x00)); p.append(char(0x04)); // words=4 → 20 字节
    p.append(char(0x00)); p.append(char(0x00));
    p.append(char(0x00)); p.append(char(0x01)); // SSRC
    p.append(char(1)); p.append(char(6));       // CNAME, len 6
    p.append("gcs01");
    // null 终止 + 对齐到 20 字节（words=4）
    p.append(char(0)); p.append(char(0));
    p.append(char(0)); p.append(char(0)); p.append(char(0));
    return p;
}
} // namespace

void TestRtpSession::parsesMinimalHeader()
{
    RtpSession session;
    QSignalSpy spy(&session, &RtpSession::payloadReceived);

    const QByteArray payload = "\x01\x02\x03\x04";
    QVERIFY(session.feedPacket(buildRtp(96, 100, 3600, 0x0BADF00D, true, payload)));

    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toInt(), 96);
    QCOMPARE(spy.first().at(1).toUInt(), quint32(0x0BADF00D));
    QCOMPARE(spy.first().at(2).toUInt(), quint16(100));
    QCOMPARE(spy.first().at(3).toUInt(), quint32(3600));
    QCOMPARE(spy.first().at(4).toBool(), true);
    QCOMPARE(spy.first().at(5).toByteArray(), payload);
    QCOMPARE(session.packetsReceived(), quint64(1));
    QCOMPARE(session.packetsLost(), quint64(0));
}

void TestRtpSession::skipsExtensionAndStripsPadding()
{
    RtpSession session;
    QSignalSpy spy(&session, &RtpSession::payloadReceived);

    const QByteArray payload = "\xAA\xBB";
    QVERIFY(session.feedPacket(buildRtp(96, 1, 0, 1, false, payload,
                                        true, true)));
    QCOMPARE(spy.count(), 1);
    // payload 原样透出：extension 已跳过、padding 已剥（尾 4 字节）
    QCOMPARE(spy.first().at(5).toByteArray(), payload);
}

void TestRtpSession::rejectsMalformedPackets()
{
    RtpSession session;
    QSignalSpy spy(&session, &RtpSession::payloadReceived);

    QVERIFY(!session.feedPacket(QByteArray("\x00\x00\x00"))); // 版本 0
    QVERIFY(!session.feedPacket(QByteArray("\x80\x60")));     // 过短
    QVERIFY(!session.feedPacket(QByteArray()));               // 空
    QCOMPARE(session.packetsDropped(), quint64(3));
    QCOMPARE(spy.count(), 0);
}

void TestRtpSession::countsLossAcrossGap()
{
    RtpSession session;
    // seq 1,2,3,5：跳过 4 → 丢 1
    QVERIFY(session.feedPacket(buildRtp(96, 1, 0, 7)));
    QVERIFY(session.feedPacket(buildRtp(96, 2, 3000, 7)));
    QVERIFY(session.feedPacket(buildRtp(96, 3, 6000, 7)));
    QVERIFY(session.feedPacket(buildRtp(96, 5, 12000, 7)));
    QCOMPARE(session.packetsReceived(), quint64(4));
    QCOMPARE(session.packetsLost(), quint64(1));
    QVERIFY(session.packetLossPercent() > 19.0 && session.packetLossPercent() < 21.0);
}

void TestRtpSession::handlesWraparound()
{
    RtpSession session;
    QVERIFY(session.feedPacket(buildRtp(96, 65534, 0, 9)));
    QVERIFY(session.feedPacket(buildRtp(96, 65535, 3000, 9)));
    QVERIFY(session.feedPacket(buildRtp(96, 0, 6000, 9)));
    QVERIFY(session.feedPacket(buildRtp(96, 1, 9000, 9)));
    QCOMPARE(session.packetsLost(), quint64(0));
    QCOMPARE(session.packetsReceived(), quint64(4));
}

void TestRtpSession::duplicatesNotDoubleCounted()
{
    RtpSession session;
    QVERIFY(session.feedPacket(buildRtp(96, 10, 0, 11)));
    QVERIFY(session.feedPacket(buildRtp(96, 10, 0, 11))); // 完全重复
    QVERIFY(session.feedPacket(buildRtp(96, 11, 3000, 11)));
    // 重复包仍透出（上层数据完整性优先），但统计不膨胀
    QCOMPARE(session.packetsReceived(), quint64(3));
    // expected = 10..11 共 2，received 统计只有 2（重复不计）→ lost 0
    QCOMPARE(session.packetsLost(), quint64(0));
}

void TestRtpSession::bitrateWindow()
{
    RtpSession session;
    QVERIFY(session.feedPacket(buildRtp(96, 1, 0, 13, false,
                                        QByteArray(1000, '\x55'))));
    // 刚喂包：码率 = 1032 字节 * 8 / 1000 ≈ 8 kbps
    const int kbps = session.bitrateKbps();
    QVERIFY(kbps > 0);
    QTest::qWait(1100); // 滑出 1s 窗
    QCOMPARE(session.bitrateKbps(), 0);
}

void TestRtpSession::rtcpDemuxedFromRtp()
{
    RtpSession session;
    QSignalSpy rtpSpy(&session, &RtpSession::payloadReceived);
    QSignalSpy rtcpSpy(&session, &RtpSession::rtcpReceived);

    QVERIFY(session.feedPacket(buildRtp(96, 1, 0, 21)));
    QVERIFY(session.feedPacket(buildRtcpSdeS()));
    QVERIFY(session.feedPacket(buildRtp(96, 2, 3000, 21)));
    QCOMPARE(rtpSpy.count(), 2);
    QCOMPARE(rtcpSpy.count(), 1);
    QCOMPARE(rtcpSpy.first().at(0).toInt(), 202);
    QCOMPARE(session.packetsReceived(), quint64(2)); // RTCP 不计入 RTP 包数
}

void TestRtpSession::resetClearsEverything()
{
    RtpSession session;
    QVERIFY(session.feedPacket(buildRtp(96, 1, 0, 31)));
    session.resetStats();
    QCOMPARE(session.packetsReceived(), quint64(0));
    QCOMPARE(session.packetsLost(), quint64(0));
    QCOMPARE(session.packetLossPercent(), -1.0);
    QVERIFY(!session.hasStream());
}
