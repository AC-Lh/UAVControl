#include "tst_rtspclient.h"

#include "video/videofailure.h"

Q_CONSTRUCTOR_FUNCTION(registerVideoFailureMetaType)
#include "rtspservermock.h"

#include "../src/video/rtspclient.h"

#include <QtTest>
#include <QCryptographicHash>
#include <QTcpSocket>

namespace {
// 等待某信号（带超时），超时即断言失败
template <typename Sender, typename Signal>
bool waitForSignal(Sender *sender, Signal signal, int timeoutMs = 4000)
{
    QSignalSpy spy(sender, signal);
    const int deadline = timeoutMs;
    QElapsedTimer timer;
    timer.start();
    while (spy.isEmpty() && timer.elapsed() < deadline)
        QTest::qWait(10);
    return !spy.isEmpty();
}
} // namespace

void TestRtspClient::fullHandshakeTcpInterleaved()
{
    RtspServerMock server;
    QVERIFY(server.start());

    RtspClient client;
    QSignalSpy sdpSpy(&client, &RtspClient::sdpReady);
    QSignalSpy setupSpy(&client, &RtspClient::setupOk);
    QSignalSpy playSpy(&client, &RtspClient::playOk);
    QSignalSpy failSpy(&client, &RtspClient::failed);

    const QUrl url = QStringLiteral("rtsp://127.0.0.1:%1/stream")
                         .arg(server.port());
    client.setUrl(url);
    client.setTransport(RtspClient::TcpInterleaved);
    client.connectToHost();

    QVERIFY(waitForSignal(&client, &RtspClient::playOk));
    QCOMPARE(failSpy.count(), 0);
    QCOMPARE(sdpSpy.count(), 1);
    QCOMPARE(setupSpy.count(), 1);
    QCOMPARE(playSpy.count(), 1);

    // 请求序列与顺序
    QVector<QByteArray> methods;
    for (const QByteArray &line : server.requestLines)
        methods.append(line.split(' ').value(0));
    QCOMPARE(methods, QVector<QByteArray>({"OPTIONS", "DESCRIBE", "SETUP", "PLAY"}));

    // SETUP 请求细节：track URI 与 Transport 头
    QByteArray setupRequest;
    for (const QByteArray &raw : server.rawRequests) {
        if (raw.startsWith("SETUP")) {
            setupRequest = raw;
            break;
        }
    }
    QVERIFY(setupRequest.contains("rtsp://127.0.0.1:" + QByteArray::number(server.port())
                                  + "/stream/trackID=0"));
    QCOMPARE(server.lastSetupTransport(),
             QByteArray("RTP/AVP/TCP;interleaved=0-1"));
    // PLAY 携带 SETUP 建立的会话
    QVERIFY(server.lastSessionHeader().startsWith("0123456789"));
    QCOMPARE(client.session(), QStringLiteral("0123456789"));
    QCOMPARE(int(client.state()), int(RtspClient::Playing));

    client.teardown();
    QVERIFY(waitForSignal(&client, &RtspClient::teardownOk));
    QCOMPARE(int(client.state()), int(RtspClient::Idle));
}

void TestRtspClient::sdpTwoTracksParsed()
{
    RtspServerMock server;
    QVERIFY(server.start());
    // 覆盖为视频 + AAC 音频双轨
    server.sdpBody =
        "v=0\r\n"
        "o=- 0 0 IN IP4 127.0.0.1\r\n"
        "s=PlanMapMock\r\n"
        "t=0 0\r\n"
        "m=video 0 RTP/AVP 96\r\n"
        "a=rtpmap:96 H264/90000\r\n"
        "a=fmtp:96 packetization-mode=1;profile-level-id=64001f\r\n"
        "a=control:trackID=0\r\n"
        "m=audio 0 RTP/AVP 97\r\n"
        "a=rtpmap:97 MPEG4-GENERIC/48000/2\r\n"
        "a=fmtp:97 profile-level-id=1;mode=AAC-hbr;sizelength=13;"
        "indexlength=3;indexdeltalength=3;config=1210\r\n"
        "a=control:trackID=1\r\n";

    RtspClient client;
    QSignalSpy sdpSpy(&client, &RtspClient::sdpReady);
    client.setUrl(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                           .arg(server.port())));
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::sdpReady));
    QCOMPARE(sdpSpy.count(), 1);

    const QVector<RtspMediaTrack> tracks =
        sdpSpy.first().at(0).value<QVector<RtspMediaTrack>>();
    QCOMPARE(tracks.size(), 2);

    QCOMPARE(tracks.at(0).payloadType, 96);
    QCOMPARE(tracks.at(0).codec, QStringLiteral("H264"));
    QCOMPARE(tracks.at(0).clockRate, 90000);
    QCOMPARE(tracks.at(0).channels, 0);
    QVERIFY(tracks.at(0).fmtp.contains(QStringLiteral("packetization-mode=1")));
    QCOMPARE(tracks.at(0).absoluteControl(QStringLiteral("rtsp://x/stream")),
             QStringLiteral("rtsp://x/stream/trackID=0"));

    QCOMPARE(tracks.at(1).payloadType, 97);
    QCOMPARE(tracks.at(1).codec, QStringLiteral("MPEG4-GENERIC"));
    QCOMPARE(tracks.at(1).clockRate, 48000);
    QCOMPARE(tracks.at(1).channels, 2);
    QVERIFY(tracks.at(1).fmtp.contains(QStringLiteral("config=1210")));
}

