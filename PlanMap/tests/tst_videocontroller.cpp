#include "tst_videocontroller.h"
#include "rtspservermock.h"

#include "../src/video/videocontroller.h"
#include "../src/video/srtreceiver.h"

#include <QtTest>
#include <QHostAddress>
#include <QUrlQuery>

namespace {
// 构造最小 H264 RTP 包（STAP-A 包装两个假 NALU，marker=1）
QByteArray buildH264FrameRtp(quint16 seq, quint32 ts, const QByteArray &nalu)
{
    QByteArray p;
    p.append(char(0x80)); p.append(char(96)); // V2, PT96
    p.append(char((seq >> 8) & 0xFF)); p.append(char(seq & 0xFF));
    p.append(char((ts >> 24) & 0xFF)); p.append(char((ts >> 16) & 0xFF));
    p.append(char((ts >> 8) & 0xFF)); p.append(char(ts & 0xFF));
    p.append(char(0x00)); p.append(char(0x00));
    p.append(char(0x00)); p.append(char(0x01)); // SSRC
    // STAP-A：size + NALU
    p.append(char(0x78));
    p.append(char(0)); p.append(char(nalu.size()));
    p.append(nalu);
    return p;
}
} // namespace

void TestVideoController::handshakeAndMetricsOverTcp()
{
    RtspServerMock server;
    QVERIFY(server.start());

    VideoController controller;
    QSignalSpy stateSpy(&controller, &VideoController::stateChanged);
    QSignalSpy logSpy(&controller, &VideoController::logMessage);
    QSignalSpy frameSpy(&controller, &VideoController::videoFrameDecoded);

    controller.setTransportText(QStringLiteral("tcp"));
    controller.start(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                              .arg(server.port())));

    // 握手完成后：协议栈在线（rtpActive 起来需要至少一个 RTP 包）
    QTRY_VERIFY_WITH_TIMEOUT(
        controller.statusText().contains(QStringLiteral("等待画面"))
            || controller.statusText().contains(QStringLiteral("已连接"))
            || controller.statusText().contains(QStringLiteral("解码库")),
        4000);

    // 注入 5 帧 RTP（NALU 填 500B 保证码率整数位可测；解码端会失败，
    // 但传输统计必须真实）。Windows 上 socket 通知按批到达，逐包
    // QTRY 等待（qWait 固定间隔会观察到两包一组的假丢包）。
    for (quint16 i = 0; i < 5; ++i) {
        server.injectInterleaved(0, buildH264FrameRtp(
                                        i, quint32(i) * 3000,
                                        QByteArray(500, '\x65')));
        QTRY_COMPARE_WITH_TIMEOUT(quint64(controller.packetsReceived()),
                                  quint64(i + 1), 1000);
    }
    QTRY_VERIFY_WITH_TIMEOUT(controller.bitrateKbps() > 0, 2000);
    QCOMPARE(controller.packetLossPercent(), 0.0);
    QVERIFY(logSpy.count() >= 4); // RTSP 协议日志已透出

    controller.stop();
    QCOMPARE(controller.streaming(), false);
    QCOMPARE(controller.statusText(), QStringLiteral("未连接"));
    Q_UNUSED(frameSpy)
    Q_UNUSED(stateSpy)
}

void TestVideoController::reconnectAfterDrop()
{
    RtspServerMock server;
    QVERIFY(server.start());

    VideoController controller;
    controller.setTransportText(QStringLiteral("tcp"));
    controller.start(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                              .arg(server.port())));
    QTRY_VERIFY_WITH_TIMEOUT(
        controller.statusText().contains(QStringLiteral("等待画面"))
            || controller.statusText().contains(QStringLiteral("已连接"))
            || controller.statusText().contains(QStringLiteral("解码库")),
        4000);
    const int connectionsAfterFirst = server.connectionCount();
    QVERIFY(connectionsAfterFirst >= 1);

    // 服务器断开 → 检测到 → 进入重连态
    server.closeClient();
    QTRY_VERIFY_WITH_TIMEOUT(
        controller.statusText().contains(QStringLiteral("重连中")), 4000);

    // 退避 2s 后第二次连接（mock 持续监听，自动接受）
    QTRY_VERIFY_WITH_TIMEOUT(server.connectionCount() >= connectionsAfterFirst + 1,
                             6000);
    // 重连成功后退避归零、状态恢复
    QTRY_VERIFY_WITH_TIMEOUT(
        controller.statusText().contains(QStringLiteral("等待画面"))
            || controller.statusText().contains(QStringLiteral("已连接"))
            || controller.statusText().contains(QStringLiteral("解码库")),
        4000);
    QCOMPARE(controller.frameCount(), 0); // 无真实视频解码，帧数保持 0

    controller.stop();
}

