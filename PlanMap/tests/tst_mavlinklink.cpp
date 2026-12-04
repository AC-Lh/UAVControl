#include "tst_mavlinklink.h"
#include "mavlinkchannel.h"
#include "mavlinklink.h"

#include <QtTest>
#include <QSignalSpy>
#include <QUdpSocket>

namespace {

// 生成一条"飞控发来的"心跳
QByteArray makeVehicleHeartbeat()
{
    mavlink_message_t msg;
    mavlink_msg_heartbeat_pack(1, 1, &msg, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 6 /*RTL*/, 4);
    unsigned char buf[300];
    const uint16_t n = mavlink_msg_to_send_buffer(buf, &msg);
    return QByteArray(reinterpret_cast<const char *>(buf), n);
}

// 从 UDP receiver 连续读数据报、逐字节解析，直到找到 HEARTBEAT。
// 2026-10-22 后 GCS 收到首条飞控心跳会立即主动请求遥测流（流请求
// 报文先于 GCS 心跳发出），首个 datagram 不再保证是心跳——此 helper
// 把两个旧用例从"读一个即断言"迁移为"循环读到目标报文"。
bool readUntilHeartbeat(QUdpSocket &receiver, mavlink_message_t &out)
{
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < 2000) {
        // 手动驱动事件循环：GCS 心跳由 MavlinkLink 内部 QTimer 发送，
        // 阻塞式 waitForReadyRead 会让定时器永不触发（2026-10-22 实测
        // sendsGcsHeartbeatToLearnedPeer 因此 2s 读不到心跳）
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
        while (receiver.hasPendingDatagrams()) {
            QByteArray datagram;
            datagram.resize(static_cast<int>(receiver.pendingDatagramSize()));
            receiver.readDatagram(datagram.data(), datagram.size());
            mavlink_message_t message{};
            mavlink_status_t status{};
            for (const char byte : datagram) {
                if (mavlink_parse_char(MAVLINK_COMM_1,
                                       static_cast<uint8_t>(byte),
                                       &message, &status) == MAVLINK_FRAMING_OK
                    && message.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
                    out = message;
                    return true;
                }
            }
        }
        if (!receiver.hasPendingDatagrams()) {
            QThread::msleep(10);
        }
    }
    return false;
}

} // namespace

void TestMavlinkLink::parsesSingleHeartbeat()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 1);
    const auto msg = spy.at(0).at(0).value<mavlink_message_t>();
    QCOMPARE(static_cast<int>(msg.msgid), static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    QCOMPARE(static_cast<int>(msg.sysid), 1);

    mavlink_heartbeat_t hb;
    mavlink_msg_heartbeat_decode(&msg, &hb);
    QCOMPARE(static_cast<int>(hb.custom_mode), 6);
}

void TestMavlinkLink::ignoresGarbageWithoutCountingAMessage()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    link.handleDatagram(QByteArray("not a mavlink frame at all"),
                        QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 0);
}

void TestMavlinkLink::parsesByteByByteDelivery()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    const QByteArray frame = makeVehicleHeartbeat();
    // UDP 不保证一次收到完整报文：逐字节喂，解析器必须能拼回来
    for (int i = 0; i < frame.size(); ++i) {
        link.handleDatagram(frame.mid(i, 1), QHostAddress::LocalHost, 40000);
    }

    QCOMPARE(spy.count(), 1);
}

void TestMavlinkLink::parsesTwoMessagesInOneDatagram()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    // 两个报文粘在一个数据报里
    link.handleDatagram(makeVehicleHeartbeat() + makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 2);
}

void TestMavlinkLink::countsDroppedFramesOnBadCrc()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    QByteArray frame = makeVehicleHeartbeat();
    frame[frame.size() - 1] = static_cast<char>(frame.at(frame.size() - 1) ^ 0xFF); // 破坏 CRC
    link.handleDatagram(frame, QHostAddress::LocalHost, 40000);

    QCOMPARE(spy.count(), 0);
    QCOMPARE(link.packetsDropped(), 1ULL);
    QCOMPARE(link.packetsReceived(), 0ULL);
}

