#include "tst_rtpdepacketizer.h"

#include "../src/video/rtpdepacketizer.h"

#include <QtTest>

namespace {
const QByteArray kStart = QByteArray("\x00\x00\x00\x01", 4);

// H264 NALU：1 字节头 (F0=NRI 3, type 5 IDR) + 载荷
QByteArray naluH264(int type, const QByteArray &body)
{
    return QByteArray(1, char(0x60 | type)) + body;
}

// H265 NALU：2 字节头 (F0 Type<<1 0x28=type20 IDR_W_RADL, LayerId0/TID1) + 载荷
QByteArray naluH265(int type, const QByteArray &body)
{
    const quint8 b0 = quint8((type << 1) & 0x7E);
    const quint8 b1 = 0x01;
    return QByteArray(1, char(b0)) + QByteArray(1, char(b1)) + body;
}
} // namespace

void TestRtpDepacketizer::h264SingleNaluPassThrough()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray nalu = naluH264(5, "\x11\x22\x33");
    d.feed(nalu, true, 100);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(), kStart + nalu);
    QCOMPARE(spy.first().at(1).toUInt(), quint32(100));
}

void TestRtpDepacketizer::h264FuAReassembly()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray body(200, '\x77');
    const QByteArray nalu = naluH264(5, body);

    // FU indicator: NRI 同原 NALU（0x60>>5=3），type=28
    const char indicator = char(0x7C); // F0 | 28
    // FU header: S/E 位 + type 5
    const QByteArray frag1 = QByteArray(1, indicator)
        + QByteArray(1, char(0x80 | 5)) + body.mid(0, 80);
    const QByteArray frag2 = QByteArray(1, indicator)
        + QByteArray(1, char(0x00 | 5)) + body.mid(80, 80);
    const QByteArray frag3 = QByteArray(1, indicator)
        + QByteArray(1, char(0x40 | 5)) + body.mid(160);

    d.feed(frag1, false, 100);
    QCOMPARE(spy.count(), 0);          // 未完成不出帧
    d.feed(frag2, false, 100);
    QCOMPARE(spy.count(), 0);
    d.feed(frag3, true, 100);
    QCOMPARE(spy.count(), 1);
    // 重组 NALU 与原 NALU 完全一致（头重拼）
    QCOMPARE(spy.first().at(0).toByteArray(), kStart + nalu);
}

void TestRtpDepacketizer::h264StapAUnpacked()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray naluA = naluH264(7, "\x67\x42\x00"); // SPS
    const QByteArray naluB = naluH264(8, "\x68\xce\x3c"); // PPS
    QByteArray stapA(1, char(0x78)); // type 24
    stapA.append(char(0)); stapA.append(char(naluA.size()));
    stapA.append(naluA);
    stapA.append(char(0)); stapA.append(char(naluB.size()));
    stapA.append(naluB);
    d.feed(stapA, true, 200);

    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(), kStart + naluA + kStart + naluB);
}

void TestRtpDepacketizer::h265FuReassembly()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H265);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray body(150, '\x33');
    const QByteArray nalu = naluH265(19, body); // type 19 IDR_W_RADL

    // PayloadHdr(type49): ((49<<1)&0x7E)=0x62, layerId/TID 字节 0x01
    const char hdr0 = char(0x62);
    const char hdr1 = char(0x01);
    // FU header（RFC 7798 §4.4.2）= S(1)|E(1)|FuType(6)
    const QByteArray frag1 = QByteArray(1, hdr0) + QByteArray(1, hdr1)
        + QByteArray(1, char(0x80 | 19)) + body.mid(0, 60);
    const QByteArray frag2 = QByteArray(1, hdr0) + QByteArray(1, hdr1)
        + QByteArray(1, char(0x40 | 19)) + body.mid(60);

    d.feed(frag1, false, 300);
    QCOMPARE(spy.count(), 0);
    d.feed(frag2, true, 300);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(), kStart + nalu);
}

