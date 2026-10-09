#include "tst_vehicleregistry.h"

#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "mavlinkchannel.h"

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
