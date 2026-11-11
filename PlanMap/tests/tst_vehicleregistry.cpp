#include "tst_vehicleregistry.h"

#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"
#include "mavlinkchannel.h"

#include <QPointer>
#include <QtTest>

#include <QTest>

namespace {

mavlink_message_t heartbeat(uint8_t sysid)
{
    mavlink_message_t msg{};
    mavlink_msg_heartbeat_pack(sysid, 1, &msg,
                                MAV_TYPE_QUADROTOR,
                                MAV_AUTOPILOT_ARDUPILOTMEGA,
                                0,
                                0,
                                4);
    return msg;
}

} // namespace

void TestVehicleRegistry::createsOneStatePerSysid()
{
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(1));
    VehicleState *first = registry.vehicle(1);
    QVERIFY(first != nullptr);

    registry.handleMessage(heartbeat(1));
    QCOMPARE(registry.vehicle(1), first);

    registry.handleMessage(heartbeat(2));
    QVERIFY(registry.vehicle(2) != nullptr);
    QVERIFY(registry.vehicle(2) != first);
}

void TestVehicleRegistry::firstHeartbeatBecomesCurrent()
{
    VehicleRegistry registry;
    QVERIFY(registry.current() == nullptr);

    registry.handleMessage(heartbeat(7));

    QCOMPARE(registry.current(), registry.vehicle(7));
}

void TestVehicleRegistry::ignoresGroundStationHeartbeat()
{
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(255));
    QVERIFY(registry.current() == nullptr);
    QVERIFY(registry.vehicle(255) == nullptr);
}

void TestVehicleRegistry::expiresDataForEveryVehicle()
{
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(1));
    registry.handleMessage(heartbeat(2));
    registry.vehicle(1)->setStaleTimeoutMs(20);
    registry.vehicle(2)->setStaleTimeoutMs(20);

    QTest::qWait(60);
    registry.expireStaleData();

    QVERIFY(!registry.vehicle(1)->heartbeatValid());
    QVERIFY(!registry.vehicle(2)->heartbeatValid());
}

void TestVehicleRegistry::vehiclesAreDestroyedWithRegistry()
{
    // 泄漏存在性验证：VehicleState 由 handleMessage 在堆上创建。
    // 若创建时挂了 registry 作为 Qt 父对象，registry 析构时对象树自动
    // 释放它们（QPointer 变 null）—— 无泄漏，也不需要 qDeleteAll；
    // 若没挂父对象，QPointer 在 registry 析构后仍然非空 —— 泄漏成立。
    QPointer<VehicleState> tracked;
    {
        VehicleRegistry registry;
        registry.handleMessage(heartbeat(3));
        tracked = registry.vehicle(3);
        QVERIFY(tracked != nullptr);
    }   // registry 在此析构

    QVERIFY2(tracked.isNull(),
             "VehicleState 在 registry 析构后仍然存活 —— 内存泄漏成立");
}

void TestVehicleRegistry::silentVehicleIsRemovedAfterGracePeriod()
{
    // 断开的车辆：心跳静默超过移除宽限期后，VehicleState 必须被回收，
    // 否则 7×24 运行的地面站会对每个接入过的 sysid 无界积累对象。
    QPointer<VehicleState> tracked;
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    tracked = registry.vehicle(1);
    QVERIFY(tracked != nullptr);

    QTest::qWait(60);              // 静默 60ms，远超 20ms 宽限期
    registry.expireStaleData();

    QVERIFY(registry.vehicle(1) == nullptr);
    QVERIFY2(tracked.isNull(), "静默超宽限期的车辆未被移除 —— 无界增长成立");
}

void TestVehicleRegistry::activeVehicleIsNeverRemoved()
{
    // 心跳活跃的车辆绝不能被移除：周期性补心跳，静默从不超过宽限期
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(50);
    registry.handleMessage(heartbeat(2));

    for (int i = 0; i < 7; ++i) {
        QTest::qWait(20);
        registry.handleMessage(heartbeat(2));
        registry.expireStaleData();
    }
    QVERIFY(registry.vehicle(2) != nullptr);
}

void TestVehicleRegistry::currentIsClearedWhenCurrentVehicleRemoved()
{
    // 当前车辆被移除时 current 必须回退（置空），否则下游持有悬垂引用
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    QCOMPARE(registry.current(), registry.vehicle(1));

    QSignalSpy currentSpy(&registry, &VehicleRegistry::currentChanged);
    QTest::qWait(60);
    registry.expireStaleData();

    QVERIFY(registry.current() == nullptr);
    QVERIFY(currentSpy.count() >= 1);
}

void TestVehicleRegistry::vehicleRemovedSignalFiresBeforeDeletion()
{
    // vehicleRemoved 必须在移除/删除之前发出：接收方（UI/控制器）
    // 需要在对象仍可访问时断开引用、保存必要状态。
    // 信号携带 sysid（既有契约），发出时对象还能通过 vehicle() 查到。
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));

    quint8 seenSysid = 0;
    int removedCount = 0;
    bool stillListedAtSignalTime = false;
    connect(&registry, &VehicleRegistry::vehicleRemoved,
            [&](quint8 sysid) {
                ++removedCount;
                seenSysid = sysid;
                stillListedAtSignalTime = (registry.vehicle(sysid) != nullptr);
            });

    QTest::qWait(60);
    registry.expireStaleData();

    QCOMPARE(removedCount, 1);
    QCOMPARE(seenSysid, quint8(1));
    QVERIFY(stillListedAtSignalTime);
}