void TestMavlinkLink::heartbeatMakesLinkConnected()
{
    MavlinkLink link;
    link.setHeartbeatTimeoutMs(50);
    QVERIFY(link.start(0));

    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);

    QCOMPARE(link.linkState(), MavlinkLink::Connected);
    link.stop();
}

void TestMavlinkLink::linkGoesLostAfterHeartbeatTimeout()
{
    MavlinkLink link;
    link.setHeartbeatTimeoutMs(30);
    QVERIFY(link.start(0));
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost, 40000);
    QCOMPARE(link.linkState(), MavlinkLink::Connected);

    QTRY_COMPARE_WITH_TIMEOUT(link.linkState(), MavlinkLink::Lost, 500);
    link.stop();
}

void TestMavlinkLink::sendsGcsHeartbeatToLearnedPeer()
{
    QUdpSocket receiver;
    QVERIFY(receiver.bind(QHostAddress(QHostAddress::LocalHost),
                          static_cast<quint16>(0)));

    MavlinkLink link;
    link.setHeartbeatIntervalMs(20);
    QVERIFY(link.start(0));
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost,
                        receiver.localPort());

    // 首个 datagram 可能是流请求报文，循环读到 GCS 心跳（见 helper 注释）
    mavlink_message_t message{};
    QVERIFY(readUntilHeartbeat(receiver, message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    QCOMPARE(static_cast<int>(message.sysid), 255);
    QCOMPARE(static_cast<int>(message.compid), 190);
    link.stop();
}

void TestMavlinkLink::sendsMessageToLearnedPeer()
{
    QUdpSocket receiver;
    QVERIFY(receiver.bind(QHostAddress(QHostAddress::LocalHost),
                          static_cast<quint16>(0)));

    MavlinkLink link;
    QVERIFY(link.start(0));
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost,
                        receiver.localPort());

    mavlink_message_t outbound{};
    mavlink_msg_heartbeat_pack(255, 190, &outbound,
                               MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID,
                               0, 0, 0);
    QVERIFY(link.sendMessage(outbound));

    // 心跳后已有流请求报文在途，循环读到我们刚发的 outbound 心跳
    mavlink_message_t received{};
    QVERIFY(readUntilHeartbeat(receiver, received));
    QCOMPARE(static_cast<int>(received.msgid),
             static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    link.stop();
}

void TestMavlinkLink::sendMessageFailsWithoutLearnedPeer()
{
    MavlinkLink link;
    QVERIFY(link.start(0));

    mavlink_message_t outbound{};
    mavlink_msg_heartbeat_pack(255, 190, &outbound,
                               MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID,
                               0, 0, 0);

    QVERIFY(!link.sendMessage(outbound));
    link.stop();
}

// 锁定对端后：配置源正常收包，同机异端口的外来源被丢弃——
// 不解析、不计入 received、不抢占 peer（指令目标保持配置值）
void TestMavlinkLink::lockedPeerRejectsForeignSources()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.setLockedPeer(QHostAddress::LocalHost, 41000);

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 41000);
    QCOMPARE(spy.count(), 1);

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 42000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 1ULL);
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:41000"));

    // 外来源的垃圾数据同样被丢弃（不触发解析与计数路径）
    link.handleDatagram(QByteArray("not a mavlink frame at all"),
                        QHostAddress::LocalHost, 42000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 2ULL);
    QCOMPARE(link.packetsReceived(), 1ULL);
}

// 来源白名单（2026-10-29 评审【中】项）：非空清单限定"谁有资格建链"——
// 清单内来源照常学习 peer 并收包，清单外来源丢弃计入 packetsRejected；
// 空清单回自动学习语义（SITL 对接便利，现状不收紧）
void TestMavlinkLink::whitelistRejectsUnlistedSources()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.setAllowedPeers(QStringList{QStringLiteral("192.168.1.20")});

    // 清单内来源：照常学习 peer、报文进入解析
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress(QStringLiteral("192.168.1.20")), 41000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 0ULL);
    QVERIFY(link.peerText().startsWith(QStringLiteral("192.168.1.20:")));

    // 清单外来源：丢弃（不解析、不学习 peer、不产生消息）
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 42000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 1ULL);

    // 清空白名单 = 自动学习：此前被拒的来源恢复接受
    link.setAllowedPeers(QStringList());
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 42000);
    QCOMPARE(spy.count(), 2);
    QCOMPARE(link.packetsRejected(), 1ULL);
}

