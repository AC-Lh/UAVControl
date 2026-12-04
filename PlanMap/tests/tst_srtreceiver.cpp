#include "tst_srtreceiver.h"

#include "video/videofailure.h"

Q_CONSTRUCTOR_FUNCTION(registerVideoFailureMetaType)

#include "../src/video/srtreceiver.h"

#include <QtTest>

void TestSrtReceiver::stopBeforeStartIsSafe()
{
    SrtReceiver r;
    r.stop(); // 未 start 时调用必须无害
    QVERIFY(!r.isRunning());
    r.stop(); // 重复调用同样无害
}

#ifdef HAVE_FFMPEG

void TestSrtReceiver::connectFailureReportsFailed()
{
    SrtReceiver r;
    QSignalSpy failSpy(&r, &SrtReceiver::failed);
    // 指向本机未监听端口：libsrt connect 超时（URL timeout=3s）→ failed
    r.start(QUrl(QStringLiteral("srt://127.0.0.1:1/stream")));
    QTRY_VERIFY_WITH_TIMEOUT(failSpy.count() >= 1, 8000);
    r.stop();
    QCOMPARE(failSpy.first().at(0).value<VideoFailure>(), VideoFailure::Network);
    QVERIFY(failSpy.first().at(1).toString().contains(QStringLiteral("SRT")));
}

#endif // HAVE_FFMPEG
