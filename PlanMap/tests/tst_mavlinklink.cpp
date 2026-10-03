#include "tst_mavlinklink.h"
#include "mavlinkchannel.h"
#include "mavlinklink.h"

#include <QtTest>
#include <QSignalSpy>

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
