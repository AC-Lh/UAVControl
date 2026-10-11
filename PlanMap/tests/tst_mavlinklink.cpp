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

    QTRY_VERIFY_WITH_TIMEOUT(receiver.hasPendingDatagrams(), 500);
    QByteArray datagram;
    datagram.resize(static_cast<int>(receiver.pendingDatagramSize()));
    receiver.readDatagram(datagram.data(), datagram.size());

    mavlink_message_t message{};
    mavlink_status_t status{};
    bool parsed = false;
    for (const char byte : datagram) {
        if (mavlink_parse_char(MAVLINK_COMM_1,
                               static_cast<uint8_t>(byte),
                               &message,
                               &status)) {
            parsed = true;
            break;
        }
    }
    QVERIFY(parsed);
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

    QVERIFY(receiver.waitForReadyRead(500));
    QByteArray datagram;
    datagram.resize(static_cast<int>(receiver.pendingDatagramSize()));
    receiver.readDatagram(datagram.data(), datagram.size());
    QVERIFY(!datagram.isEmpty());

    mavlink_message_t received{};
    mavlink_status_t status{};
    bool parsed = false;
    for (const char byte : datagram) {
        if (mavlink_parse_char(MAVLINK_COMM_1,
                               static_cast<uint8_t>(byte),
                               &received,
                               &status)) {
            parsed = true;
            break;
        }
    }
    QVERIFY(parsed);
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

// 仅按 IP 锁定（port=0）：同 IP 任意源端口放行（SITL/mavproxy 源端口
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
