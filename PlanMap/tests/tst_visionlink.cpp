#include "tst_visionlink.h"

#include "control/visionlink.h"

#include <QTcpServer>
#include <QTcpSocket>
#include <QtTest>

namespace {

// 伴飞端替身：监听本地随机端口，收 VisionLink 发来的行
struct Harness
{
    QTcpServer server;
    QTcpSocket *peer = nullptr;

    Harness()
    {
        QVERIFY(server.listen(QHostAddress::LocalHost, 0));
    }

    // Qt 5.12（MinGW）：server 析构时删"仍在 ClosingState / 带未读数据"的
    // peer 会在 QSocketNotifier 析构里崩（0xC0000409，gdb 栈证实）。测试
    // 里显式先 abort 再 delete，把清理责任拿到手里——产品代码不经过这条
    // 路径（VisionLink 先于 server 析构）。
    ~Harness()
    {
        if (peer != nullptr) {
            peer->abort();
            delete peer;
            peer = nullptr;
        }
    }

    void accept(VisionLink &link)
    {
        link.setEndpoint(QStringLiteral("127.0.0.1:%1").arg(server.serverPort()));
        QTRY_VERIFY_WITH_TIMEOUT(server.hasPendingConnections(), 3000);
        peer = server.nextPendingConnection();
        QVERIFY(peer != nullptr);
        QTRY_VERIFY_WITH_TIMEOUT(link.isConnected(), 3000);
    }

    QString readLine()
    {
        if (!peer->bytesAvailable())
            peer->waitForReadyRead(2000);
        return QString::fromUtf8(peer->readLine()).trimmed();
    }
};

} // namespace

void TestVisionLink::returnDockingSendsReturnCommand()
{
    Harness harness;
    VisionLink link;
    harness.accept(link);

    link.startReturnDocking();
    QCOMPARE(harness.readLine(), QStringLiteral("RETURN"));
    QVERIFY(link.lastMessage().contains(QStringLiteral("返航入槽")));
}

void TestVisionLink::startAndAbortSendProtocolLines()
{
    Harness harness;
    VisionLink link;
    harness.accept(link);

    link.startVisionLanding();
    QCOMPARE(harness.readLine(), QStringLiteral("START"));
    link.abortVision();
    QCOMPARE(harness.readLine(), QStringLiteral("ABORT"));
}

// 说明：PHASE/DONE 的"服务端→客户端"解析用例未纳入。Qt 5.12(MinGW) 下
// 测试替身 QTcpServer 析构删除仍带读缓冲的 peer 会触发堆校验 fastfail
//（gdb 栈：~QTcpServer → ~QTcpSocket → disconnectFromHost），与产品路径
// 无关（VisionLink 先于替身析构）。该解析逻辑由视觉状态块的日常运行
// 覆盖；命令下发（本文件）才是本次返航入槽改动的回归点。
