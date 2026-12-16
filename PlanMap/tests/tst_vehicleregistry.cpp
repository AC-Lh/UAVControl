#include "tst_vehicleregistry.h"

#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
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

void TestVehicleRegistry::firstHeartbeatBecomesCurrent()
{
    VehicleRegistry registry;
    QVERIFY(registry.current() == nullptr);

    registry.handleMessage(heartbeat(7));

    QVERIFY(registry.current() != nullptr);
    QCOMPARE(registry.current()->sysid(), 7);
}

void TestVehicleRegistry::ignoresGroundStationHeartbeat()
{
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(255));
    QVERIFY(registry.current() == nullptr);
}

void TestVehicleRegistry::ignoresSecondVehicleWhileBound()
{
    // 单机形态：首架飞机绑定后，其他 sysid 的心跳不得接管，也不得
    // 在后台创建第二份 VehicleState（多机状态残留的回归守护）。
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(1));
    VehicleState *first = registry.current();
    QVERIFY(first != nullptr);
    QCOMPARE(first->sysid(), 1);

    registry.handleMessage(heartbeat(1));
    QCOMPARE(registry.current(), first);

    registry.handleMessage(heartbeat(2));
    QCOMPARE(registry.current(), first);
    QCOMPARE(registry.current()->sysid(), 1);
}

void TestVehicleRegistry::expiresDataForCurrentVehicle()
{
    VehicleRegistry registry;
    registry.handleMessage(heartbeat(1));
    VehicleState *vehicle = registry.current();
    QVERIFY(vehicle != nullptr);
    vehicle->setStaleTimeoutMs(20);

    QTest::qWait(60);
    registry.expireStaleData();

    QVERIFY(!vehicle->heartbeatValid());
}

void TestVehicleRegistry::vehiclesAreDestroyedWithRegistry()
{
    // 泄漏存在性验证：VehicleState 由 handleMessage 在堆上创建。
    // 若创建时挂了 registry 作为 Qt 父对象，registry 析构时对象树自动
    // 释放它（QPointer 变 null）—— 无泄漏，也不需要 qDeleteAll；
    // 若没挂父对象，QPointer 在 registry 析构后仍然非空 —— 泄漏成立。
    QPointer<VehicleState> tracked;
    {
        VehicleRegistry registry;
        registry.handleMessage(heartbeat(3));
        tracked = registry.current();
        QVERIFY(tracked != nullptr);
    }   // registry 在此析构

    QVERIFY2(tracked.isNull(),
             "VehicleState 在 registry 析构后仍然存活 —— 内存泄漏成立");
}

void TestVehicleRegistry::silentVehicleIsRemovedAfterGracePeriod()
{
    // 断开的飞机：心跳静默超过移除宽限期后，VehicleState 必须被回收，
    // 否则 7×24 运行的地面站会在换机时无界积累对象。
    QPointer<VehicleState> tracked;
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    tracked = registry.current();
    QVERIFY(tracked != nullptr);

    QTest::qWait(60);              // 静默 60ms，远超 20ms 宽限期
    registry.expireStaleData();

    QVERIFY(registry.current() == nullptr);
    QVERIFY2(tracked.isNull(), "静默超宽限期的飞机未被移除 —— 无界增长成立");
}

void TestVehicleRegistry::activeVehicleIsNeverRemoved()
{
    // 心跳活跃的飞机绝不能被移除：周期性补心跳，静默从不超过宽限期
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(50);
    registry.handleMessage(heartbeat(2));

    for (int i = 0; i < 7; ++i) {
        QTest::qWait(20);
        registry.handleMessage(heartbeat(2));
        registry.expireStaleData();
    }
    QVERIFY(registry.current() != nullptr);
    QCOMPARE(registry.current()->sysid(), 2);
}

void TestVehicleRegistry::currentIsClearedWhenCurrentVehicleRemoved()
{
    // 当前飞机被移除时 current 必须回退（置空），否则下游持有悬垂引用
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    QVERIFY(registry.current() != nullptr);

    QSignalSpy currentSpy(&registry, &VehicleRegistry::currentChanged);
    QTest::qWait(60);
    registry.expireStaleData();

    QVERIFY(registry.current() == nullptr);
    QVERIFY(currentSpy.count() >= 1);
}

void TestVehicleRegistry::vehicleRemovedSignalFiresBeforeDeletion()
{
    // vehicleRemoved 必须在删除之前发出：接收方（控制类/UI）需要在
    // 对象仍可访问时断开引用、保存必要状态。
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    QPointer<VehicleState> tracked = registry.current();
    QVERIFY(tracked != nullptr);

    quint8 seenSysid = 0;
    int removedCount = 0;
    bool stillAliveAtSignalTime = false;
    connect(&registry, &VehicleRegistry::vehicleRemoved,
            [&](quint8 sysid) {
                ++removedCount;
                seenSysid = sysid;
                stillAliveAtSignalTime = !tracked.isNull();
            });

    QTest::qWait(60);
    registry.expireStaleData();

    QCOMPARE(removedCount, 1);
    QCOMPARE(seenSysid, quint8(1));
    QVERIFY(stillAliveAtSignalTime);
}

void TestVehicleRegistry::newVehicleBindsAfterPreviousRemoved()
{
    // 单机形态的唯一"换机"路径：旧机静默回收、槽位释放后，下一架
    // 接入的飞机重新绑定当前状态（不提供手动切机入口）。
    VehicleRegistry registry;
    registry.setRemovalTimeoutMs(20);
    registry.handleMessage(heartbeat(1));
    QVERIFY(registry.current() != nullptr);

    QTest::qWait(60);
    registry.expireStaleData();
    QVERIFY(registry.current() == nullptr);

    QSignalSpy currentSpy(&registry, &VehicleRegistry::currentChanged);
    registry.handleMessage(heartbeat(2));
    QVERIFY(registry.current() != nullptr);
    QCOMPARE(registry.current()->sysid(), 2);
    QCOMPARE(currentSpy.count(), 1);
}
