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
