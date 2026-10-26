#include "tst_linkmanager.h"

#include "core/vehicleregistry.h"
#include "link/linkmanager.h"
#include "link/mavlinklink.h"

#include <QUdpSocket>
#include <QtTest>

namespace {

QByteArray serialize(const mavlink_message_t &message)
{
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    return QByteArray(reinterpret_cast<const char *>(buffer), length);
}

mavlink_message_t heartbeat()
{
    mavlink_message_t message{};
    mavlink_msg_heartbeat_pack(1, 1, &message, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 0, 4);
    return message;
}

void inject(MavlinkLink &link, const mavlink_message_t &message)
{
    // sender 端口非零：peer 学习生效（port==0 会被忽略），sendToSysid
    // 路由后的上行才有可发目标
    link.handleDatagram(serialize(message), QHostAddress::LocalHost,
                        static_cast<quint16>(40000));
}

} // namespace

void TestLinkManager::aggregateStateFollowsBestLink()
{
    LinkManager links;
    QVERIFY(links.addUdpLink(0));
    QVERIFY(links.addUdpLink(0));
    QCOMPARE(links.links().size(), 2);
    MavlinkLink *first = links.links().at(0);
    MavlinkLink *second = links.links().at(1);
    first->setHeartbeatTimeoutMs(80);
    second->setHeartbeatTimeoutMs(80);

    // 全 Bound → 聚合 Bound(1)
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Bound));

    // 一条 Connected → 聚合 Connected(2)
    inject(*first, heartbeat());
    QCOMPARE(first->linkState(), MavlinkLink::Connected);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Connected));

    // 心跳超时 → 该链 Lost；另一条仍 Bound → 聚合 Bound（有活的报活的）
    QTest::qWait(200);
    QCOMPARE(first->linkState(), MavlinkLink::Lost);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Bound));

    // 两条都 Lost → 聚合 Lost(3)（丢失告警语义：曾连上的全丢）
    inject(*second, heartbeat());
    QCOMPARE(second->linkState(), MavlinkLink::Connected);
    QTest::qWait(200);
    QCOMPARE(first->linkState(), MavlinkLink::Lost);
    QCOMPARE(second->linkState(), MavlinkLink::Lost);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Lost));
}

void TestLinkManager::addRemoveLinkDynamics()
{
    LinkManager links;
    QVERIFY(links.addUdpLink(0));
    QVERIFY(links.addUdpLink(0));
    QCOMPARE(links.links().size(), 2);
    const quint16 firstPort = links.primaryLink()->listenPort();

    // 同端口重复添加幂等（不新增条目）
    QVERIFY(links.addUdpLink(firstPort));
    QCOMPARE(links.links().size(), 2);

    // 移除非主链路
    const QString secondId = links.links().at(1)->listenPort() == firstPort
        ? QStringLiteral("udp:%1").arg(links.links().at(0)->listenPort())
        : QStringLiteral("udp:%1").arg(links.links().at(1)->listenPort());
    links.removeLink(secondId);
    QCOMPARE(links.links().size(), 1);
    QCOMPARE(links.primaryLink()->listenPort(), firstPort);
}

void TestLinkManager::restartAllKeepsUdpEntries()
{
    LinkManager links;
    QVERIFY(links.addUdpLink(0));
    QVERIFY(links.addUdpLink(0));
    QCOMPARE(links.links().size(), 2);
    const quint16 portA = links.links().at(0)->listenPort();
    const quint16 portB = links.links().at(1)->listenPort();

    links.restartAll();
    QCOMPARE(links.links().size(), 2);
    // 原地重开回到各自端口
    QCOMPARE(links.primaryLink()->listenPort(), portA);
    QCOMPARE(links.links().at(1)->listenPort(), portB);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Bound));
}

void TestLinkManager::serialLinkOpenFailureCleansUp()
{
    LinkManager links;
    QVERIFY(links.addUdpLink(0));
    QCOMPARE(links.links().size(), 1);

    // 不存在的串口：open 失败 → startSerialLink false 且链路数不变
    QVERIFY(!links.startSerialLink(QStringLiteral("COM_DOES_NOT_EXIST_99"),
                                   57600));
    QCOMPARE(links.links().size(), 1);
}

void TestLinkManager::registryBindingFollowsSourceLink()
{
    LinkManager links;
    QVERIFY(links.addUdpLink(0));
    QVERIFY(links.addUdpLink(0));
    VehicleRegistry registry;
    MavlinkLink *first = links.links().at(0);
    MavlinkLink *second = links.links().at(1);

    // 来自链路 1 的心跳：sysid 1 绑定到链路 1；先走 inject 让 first
    // 学到 peer（sendToSysid 路由后的上行才有可发目标）
    inject(*first, heartbeat());
    registry.handleMessage(heartbeat(), first);
    QCOMPARE(registry.linkForSysid(1), first);
    QVERIFY(registry.sendToSysid(1, heartbeat()));   // 路由发送成功

    // 换链路来包：绑定更新（mobile 换链路语义）；先走 inject 让 second
    // 学到 peer（sendToSysid 路由后的上行才有可发目标）
    inject(*second, heartbeat());
    registry.handleMessage(heartbeat(), second);
    QCOMPARE(registry.linkForSysid(1), second);

    // 未注册 sysid：无绑定
    QCOMPARE(registry.linkForSysid(9), static_cast<MavlinkLink *>(nullptr));
    QVERIFY(!registry.sendToSysid(9, heartbeat()));
}