// 无效地址项被忽略：白名单行为与仅含有效项时一致
void TestMavlinkLink::whitelistIgnoresInvalidEntries()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.setAllowedPeers(QStringList{QStringLiteral("not-an-ip"),
                                     QStringLiteral("192.168.1.20")});

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress(QStringLiteral("192.168.1.20")), 41000);
    QCOMPARE(spy.count(), 1);
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 42000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 1ULL);
}

// 锁定模式优先于白名单：MAVLINK_PEER 已把来源收敛到单一地址（白名单
// 的严格子集），锁定判定先于白名单执行——清单内但非锁定源照样被拒
void TestMavlinkLink::lockedPeerTakesPrecedenceOverWhitelist()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.setLockedPeer(QHostAddress::LocalHost, 41000);
    link.setAllowedPeers(QStringList{QStringLiteral("192.168.1.20")});

    // 白名单内但非锁定源：拒绝（锁定优先）
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress(QStringLiteral("192.168.1.20")), 41000);
    QCOMPARE(spy.count(), 0);
    QCOMPARE(link.packetsRejected(), 1ULL);

    // 锁定源：接受
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 41000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 1ULL);
}

// stop() 清除锁定：重新 start 后回到自动学习语义（SITL 兼容）
void TestMavlinkLink::stopClearsPeerLock()
{
    MavlinkLink link;
    link.setLockedPeer(QHostAddress::LocalHost, 41000);
    link.stop();
    QVERIFY(!link.peerText().contains(QStringLiteral("41000")));

    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 43000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:43000"));
}

// 仅按 IP 锁定（port=0）：同 IP 任意源端口放行（SITL/mavlink-routerd 源端口
// 是临时的，重启即变），端口从首包学习；其它 IP 一律拒绝
void TestMavlinkLink::ipOnlyLockAcceptsAnySourcePortFromSameHost()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.setLockedPeer(QHostAddress::LocalHost, 0);

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 44000);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:44000"));

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 44001);
    QCOMPARE(spy.count(), 2);

    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress(QHostAddress::LocalHostIPv6), 44000);
    QCOMPARE(spy.count(), 2);
    QCOMPARE(link.packetsRejected(), 1ULL);
}

// MAVLINK_PEER 环境变量经 start()->applyConfiguredPeer() 生效为锁定语义
void TestMavlinkLink::mavlinkPeerEnvVarLocksPeer()
{
    qputenv("MAVLINK_PEER", "127.0.0.1:45123");
    MavlinkLink link;
    QVERIFY(link.start(0));
    qputenv("MAVLINK_PEER", ""); // 立刻清理，避免污染同进程后续用例

    // ip:port 形态：预配置指令目标，无需等待首包
    QCOMPARE(link.peerText(), QStringLiteral("127.0.0.1:45123"));

    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 45123);
    QCOMPARE(spy.count(), 1);
    link.handleDatagram(makeVehicleHeartbeat(),
                        QHostAddress::LocalHost, 45999);
    QCOMPARE(spy.count(), 1);
    QCOMPARE(link.packetsRejected(), 1ULL);
    link.stop();
}

// 串口路径的字节流解析（feedBytes 复用层）：readAll 到手的段不保证
// 帧完整——半帧喂入后续帧接上，解析器必须跨段拼回（不开真实 COM 口，
// 与 handleDatagram 逐字节用例同一手法的字节流面）
void TestMavlinkLink::serialByteStreamFeedsParser()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);
    QCOMPARE(link.transport(), MavlinkLink::Udp);

    const QByteArray frame = makeVehicleHeartbeat();
    // 模拟串口分批到达：前半帧 + 后半帧 + 下一帧粘尾
    link.feedBytes(frame.left(frame.size() / 2));
    QCOMPARE(spy.count(), 0);
    link.feedBytes(frame.mid(frame.size() / 2) + frame);
    QCOMPARE(spy.count(), 2);

    const auto msg = spy.at(0).at(0).value<mavlink_message_t>();
    QCOMPARE(static_cast<int>(msg.msgid),
             static_cast<int>(MAVLINK_MSG_ID_HEARTBEAT));
    // 心跳判定与状态机同 UDP：未 start 也能由 feedBytes 直达 Connected
    QCOMPARE(link.linkState(), MavlinkLink::Connected);
    QCOMPARE(link.packetsReceived(), 2ULL);
}

