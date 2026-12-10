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

void TestVehicleRegistry::nonAutopilotHeartbeatDoesNotBecomeCurrent()
{
    // 伴飞端（sysid 252）以 GCS 类型 + autopilot INVALID 发 1Hz 心跳：
    // 它先上线时不能把 current 抢走，否则界面全空且永不回收
    VehicleRegistry registry;
    mavlink_message_t companion{};
    mavlink_msg_heartbeat_pack(252, 191, &companion, MAV_TYPE_GCS,
                               MAV_AUTOPILOT_INVALID, 0, 0, 0);
    registry.handleMessage(companion);
    QVERIFY(registry.current() == nullptr);

    // 飞控心跳随后到达：当前机必须是飞控
    registry.handleMessage(heartbeat(1));
    QCOMPARE(registry.current(), registry.vehicle(1));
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

void TestVehicleRegistry::neverHeartbeatVehicleIsReclaimedByRegistrationAge()
{
    QPointer<VehicleState> tracked;
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    // 构造一个非心跳报文（SYS_STATUS）：只设 sysid/compid/msgid，
    // registry 与 VehicleState 均不做 CRC 校验（链路层已校验），
    // 零 payload 被 decode 为全 0，无副作用。
    mavlink_message_t nonHb{};
    nonHb.sysid = 9;
    nonHb.compid = 1;
    nonHb.msgid = MAVLINK_MSG_ID_SYS_STATUS;
    registry.handleMessage(nonHb);
    tracked = registry.vehicle(9);
    QVERIFY(tracked != nullptr);
    QCOMPARE(tracked->heartbeatSilenceMs(), qint64(-1));   // 从未心跳

    QTest::qWait(60);   // 60ms > 2×20ms 回退阈值
    registry.expireStaleData();

    QVERIFY(registry.vehicle(9) == nullptr);
    QVERIFY2(tracked.isNull(),
             "从未发心跳的车辆未被回收 —— 无界增长成立");
}

void TestVehicleRegistry::lateHeartbeatSavesVehicleFromAgeReclaim()
{
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(50);
    mavlink_message_t nonHb{};
    nonHb.sysid = 5;
    nonHb.compid = 1;
    nonHb.msgid = MAVLINK_MSG_ID_SYS_STATUS;
    registry.handleMessage(nonHb);
    QCOMPARE(registry.vehicle(5)->heartbeatSilenceMs(), qint64(-1));

    QTest::qWait(30);   // 30ms < 2×50ms 回退阈值
    registry.handleMessage(heartbeat(5));   // 窗口内补发心跳
    QVERIFY(registry.vehicle(5)->heartbeatSilenceMs() >= 0);

    registry.expireStaleData();
    QVERIFY(registry.vehicle(5) != nullptr);   // 不得被年龄回退误杀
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

// 机群面板三用例（setCurrentSysid 切换 / fleetSnapshot 快照 /
// linkIdForSysid 绑定 id 查询）已随恒单机化退役（2026-11-12）：
// 对应接口物理删除；路由语义由下方单上行用例覆盖。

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

    // 下一帧报文换新链路来：单上行自然重建（摘除 ≠ 永久失联）
    MavlinkLink rebound;
    registry.handleMessage(heartbeat(1), &rebound);
    QCOMPARE(registry.linkForSysid(1), &rebound);
}

// linkIdForSysidReturnsBoundLinkId 已随恒单机化退役（2026-11-12）：
// 链路 id 查询接口删除（单链路后 QML 状态行即全部实况）。