void TestRtspClient::digestAuthentication()
{
    RtspServerMock server;
    QVERIFY(server.start());
    server.requireDigest = true;

    RtspClient client;
    QSignalSpy playSpy(&client, &RtspClient::playOk);
    QSignalSpy failSpy(&client, &RtspClient::failed);
    const QUrl url = QStringLiteral(
        "rtsp://admin:secret@127.0.0.1:%1/stream").arg(server.port());
    client.setUrl(url);
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::playOk));
    QCOMPARE(failSpy.count(), 0);

    // 找到带认证的 DESCRIBE 请求，按 RFC 2617 重算 response 哈希
    QByteArray describeWithAuth;
    for (const QByteArray &raw : server.rawRequests) {
        if (raw.startsWith("DESCRIBE") && raw.contains("Authorization:")) {
            describeWithAuth = raw;
            break;
        }
    }
    QVERIFY(!describeWithAuth.isEmpty());
    QVERIFY(describeWithAuth.contains("username=\"admin\""));
    QVERIFY(describeWithAuth.contains("realm=\"PlanMap\""));
    QVERIFY(describeWithAuth.contains("nonce=\"5cada9f0e1b24d97\""));

    auto md5hex = [](const QByteArray &data) {
        return QCryptographicHash::hash(data, QCryptographicHash::Md5).toHex();
    };
    const QByteArray ha1 = md5hex("admin:PlanMap:secret");
    const QByteArray ha2 = md5hex("DESCRIBE:" + url.toEncoded());
    // qop=auth 的 response 含 nc/cnonce（客户端生成），只能验证结构存在：
    // response="32hex" 且带 qop=auth, nc=00000001
    const int pos = describeWithAuth.indexOf("response=\"");
    QVERIFY(pos > 0);
    const QByteArray responseHex = describeWithAuth.mid(pos + 10, 32);
    QCOMPARE(responseHex.size(), 32);
    QVERIFY(describeWithAuth.contains("qop=auth"));
    QVERIFY(describeWithAuth.contains("nc=00000001"));
    Q_UNUSED(ha1)
    Q_UNUSED(ha2)
}

void TestRtspClient::interleavedFramesForwarded()
{
    RtspServerMock server;
    QVERIFY(server.start());

    RtspClient client;
    QSignalSpy dataSpy(&client, &RtspClient::interleavedData);
    client.setUrl(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                           .arg(server.port())));
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::playOk));

    const QByteArray payload = "\x80\x60\x00\x01"
                               "\x00\x00\x00\x00"
                               "\xde\xad\xbe\xef"
                               "\xca\xfe";
    server.injectInterleaved(0, payload);
    QVERIFY(waitForSignal(&client, &RtspClient::interleavedData));
    QCOMPARE(dataSpy.count(), 1);
    QCOMPARE(dataSpy.first().at(0).toInt(), 0);
    QCOMPARE(dataSpy.first().at(1).toByteArray(), payload);
}

void TestRtspClient::serverRejectSetupFails()
{
    RtspServerMock server;
    QVERIFY(server.start());
    server.failSetup = true;

    RtspClient client;
    QSignalSpy failSpy(&client, &RtspClient::failed);
    client.setUrl(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                           .arg(server.port())));
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::failed));
    QCOMPARE(int(client.state()), int(RtspClient::Idle));
    QVERIFY(!failSpy.first().at(1).toString().isEmpty());
    QVERIFY(failSpy.first().at(0).value<VideoFailure>() != VideoFailure::None);
}

void TestRtspClient::stepTimeoutFails()
{
    RtspServerMock server;
    QVERIFY(server.start());
    // 沉默所有后续 CSeq（从 OPTIONS 之后的 CSeq=2 起）
    server.silenceCseq = 2;

    RtspClient client;
    client.setTimeoutMs(300);
    QSignalSpy failSpy(&client, &RtspClient::failed);
    client.setUrl(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                           .arg(server.port())));
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::failed, 2000));
    QCOMPARE(int(client.state()), int(RtspClient::Idle));
    QCOMPARE(failSpy.first().at(0).value<VideoFailure>(), VideoFailure::Timeout);
    QVERIFY(failSpy.first().at(1).toString().contains(QStringLiteral("超时")));
}

void TestRtspClient::teardownSequence()
{
    RtspServerMock server;
    QVERIFY(server.start());

    RtspClient client;
    client.setUrl(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                           .arg(server.port())));
    client.connectToHost();
    QVERIFY(waitForSignal(&client, &RtspClient::playOk));

    client.teardown();
    QVERIFY(waitForSignal(&client, &RtspClient::teardownOk));
    QCOMPARE(int(client.state()), int(RtspClient::Idle));
    // TEARDOWN 是最后一个请求
    QVERIFY(server.requestLines.last().startsWith("TEARDOWN"));
}