void TestVideoController::nonRtspUrlRejected()
{
    VideoController controller;
    QSignalSpy stateSpy(&controller, &VideoController::stateChanged);
    controller.start(QUrl(QStringLiteral("http://127.0.0.1:8080/x")));
    QCOMPARE(controller.statusText(),
             QStringLiteral("地址无效（需要 rtsp:// / srt:// / udp://...）"));
    QVERIFY(stateSpy.count() >= 1);
}

// udp:// 是裸 UDP MPEG-TS 直收（SrtReceiver 的 FFmpeg 通道），不是 RTSP：
// 曾经 start() 只判 isSrt，udp:// 会掉进 RTSP 客户端路径而永远连不上。
void TestVideoController::udpUrlUsesDirectReceiver()
{
    VideoController controller;
    controller.start(QUrl(QStringLiteral("udp://@:45451")));
    QCOMPARE(controller.statusText(), QStringLiteral("等待画面…"));
    controller.stop();
}

// ER-02：失败分类由 C++ 单点给出，QML 只按 kind 展示建议。
// 这里只锚定不依赖网络/FFmpeg 的 url 与 stop 归零路径。
void TestVideoController::failureKindClassifiedFromStatus()
{
    VideoController controller;
    controller.start(QUrl(QStringLiteral("http://127.0.0.1:8080/x")));
    QCOMPARE(controller.failureKind(), QStringLiteral("url"));
    QVERIFY(controller.failureHint().contains(QStringLiteral("rtsp://")));
    controller.stop();
    QCOMPARE(controller.failureKind(), QStringLiteral("none"));
    QVERIFY(controller.failureHint().isEmpty());
}

void TestVideoController::transportPropertyNotifies()
{
    VideoController controller;
    QSignalSpy spy(&controller, &VideoController::transportChanged);
    QCOMPARE(controller.transportText(), QStringLiteral("tcp"));

    controller.setTransportText(QStringLiteral("udp"));
    QCOMPARE(spy.count(), 1);
    QCOMPARE(controller.transportText(), QStringLiteral("udp"));

    // 同值重复设置不得重复通知：QML 绑定重算不应被无变化写入抖动
    controller.setTransportText(QStringLiteral("udp"));
    QCOMPARE(spy.count(), 1);
}


void TestVideoController::stopDisablesReconnect()
{
    RtspServerMock server;
    QVERIFY(server.start());

    VideoController controller;
    controller.setTransportText(QStringLiteral("tcp"));
    controller.start(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                              .arg(server.port())));
    QTRY_VERIFY_WITH_TIMEOUT(
        controller.statusText().contains(QStringLiteral("等待画面"))
            || controller.statusText().contains(QStringLiteral("已连接"))
            || controller.statusText().contains(QStringLiteral("解码库")),
        4000);

    controller.stop();
    const int connectionsBefore = server.connectionCount();
    QTest::qWait(2200); // 越过首次退避窗口（2s）
    QCOMPARE(server.connectionCount(), connectionsBefore); // 无新连接
}

void TestVideoController::h264SeiStampExtraction()
{
    const QByteArray uuid("PLMAP-H264-TS-01");
    const QByteArray digits("1234567890123");
    const QByteArray payload = uuid + digits;
    auto startCode = QByteArray("\x00\x00\x00\x01", 4);

    QByteArray sei;
    sei += startCode;
    sei.append(char(0x06));                 // SEI
    sei.append(char(0x05));                 // user_data_unregistered
    sei.append(char(payload.size()));
    sei += payload;
    sei.append(char(0x80));                 // rbsp trailing

    // SPS → SEI → IDR，模拟 Pi 的访问单元顺序
    QByteArray frame;
    frame += startCode;
    frame.append(char(0x67));
    frame.append("\x42\x00\x1e", 3);
    frame += sei;
    frame += startCode;
    frame.append(char(0x65));
    frame.append("abc", 3);

    QCOMPARE(h264SeiStampNs(
                 reinterpret_cast<const unsigned char *>(frame.constData()),
                 frame.size()),
             qint64(1234567890123));

    // 无 SEI（普通 P 帧）返回 0，不能误把 slice 数据当时间戳
    QByteArray plain;
    plain += startCode;
    plain.append(char(0x65));
    plain.append("abc", 3);
    QCOMPARE(h264SeiStampNs(
                 reinterpret_cast<const unsigned char *>(plain.constData()),
                 plain.size()),
             qint64(0));

    // 三字节起始码同样可解析
    QByteArray shortSc;
    shortSc.append("\x00\x00\x01", 3);
    shortSc.append(sei.mid(4));
    QCOMPARE(h264SeiStampNs(
                 reinterpret_cast<const unsigned char *>(shortSc.constData()),
                 shortSc.size()),
             qint64(1234567890123));
}

