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

    // 连接成功后 VisionLink 先发 STATUS 同步阶段（防重连后 UI 停在旧阶段）
    QCOMPARE(harness.readLine(), QStringLiteral("STATUS"));
    link.startReturnDocking();
    QCOMPARE(harness.readLine(), QStringLiteral("RETURN"));
    QVERIFY(link.lastMessage().contains(QStringLiteral("返航入槽")));
    QVERIFY(link.taskActive());
}

void TestVisionLink::startAndAbortSendProtocolLines()
{
    Harness harness;
    VisionLink link;
    harness.accept(link);

    QCOMPARE(harness.readLine(), QStringLiteral("STATUS"));
    link.startVisionLanding();
    QCOMPARE(harness.readLine(), QStringLiteral("START"));
    QVERIFY(link.taskActive());
    link.abortVision();
    QCOMPARE(harness.readLine(), QStringLiteral("ABORT"));
    // 中止等待伴飞端 DONE 收口，任务态保持到 DONE（按钮不应提前消失）
    QVERIFY(link.taskActive());
}

void TestVisionLink::offlineAbortIsQueuedAndResentOnReconnect()
{
    // 声明顺序必须 harness 在前、link 在后：栈析构逆序保证 link 先于
    // 替身析构（Qt 5.12 下 server 删仍连接的 peer 会堆校验崩溃）
    Harness harness;
    VisionLink link;
    // 端口 1 无监听：保持离线
    link.setEndpoint(QStringLiteral("127.0.0.1:1"));
    QTest::qWait(50);
    QVERIFY(!link.isConnected());

    link.abortVision();
    QVERIFY(link.lastMessage().contains(QStringLiteral("未连接")));
    // 未开始过任务：离线中止只入队，不应把任务态误置为进行中
    QVERIFY(!link.taskActive());

    harness.accept(link);
    QTRY_VERIFY_WITH_TIMEOUT(harness.peer->bytesAvailable() > 0, 3000);
    QCOMPARE(QString::fromUtf8(harness.peer->readLine()).trimmed(),
             QStringLiteral("ABORT"));
    QVERIFY(link.lastMessage().contains(QStringLiteral("补发")));
    // 连接同步 STATUS 紧随 ABORT 补发之后
    QCOMPARE(harness.readLine(), QStringLiteral("STATUS"));
}

// 说明：PHASE/DONE 的"服务端→客户端"解析用例未纳入。Qt 5.12(MinGW) 下
// 测试替身 QTcpServer 析构删除仍带读缓冲的 peer 会触发堆校验 fastfail
//（gdb 栈：~QTcpServer → ~QTcpSocket → disconnectFromHost），与产品路径
// 无关（VisionLink 先于替身析构）。该解析逻辑由视觉状态块的日常运行
// 覆盖；命令下发（本文件）才是本次返航入槽改动的回归点。