// 字节流路径的坏 CRC 计数与 UDP 路径同口径（通道状态 parse_error）
void TestMavlinkLink::serialByteStreamBadCrcCountsDropped()
{
    MavlinkLink link;
    QSignalSpy spy(&link, &MavlinkLink::messageReceived);

    QByteArray frame = makeVehicleHeartbeat();
    frame[frame.size() - 1] = static_cast<char>(frame.at(frame.size() - 1) ^ 0xFF);
    // 坏帧逐字节喂（最苛刻的碎段形态）
    for (int i = 0; i < frame.size(); ++i) {
        link.feedBytes(frame.mid(i, 1));
    }

    QCOMPARE(spy.count(), 0);
    QCOMPARE(link.packetsDropped(), 1ULL);
    QCOMPARE(link.packetsReceived(), 0ULL);
}

// 未编译串口支持（tests.pro 故意不链 serialport）：startSerial 必须优雅
// 返回 false 而非崩溃，QML 侧据此提示"串口打开失败"
void TestMavlinkLink::startSerialWithoutSerialPortBuildFails()
{
    MavlinkLink link;
    if (link.serialAvailable()) {
        // 编译形态含串口时本用例不适用（真开 COM 口无法在 CI 断言），
        // 枚举接口不崩即可
        link.availableSerialPorts();
        QSKIP("built with QtSerialPort; graceful-degrade path not compiled");
    }
    QVERIFY(!link.startSerial(QStringLiteral("COM9"), 57600));
    QCOMPARE(link.linkState(), MavlinkLink::Disconnected);
    QVERIFY(link.availableSerialPorts().isEmpty());
}

// 自动识别开关：默认关闭；开关写入往返（探测行为需要真实串口，
// CI 不覆盖——C++ 侧门条件与确认逻辑由真机接入验证）
void TestMavlinkLink::autoConnectFlagRoundTrip()
{
    MavlinkLink link;
    QVERIFY(!link.autoConnectEnabled());

    link.setAutoConnectEnabled(true);
    QVERIFY(link.autoConnectEnabled());
    link.setAutoConnectEnabled(false);
    QVERIFY(!link.autoConnectEnabled());

    // 关闭态下开关往返不破坏链路状态（UDP 仍可正常 start）
    QVERIFY(link.start(0));
    QCOMPARE(link.linkState(), MavlinkLink::Bound);
    link.stop();
}

