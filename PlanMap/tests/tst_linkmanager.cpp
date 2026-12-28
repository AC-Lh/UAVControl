#include "tst_linkmanager.h"

#include "core/vehicleregistry.h"
#include "link/linkmanager.h"
#include "link/mavlinklink.h"

#include <QUdpSocket>
#include <QElapsedTimer>
#include <QSignalSpy>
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
    QVERIFY(links.ensureUdpLink(0));
    QCOMPARE(links.links().size(), 1);
    MavlinkLink *only = links.links().at(0);
    only->setHeartbeatTimeoutMs(80);

    // Bound → 聚合 Bound(1)
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Bound));

    // 收到心跳 → Connected(2)
    inject(*only, heartbeat());
    QCOMPARE(only->linkState(), MavlinkLink::Connected);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Connected));

    // 心跳超时 → Lost(3)：曾连上的链路丢光
    QTest::qWait(200);
    QCOMPARE(only->linkState(), MavlinkLink::Lost);
    QCOMPARE(links.linkState(), static_cast<int>(MavlinkLink::Lost));
}

void TestLinkManager::addRemoveLinkDynamics()
{
    LinkManager links;
    QVERIFY(links.ensureUdpLink(0));
    QCOMPARE(links.links().size(), 1);
    const quint16 firstPort = links.primaryLink()->listenPort();

    // 同端口重复 ensureUdpLink 幂等（不新增条目）
    QVERIFY(links.ensureUdpLink(firstPort));
    QCOMPARE(links.links().size(), 1);

    // 第二个端口 → 第二条 UDP 链路（测试形态允许；生产装配只建一条）
    QVERIFY(links.ensureUdpLink(0));
    QCOMPARE(links.links().size(), 2);
    // 串口断开语义：removeLink 生效
    const QString secondId =
        QStringLiteral("udp:%1").arg(links.links().at(1)->listenPort());
    links.removeLink(secondId);
    QCOMPARE(links.links().size(), 1);
    QCOMPARE(links.primaryLink()->listenPort(), firstPort);
}

void TestLinkManager::restartAllKeepsUdpEntries()
{
    LinkManager links;
    QVERIFY(links.ensureUdpLink(0));
    QVERIFY(links.ensureUdpLink(0));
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
    QVERIFY(links.ensureUdpLink(0));
    QCOMPARE(links.links().size(), 1);

    // 不存在的串口：open 失败 → startSerialLink false 且链路数不变
    QVERIFY(!links.startSerialLink(QStringLiteral("COM_DOES_NOT_EXIST_99"),
                                   57600));
    QCOMPARE(links.links().size(), 1);
}

void TestLinkManager::registryBindingFollowsSourceLink()
{
    LinkManager links;
    QVERIFY(links.ensureUdpLink(0));
    VehicleRegistry registry;
    MavlinkLink *only = links.links().at(0);

    // 来源链路来包：单上行刷新到该链路；先走 inject 让链路学到 peer
    //（sendToSysid 路由后的上行才有可发目标）
    inject(*only, heartbeat());
    registry.handleMessage(heartbeat(), only);
    QCOMPARE(registry.linkForSysid(1), only);
    QVERIFY(registry.sendToSysid(1, heartbeat()));   // 路由发送成功

    // 未注册 sysid：不放行（目标机校验语义保留——恒单机化后仅当前机）
    QCOMPARE(registry.linkForSysid(9), static_cast<MavlinkLink *>(nullptr));
    QVERIFY(!registry.sendToSysid(9, heartbeat()));
}

void TestLinkManager::rttProbeTimeoutIsBounded()
{
    // P-1：pingOnce 是工作线程入口，不能无限阻塞；TEST-NET 地址无响应时
    // 应在 timeoutMs 附近返回。阈值放宽到 1000ms，避免 CI 机器抖动误判。
    QElapsedTimer timer;
    timer.start();
    const int rtt = LinkManager::pingOnce(QStringLiteral("192.0.2.1"), 200);
    const qint64 elapsed = timer.elapsed();
    QCOMPARE(rtt, -1);
    QVERIFY2(elapsed < 1000, qPrintable(QStringLiteral("pingOnce 阻塞 %1ms")
                                            .arg(elapsed)));

    // 非 IPv4 字面量：不做 DNS（避免 GUI/工作线程被 DNS 拖住），快速返回 -1
    timer.restart();
    QCOMPARE(LinkManager::pingOnce(QStringLiteral("not-a-valid-host"), 200), -1);
    QVERIFY2(timer.elapsed() < 100,
             qPrintable(QStringLiteral("非 IPv4 主机名耗时 %1ms")
                            .arg(timer.elapsed())));
}

void TestLinkManager::heartbeatGoesOutWithoutPeer()
{
    LinkManager links;
    QVERIFY(links.ensureUdpLink(0));
    MavlinkLink *only = links.links().at(0);
    QCOMPARE(only->linkState(), MavlinkLink::Bound);

    // 冷启动死锁（2026-12-24 实测）：mavlink-router gcs-radio 等 GCS 先发包
    // 锁定单播目标，GCS 等首包学习 peer——修复前 sendGcsHeartbeat 撞在
    // "no peer learned" 门禁上一帧都不发，双方互等、遥测零数据。
    // 修复后：无 peer 时心跳照发（广播），messageSent 可观测。
    QSignalSpy sent(only, &MavlinkLink::messageSent);
    only->setHeartbeatIntervalMs(20);
    QTest::qWait(250);
    QVERIFY(sent.count() > 0);

    // 自身广播回环（Windows 会把广播送回同端口套接字）不得被当成对端：
    // 不学习 peer、不因自身 GCS 心跳冒充飞行状态（真实状态优先原则）
    QCOMPARE(only->linkState(), MavlinkLink::Bound);
    QCOMPARE(only->peerText(), QStringLiteral("—"));
}

void TestLinkManager::lockedIpWithoutPortStillSendsHeartbeat()
{
    LinkManager links;
    QVERIFY(links.ensureUdpLink(0));
    MavlinkLink *only = links.links().at(0);
    // MAVLINK_PEER 仅 IP 形态：m_hasPeer=false（端口待首包学习）。
    // 修复前同样被门禁 skip；修复后定向喊话 ip:<本链路端口>。
    only->setLockedPeer(QHostAddress::LocalHost, 0);

    QSignalSpy sent(only, &MavlinkLink::messageSent);
    only->setHeartbeatIntervalMs(20);
    QTest::qWait(250);
    QVERIFY(sent.count() > 0);

    // 定向心跳回环到自身端口，锁定 IP（127.0.0.1）匹配、数据报会回到
    // 自己——但本机来源过滤必须吸收它：不学习自指 peer、不转 Connected
    QCOMPARE(only->linkState(), MavlinkLink::Bound);
    QCOMPARE(only->peerText(), QStringLiteral("—"));
}
