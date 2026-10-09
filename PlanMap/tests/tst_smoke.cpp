#include "tst_smoke.h"
#include "mavlinkchannel.h"

#include <QtTest>

void TestSmoke::mavlinkHeaderIsUsable()
{
    // 验证用的是 ardupilotmega 方言：该指令只在 ardupilotmega 中定义
    QCOMPARE(static_cast<int>(MAV_CMD_COMPONENT_ARM_DISARM), 400);
    QCOMPARE(QString(MAVLINK_WIRE_PROTOCOL_VERSION), QStringLiteral("2.0"));
}

void TestSmoke::heartbeatRoundTrips()
{
    mavlink_message_t tx;
    const uint16_t len = mavlink_msg_heartbeat_pack(
        255, 190, &tx, MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID, 0, 0, 0);
    QVERIFY(len > 0);
    QCOMPARE(static_cast<int>(tx.msgid), 0);

    unsigned char buf[300];
    const uint16_t n = mavlink_msg_to_send_buffer(buf, &tx);

    // 注意：解析状态必须零初始化。mavlink_frame_char_buffer 会直接 switch
    // status->parse_state 而没有 default 分支，栈上的垃圾值会让每个字节都变成空操作，
    // QVERIFY(got) 就会随机失败。
    mavlink_message_t rx{};
    mavlink_status_t st{};
    bool got = false;
    for (uint16_t i = 0; i < n; ++i) {
        if (mavlink_parse_char(MAVLINK_COMM_0, buf[i], &rx, &st)) {
            got = true;
        }
    }
    QVERIFY(got);
    QCOMPARE(static_cast<int>(rx.msgid), 0);

    mavlink_heartbeat_t hb;
    mavlink_msg_heartbeat_decode(&rx, &hb);
    QCOMPARE(static_cast<int>(hb.type), static_cast<int>(MAV_TYPE_GCS));
    QCOMPARE(static_cast<int>(hb.autopilot), static_cast<int>(MAV_AUTOPILOT_INVALID));
}