void TestVideoController::multicastUrlNormalization()
{
    VideoController controller;

    // 无设备地址：不猜测网卡，URL 保持原样
    const QUrl group(QStringLiteral("udp://@239.255.42.22:57008"));
    const QUrl unchanged = controller.normalizeMulticastUrl(group);
    QCOMPARE(unchanged, group);

    // 显式 localaddr 永远优先，即使配置值已过期也不静默覆盖
    controller.setClockHost(QStringLiteral("192.168.1.20"));
    const QUrl explicitUrl(QStringLiteral(
        "udp://@239.255.42.22:57008?localaddr=192.168.1.102"));
    QCOMPARE(controller.normalizeMulticastUrl(explicitUrl), explicitUrl);

    // 空 host（仿真监听）与单播 UDP 均不补 localaddr
    const QUrl listenAll(QStringLiteral("udp://@:5000"));
    QCOMPARE(controller.normalizeMulticastUrl(listenAll), listenAll);
    const QUrl unicast(QStringLiteral("udp://192.168.1.20:5000"));
    QCOMPARE(controller.normalizeMulticastUrl(unicast), unicast);

    // 同网段选择函数对非法输入安全返回空；真实网卡匹配结果可为空，
    // 但只要非空就必须是本机 IPv4 地址。
    QVERIFY(VideoController::selectLocalForDevice(QStringLiteral("bad-ip")).isEmpty());
    const QString local = VideoController::selectLocalForDevice(
        QStringLiteral("192.168.1.20"));
    if (!local.isEmpty()) {
        const QHostAddress addr(local);
        QVERIFY(!addr.isNull());
        QCOMPARE(addr.protocol(), QAbstractSocket::IPv4Protocol);
    }
}

void TestVideoController::legacyMulticastMigration()
{
    // 这里只校验标准化后的 URL 仍可被 QUrl 正确解析且端口/组地址不变；
    // 字符串迁移规则由 tst_mapqml 对 VideoSource.js 的契约断言守护。
    const QUrl url(QStringLiteral(
        "udp://@239.255.42.22:57008?localaddr=192.168.1.102"));
    QVERIFY(url.isValid());
    QCOMPARE(url.host(), QStringLiteral("239.255.42.22"));
    QCOMPARE(url.port(), 57008);
    QUrlQuery q(url);
    QCOMPARE(q.queryItemValue(QStringLiteral("localaddr")),
             QStringLiteral("192.168.1.102"));
}

void TestVideoController::noFrameTimeoutTextIsPrecise()
{
    // StartupConfig 允许 500~999ms，原整数除法会把它们显示成"0 秒"。
    // 环境变量在构造 VideoController 时读入，退出时由 RAII 恢复。
    struct EnvGuard {
        QByteArray value;
        bool existed;
        ~EnvGuard()
        {
            if (existed)
                qputenv("PLANMAP_NOFRAME_TIMEOUT_MS", value);
            else
                qunsetenv("PLANMAP_NOFRAME_TIMEOUT_MS");
        }
    } guard{ qgetenv("PLANMAP_NOFRAME_TIMEOUT_MS"),
             qEnvironmentVariableIsSet("PLANMAP_NOFRAME_TIMEOUT_MS") };

    // 亚秒阈值（500ms）：不得截断成"0 秒"
    qputenv("PLANMAP_NOFRAME_TIMEOUT_MS", "500");
    {
        RtspServerMock server;
        QVERIFY(server.start());
        VideoController controller;
        controller.start(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                                  .arg(server.port())));
        QTRY_COMPARE_WITH_TIMEOUT(controller.failureKind(),
                                  QStringLiteral("timeout"), 4000);
        QVERIFY(controller.statusText().contains(
            QStringLiteral("图传无画面：0.5 秒未解码出帧")));
        controller.stop();
    }

    // 整秒阈值：保持整数形式，不出现".0"
    qputenv("PLANMAP_NOFRAME_TIMEOUT_MS", "1000");
    {
        RtspServerMock server;
        QVERIFY(server.start());
        VideoController controller;
        controller.start(QUrl(QStringLiteral("rtsp://127.0.0.1:%1/stream")
                                  .arg(server.port())));
        QTRY_COMPARE_WITH_TIMEOUT(controller.failureKind(),
                                  QStringLiteral("timeout"), 4000);
        QVERIFY(controller.statusText().contains(
            QStringLiteral("图传无画面：1 秒未解码出帧")));
        controller.stop();
    }
}