// 首次收到飞控心跳后，GCS 主动请求遥测流（QGC/MP 同款行为，
// 2026-10-22 实机确认 SRx_*=0 只回心跳后落地）：应发出
// REQUEST_DATA_STREAM(ALL, 4Hz, start) 与 SET_MESSAGE_INTERVAL 组。
// 双保险各自验证关键字段。
void TestMavlinkLink::requestsTelemetryStreamsAfterFirstHeartbeat()
{
    QUdpSocket receiver;
    QVERIFY(receiver.bind(QHostAddress(QHostAddress::LocalHost),
                          static_cast<quint16>(0)));

    MavlinkLink link;
    link.setHeartbeatIntervalMs(10000);   // 关 GCS 心跳干扰
    QVERIFY(link.start(0));
    link.handleDatagram(makeVehicleHeartbeat(), QHostAddress::LocalHost,
                        receiver.localPort());

    bool sawRequestStream = false;
    bool sawSetInterval = false;
    // L3 振动流请求：VIBRATION 不在飞控默认流里，不主动请求则机体振动
    // 全程盲区——与 ATTITUDE 档同判据（msgid + 间隔值）
    bool sawVibInterval = false;
    // 安全操作数据前置（2026-10-26 真机测试风险评估 H1/H2）：
    // EXTENDED_SYS_STATE 撑 disarm 的 landedStateValid 门禁、
    // HOME_POSITION 撑 rtl() 的 homeValid 门禁，缺流则真机上
    // "上锁/返航"永久灰置
    bool sawLandedInterval = false;
    bool sawHomeInterval = false;
    // EKF 健康矩阵数据前置（2026-10-26 第二轮评审 M1）：不请求则
    // 详情页 EKF 位图全程无数据
    bool sawEkfInterval = false;
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < 2000
           && !(sawRequestStream && sawSetInterval && sawVibInterval
                && sawLandedInterval && sawHomeInterval && sawEkfInterval)) {
        if (!receiver.waitForReadyRead(200) && !receiver.hasPendingDatagrams()) {
            continue;
        }
        while (receiver.hasPendingDatagrams()) {
            QByteArray datagram;
            datagram.resize(static_cast<int>(receiver.pendingDatagramSize()));
            receiver.readDatagram(datagram.data(), datagram.size());
            mavlink_message_t message{};
            mavlink_status_t status{};
            for (const char byte : datagram) {
                if (mavlink_parse_char(MAVLINK_COMM_1,
                                       static_cast<uint8_t>(byte),
                                       &message, &status) != MAVLINK_FRAMING_OK) {
                    continue;
                }
                if (message.msgid == MAVLINK_MSG_ID_REQUEST_DATA_STREAM) {
                    mavlink_request_data_stream_t r;
                    mavlink_msg_request_data_stream_decode(&message, &r);
                    QCOMPARE(static_cast<int>(r.req_stream_id),
                             static_cast<int>(MAV_DATA_STREAM_ALL));
                    QCOMPARE(static_cast<int>(r.req_message_rate), 4);
                    QCOMPARE(static_cast<int>(r.start_stop), 1);
                    sawRequestStream = true;
                } else if (message.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
                    mavlink_command_long_t c;
                    mavlink_msg_command_long_decode(&message, &c);
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        && static_cast<int>(c.param1)
                           == static_cast<int>(MAVLINK_MSG_ID_ATTITUDE)) {
                        QCOMPARE(static_cast<int>(c.param2), 100000);
                        sawSetInterval = true;
                    }
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        && static_cast<int>(c.param1)
                           == static_cast<int>(MAVLINK_MSG_ID_VIBRATION)) {
                        QCOMPARE(static_cast<int>(c.param2), 1000000);
                        sawVibInterval = true;
                    }
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        && static_cast<int>(c.param1)
                           == static_cast<int>(MAVLINK_MSG_ID_EXTENDED_SYS_STATE)) {
                        QCOMPARE(static_cast<int>(c.param2), 1000000);
                        sawLandedInterval = true;
                    }
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        && static_cast<int>(c.param1)
                           == static_cast<int>(MAVLINK_MSG_ID_HOME_POSITION)) {
                        QCOMPARE(static_cast<int>(c.param2), 1000000);
                        sawHomeInterval = true;
                    }
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        && static_cast<int>(c.param1)
                           == static_cast<int>(MAVLINK_MSG_ID_EKF_STATUS_REPORT)) {
                        QCOMPARE(static_cast<int>(c.param2), 1000000);
                        sawEkfInterval = true;
                    }
                }
            }
        }
    }
    QVERIFY2(sawRequestStream, "REQUEST_DATA_STREAM not sent");
    QVERIFY2(sawSetInterval, "SET_MESSAGE_INTERVAL not sent");
    QVERIFY2(sawVibInterval, "VIBRATION SET_MESSAGE_INTERVAL not sent");
    QVERIFY2(sawLandedInterval,
             "EXTENDED_SYS_STATE SET_MESSAGE_INTERVAL not sent");
    QVERIFY2(sawHomeInterval,
             "HOME_POSITION SET_MESSAGE_INTERVAL not sent");
    QVERIFY2(sawEkfInterval,
             "EKF_STATUS_REPORT SET_MESSAGE_INTERVAL not sent");
    link.stop();
}