void TestVehicleRegistry::setCurrentSysidSwitchesCurrent()
{
    // 机群面板切换契约：setCurrentSysid 是 QML 侧唯一的手动切换入口。
    // 已知 sysid → current 切换 + currentChanged 发出；未知 sysid →
    // 返回 false 且 current/currentChanged 均不动（误触不抖动全链路）。
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(1));
    registry.handleMessage(heartbeat(2));
    QCOMPARE(registry.current(), registry.vehicle(1));   // 首心跳自动选定

    QSignalSpy spy(&registry, &VehicleRegistry::currentChanged);
    QVERIFY(registry.setCurrentSysid(2));
    QCOMPARE(registry.current(), registry.vehicle(2));
    QCOMPARE(spy.count(), 1);

    // 已是 current：幂等，不发信号（面板重复点同一行不触发全链路刷新）
    QVERIFY(registry.setCurrentSysid(2));
    QCOMPARE(spy.count(), 1);

    // 未知 sysid：拒绝且不动 current
    QVERIFY(!registry.setCurrentSysid(9));
    QCOMPARE(registry.current(), registry.vehicle(2));
    QCOMPARE(spy.count(), 1);
}

void TestVehicleRegistry::fleetSnapshotListsAllVehiclesSorted()
{
    // 机群快照契约：全部在册车辆、按 sysid 升序（面板行序稳定），
    // 每项携带 sysid/flightMode/armed/heartbeatValid 四字段。
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(3));
    registry.handleMessage(heartbeat(1));
    registry.handleMessage(heartbeat(2));

    const QVariantList snap = registry.fleetSnapshot();
    QCOMPARE(snap.size(), 3);
    QCOMPARE(snap[0].toMap().value("sysid").toInt(), 1);
    QCOMPARE(snap[1].toMap().value("sysid").toInt(), 2);
    QCOMPARE(snap[2].toMap().value("sysid").toInt(), 3);
    for (const QVariant &entry : snap) {
        const QVariantMap row = entry.toMap();
        QVERIFY(row.contains("flightMode"));
        QVERIFY(row.contains("armed"));
        QVERIFY(row.contains("heartbeatValid"));
        QVERIFY(row.value("heartbeatValid").toBool());
    }
}

void TestVehicleRegistry::linkDestroyedClearsRouteBinding()
{
    // 链路销毁守卫契约（2026-10-27 评审高危修复）：LinkManager 销毁链路
    //（deleteLater/delete 均发 destroyed）后，Registry 摘除指向它的绑定
    // —— linkForSysid 返回 nullptr、sendToSysid 明确失败（宽限窗口内
    // 不再 UAF）；该机下一帧报文经新链路自然重建绑定。
    VehicleRegistry registry;
    auto *link = new MavlinkLink();   // 不 start：无网络副作用
    registry.handleMessage(heartbeat(1), link);
    QCOMPARE(registry.linkForSysid(1), link);

    delete link;   // destroyed → 守卫摘绑定（此时对象已不可解引用）
    QVERIFY(registry.linkForSysid(1) == nullptr);
    QVERIFY(!registry.sendToSysid(1, heartbeat(1)));

    // 下一帧报文换新链路来：绑定自然重建（摘除 ≠ 永久失联）
    MavlinkLink rebound;
    registry.handleMessage(heartbeat(1), &rebound);
    QCOMPARE(registry.linkForSysid(1), &rebound);
}

void TestVehicleRegistry::linkIdForSysidReturnsBoundLinkId()
{
    // 绑定链路 id 查询（2026-11-11 链路页"多链路总览"卡）：id 来自
    // LinkManager::createLink 写入的 objectName；无绑定返回空串；链路
    // 销毁摘绑定后同样空串（与 linkDestroyedClearsRouteBinding 同路径）。
    VehicleRegistry registry;
    // 无绑定：空串（含越界/未注册机）
    QCOMPARE(registry.linkIdForSysid(1), QString());
    QCOMPARE(registry.linkIdForSysid(-1), QString());
    QCOMPARE(registry.linkIdForSysid(300), QString());

    MavlinkLink named;
    named.setObjectName("udp:14550");
    registry.handleMessage(heartbeat(1), &named);
    QCOMPARE(registry.linkIdForSysid(1), QStringLiteral("udp:14550"));

    // 换链路来包 → 绑定随动，id 更新（路线 B：sendToSysid 路由跟着变）
    auto *other = new MavlinkLink();
    other->setObjectName("serial:COM5");
    registry.handleMessage(heartbeat(1), other);
    QCOMPARE(registry.linkIdForSysid(1), QStringLiteral("serial:COM5"));

    // 链路销毁 → 绑定摘除 → id 回落空串
    delete other;
    QCOMPARE(registry.linkIdForSysid(1), QString());
}