void TestRtpDepacketizer::h265ApUnpacked()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H265);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray naluA = naluH265(32, "\x40\x01"); // VPS
    const QByteArray naluB = naluH265(33, "\x42\x01"); // SPS
    QByteArray ap;
    ap.append(char(0x60)); ap.append(char(0x01)); // PayloadHdr type=48
    ap.append(char(0)); ap.append(char(naluA.size()));
    ap.append(naluA);
    ap.append(char(0)); ap.append(char(naluB.size()));
    ap.append(naluB);
    d.feed(ap, true, 400);

    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(), kStart + naluA + kStart + naluB);
}

void TestRtpDepacketizer::aacAuUnpacking()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::AAC);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    // 单 AU：AU-headers-length=16（1 个 16bit 头），size 高 13 位
    const QByteArray auData(100, '\x11');
    QByteArray p;
    p.append(char(0)); p.append(char(16));              // 16 bit 头区
    p.append(char((100 >> 5) & 0xFF));                  // size=100 的 13bit 高位
    p.append(char((100 & 0x1F) << 3));                  // 低 5 位 + index 0
    p.append(auData);
    d.feed(p, true, 500);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(), auData);
    QCOMPARE(spy.first().at(1).toUInt(), quint32(500));

    // 双 AU：头区 32 bit，两个 size
    const QByteArray au1(30, '\x21');
    const QByteArray au2(40, '\x42');
    QByteArray p2;
    p2.append(char(0)); p2.append(char(32));
    p2.append(char((30 >> 5) & 0xFF)); p2.append(char((30 & 0x1F) << 3));
    p2.append(char((40 >> 5) & 0xFF)); p2.append(char((40 & 0x1F) << 3));
    p2.append(au1);
    p2.append(au2);
    d.feed(p2, true, 501);
    QCOMPARE(spy.count(), 3); // 又出 2 帧
    QCOMPARE(spy.at(1).at(0).toByteArray(), au1);
    QCOMPARE(spy.at(2).at(0).toByteArray(), au2);
}

void TestRtpDepacketizer::frameBoundaryRules()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    // 同 timestamp 多 NALU 无 marker：不出帧
    d.feed(naluH264(1, "\x01"), false, 100);
    d.feed(naluH264(1, "\x02"), false, 100);
    QCOMPARE(spy.count(), 0);

    // marker 出帧：两 NALU 同帧
    d.feed(naluH264(1, "\x03"), true, 100);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(),
             kStart + naluH264(1, "\x01") + kStart + naluH264(1, "\x02")
                 + kStart + naluH264(1, "\x03"));

    // 不发 marker 的流：timestamp 变化兜底切帧
    d.feed(naluH264(1, "\x11"), false, 200);
    d.feed(naluH264(1, "\x22"), false, 300); // ts 变 → 上一帧交出
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.at(1).at(0).toByteArray(), kStart + naluH264(1, "\x11"));
    QCOMPARE(spy.at(1).at(1).toUInt(), quint32(200));
}

void TestRtpDepacketizer::spropPreludePrepended()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    // base64("SPS") = U1BT ；base64("PPS") = UFBT（测试用假参数集）
    d.setFmtp(QStringLiteral("packetization-mode=1;sprop-parameter-sets=U1BT,UFBT"));
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray frameNalu = naluH264(5, "\x55");
    d.feed(frameNalu, true, 100);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(),
             kStart + QByteArray("SPS") + kStart + QByteArray("PPS")
                 + kStart + frameNalu);

    // prelude 只前置一次
    d.feed(naluH264(5, "\x66"), true, 200);
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.at(1).at(0).toByteArray(), kStart + naluH264(5, "\x66"));
}

void TestRtpDepacketizer::setFmtpIsIdempotentAcrossReconnect()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    const QString fmtp = QStringLiteral("packetization-mode=1;sprop-parameter-sets=U1BT,UFBT");
    d.setFmtp(fmtp);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);

    const QByteArray first = naluH264(5, "\x55");
    d.feed(first, true, 100);
    QCOMPARE(spy.count(), 1);
    const QByteArray spsPps = kStart + QByteArray("SPS") + kStart + QByteArray("PPS");
    QCOMPARE(spy.at(0).at(0).toByteArray(), spsPps + kStart + first);

    // 同参数集重连（VideoController 复用同一 depacketizer）：prelude 只应有一份
    d.reset();
    d.setFmtp(fmtp);
    const QByteArray second = naluH264(5, "\x66");
    d.feed(second, true, 200);
    QCOMPARE(spy.count(), 2);
    QCOMPARE(spy.at(1).at(0).toByteArray(), spsPps + kStart + second);

    // 新参数集重连：旧 SPS/PPS 不得残留
    d.reset();
    d.setFmtp(QStringLiteral("sprop-parameter-sets=U1BT,UVBT")); // SPS,QPS
    const QByteArray third = naluH264(5, "\x77");
    d.feed(third, true, 300);
    QCOMPARE(spy.count(), 3);
    QCOMPARE(spy.at(2).at(0).toByteArray(),
             kStart + QByteArray("SPS") + kStart + QByteArray("QPS")
                 + kStart + third);

    // H265 三元组同样幂等
    RtpDepacketizer h265;
    h265.setCodec(RtpDepacketizer::H265);
    const QString h265Fmtp = QStringLiteral(
        "sprop-vps=VlBT;sprop-sps=U1BT;sprop-pps=UFBT");
    h265.setFmtp(h265Fmtp);
    h265.setFmtp(h265Fmtp);
    QSignalSpy h265Spy(&h265, &RtpDepacketizer::frameReady);
    const QByteArray h265Nalu = naluH265(19, "\xAA");
    h265.feed(h265Nalu, true, 100);
    QCOMPARE(h265Spy.count(), 1);
    QCOMPARE(h265Spy.at(0).at(0).toByteArray(),
             kStart + QByteArray("VPS") + kStart + QByteArray("SPS")
                 + kStart + QByteArray("PPS") + kStart + h265Nalu);

    // AAC config 也必须随 setFmtp 重建，不与旧流串味
    RtpDepacketizer aac;
    aac.setCodec(RtpDepacketizer::AAC);
    aac.setFmtp(QStringLiteral("config=1190"));
    QCOMPARE(aac.aacConfigHex(), QStringLiteral("1190"));
    aac.setFmtp(QStringLiteral("config=12a0"));
    QCOMPARE(aac.aacConfigHex(), QStringLiteral("12a0"));
    aac.setFmtp(QStringLiteral("profile-level-id=1"));
    QVERIFY(aac.aacConfigHex().isEmpty());
}

void TestRtpDepacketizer::orphanFragmentRecovered()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);
    QSignalSpy badSpy(&d, &RtpDepacketizer::malformed);

    const char indicator = char(0x7C); // FU-A
    // 孤儿续片（无 S 位起始）：丢弃并报 malformed
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(5)) + "\x01", false, 100);
    QCOMPARE(spy.count(), 0);
    QCOMPARE(badSpy.count(), 1);

    // 后续完整 FU-A 不受污染
    const QByteArray body(50, '\x99');
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(0x80 | 5))
               + body.mid(0, 25), false, 200);
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(0x40 | 5))
               + body.mid(25), true, 200);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(),
             kStart + naluH264(5, QByteArray(50, '\x99')));
}

void TestRtpDepacketizer::fragmentOverflowGuarded()
{
    RtpDepacketizer d;
    d.setCodec(RtpDepacketizer::H264);
    QSignalSpy spy(&d, &RtpDepacketizer::frameReady);
    QSignalSpy badSpy(&d, &RtpDepacketizer::malformed);

    // FU-A 起始分片后狂喂续片、永不到 end 位 → 缓冲超限报 malformed 并复位
    const char indicator = char(0x7C);
    const QByteArray chunk(1200, '\x55');
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(0x80 | 5)) + chunk,
           false, 100);
    bool sawMalformed = false;
    for (int i = 0; i < 3000 && !sawMalformed; ++i) {
        const int before = badSpy.count();
        d.feed(QByteArray(1, indicator) + QByteArray(1, char(5)) + chunk,
               false, 100);
        sawMalformed = badSpy.count() > before;
    }
    QVERIFY(sawMalformed);

    // 复位后新流正常重组，不携带旧缓冲残留
    const QByteArray body(40, '\x88');
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(0x80 | 5))
               + body.mid(0, 20), false, 200);
    d.feed(QByteArray(1, indicator) + QByteArray(1, char(0x40 | 5))
               + body.mid(20), true, 200);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.first().at(0).toByteArray(),
             kStart + naluH264(5, QByteArray(40, '\x88')));
}
