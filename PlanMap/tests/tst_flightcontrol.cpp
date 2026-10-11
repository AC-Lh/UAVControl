#include "tst_flightcontrol.h"

#include "control/flightcontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"

#include <QSignalSpy>
#include <QUdpSocket>
#include <QtTest>

namespace {

QByteArray serialize(const mavlink_message_t &message)
{
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    return QByteArray(reinterpret_cast<const char *>(buffer), length);
}

mavlink_message_t heartbeat(bool armed = false, quint32 mode = 0)
{
    mavlink_message_t message{};
    const uint8_t flags = MAV_MODE_FLAG_CUSTOM_MODE_ENABLED
        | (armed ? MAV_MODE_FLAG_SAFETY_ARMED : 0);
    mavlink_msg_heartbeat_pack(1, 1, &message, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               flags, mode, 4);
    return message;
}

mavlink_message_t gps()
{
    mavlink_message_t message{};
    mavlink_msg_gps_raw_int_pack(1, 1, &message, 1000, 3,
                                 399042000, 1164074000, 51000,
                                 125, 200, 0, 0, 12,
                                 0, 0, 0, 0, 0, UINT16_MAX);
    return message;
}

mavlink_message_t position()
{
    mavlink_message_t message{};
    mavlink_msg_global_position_int_pack(1, 1, &message, 1000,
                                         399042000, 1164074000,
                                         51000, 50000, 0, 0, 0, 0);
    return message;
}

mavlink_message_t home()
{
    mavlink_message_t message{};
    mavlink_msg_home_position_pack(1, 1, &message,
                                   399042000, 1164074000, 0,
                                   0, 0, 0, nullptr, 0, 0, 0, 1000);
    return message;
}

mavlink_message_t landedState(uint8_t landed)
{
    mavlink_message_t message{};
    mavlink_msg_extended_sys_state_pack(1, 1, &message,
                                        MAV_VTOL_STATE_UNDEFINED, landed);
    return message;
}

void inject(MavlinkLink &link, QUdpSocket &peer,
            const mavlink_message_t &message)
{
    link.handleDatagram(serialize(message), QHostAddress::LocalHost,
                        peer.localPort());
}

bool receiveMessage(QUdpSocket &peer, mavlink_message_t *message)
{
    QElapsedTimer timer;
    timer.start();
    while (!peer.hasPendingDatagrams() && timer.elapsed() < 500) {
        QTest::qWait(5);
    }
    if (!peer.hasPendingDatagrams()) {
        return false;
    }
    QByteArray datagram;
    datagram.resize(static_cast<int>(peer.pendingDatagramSize()));
    peer.readDatagram(datagram.data(), datagram.size());

    *message = {};
    mavlink_status_t status{};
    bool parsed = false;
    for (const char byte : datagram) {
        if (mavlink_parse_char(MAVLINK_COMM_2,
                               static_cast<uint8_t>(byte),
                               message, &status)) {
            parsed = true;
            break;
        }
    }
    return parsed;
}

struct Harness
{
    QUdpSocket peer;
    MavlinkLink link;
    VehicleRegistry registry;
    FlightControl control;

    explicit Harness(bool enabled = true)
        : control(&link, &registry, enabled)
    {
        peer.bind(QHostAddress(QHostAddress::LocalHost),
                  static_cast<quint16>(0));
        link.setHeartbeatIntervalMs(60000);
        link.start(0);
        QObject::connect(&link, &MavlinkLink::messageReceived,
                         &registry, &VehicleRegistry::handleMessage);
    }

    void connectVehicle(bool armed = false, quint32 mode = 0)
    {
        inject(link, peer, heartbeat(armed, mode));
    }

    void connectVehicleWithoutLearnedPeer(bool armed = false, quint32 mode = 0)
    {
        link.handleDatagram(serialize(heartbeat(armed, mode)),
                            QHostAddress::LocalHost, 0);
    }

    void makePositionReady()
    {
        inject(link, peer, gps());
        inject(link, peer, position());
    }
};

} // namespace

void TestFlightControl::controlsAreDisabledWithoutExplicitSitlOptIn()
{
    Harness harness(false);

    QVERIFY(!harness.control.enabled());
    QVERIFY(!harness.control.arm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("SITL")));
}

void TestFlightControl::rejectsCommandsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.control.arm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("连接")));
}

void TestFlightControl::sendFailureDoesNotLeaveCommandPending()
{
    Harness harness;
    harness.connectVehicleWithoutLearnedPeer();

    QVERIFY(harness.control.canControl());
    QVERIFY(!harness.control.arm());
    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Failed);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("发送")));
}

void TestFlightControl::armSendsCommandLongToCurrentVehicle()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.control.arm());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));

    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.target_system), 1);
    QCOMPARE(static_cast<int>(command.target_component), 1);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_COMPONENT_ARM_DISARM));
    QCOMPARE(command.param1, 1.0f);
    QCOMPARE(command.param2, 0.0f);
}

void TestFlightControl::disarmIsRejectedWhileVehicleIsAirborne()
{
    Harness harness;
    harness.connectVehicle(true);
    inject(harness.link, harness.peer,
           landedState(MAV_LANDED_STATE_IN_AIR));

    QVERIFY(!harness.control.disarm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("地面")));
    QVERIFY(!harness.peer.hasPendingDatagrams());
}

void TestFlightControl::disarmRequiresFreshOnGroundState()
{
    Harness harness;
    harness.connectVehicle(true);
    harness.registry.current()->setStaleTimeoutMs(20);
    inject(harness.link, harness.peer,
           landedState(MAV_LANDED_STATE_ON_GROUND));
    QVERIFY(harness.control.disarm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    Harness staleHarness;
    staleHarness.registry.handleMessage(heartbeat(true));
    VehicleState *vehicle = staleHarness.registry.current();
    vehicle->setStaleTimeoutMs(20);
    staleHarness.link.handleDatagram(serialize(heartbeat(true)),
                                     QHostAddress::LocalHost,
                                     staleHarness.peer.localPort());
    inject(staleHarness.link, staleHarness.peer,
           landedState(MAV_LANDED_STATE_ON_GROUND));
    QTest::qWait(60);
    inject(staleHarness.link, staleHarness.peer, heartbeat(true));
    staleHarness.registry.expireStaleData();

    QVERIFY(!vehicle->landedStateValid());
    QVERIFY(!staleHarness.control.disarm());
    // landedState 过期 = 数据缺失：文案必须指向"落地状态无法确认"
    // 而不是"不在地面"的操作违规（语义已随 disarm 文案拆分更新）
    QVERIFY(staleHarness.control.statusText().contains(QStringLiteral("落地状态")));
    QVERIFY(!staleHarness.peer.hasPendingDatagrams());
}

void TestFlightControl::takeoffRequiresGuidedArmedGpsAndValidPosition()
{
    Harness harness;
    harness.connectVehicle(true, 4);

    QVERIFY(!harness.control.takeoff(10.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("GPS")));

    harness.makePositionReady();
    QVERIFY(harness.control.takeoff(10.0));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));

    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_NAV_TAKEOFF));
    QCOMPARE(command.param7, 10.0f);
}

void TestFlightControl::takeoffRejectsAltitudeOutsideSitlLimit()
{
    Harness harness;
    harness.connectVehicle(true, 4);
    harness.makePositionReady();

    QVERIFY(!harness.control.takeoff(0.5));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("1 到 100")));
    QVERIFY(!harness.peer.hasPendingDatagrams());
}

void TestFlightControl::rtlRequiresGpsAndHome()
{
    Harness harness;
    harness.connectVehicle(true);

    QVERIFY(!harness.control.rtl());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("GPS")));

    harness.makePositionReady();
    QVERIFY(!harness.control.rtl());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("Home")));

    inject(harness.link, harness.peer, home());
    QVERIFY(harness.control.rtl());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_NAV_RETURN_TO_LAUNCH));
}

void TestFlightControl::rtlUsesRetainedHomePosition()
{
    Harness harness;
    harness.connectVehicle(true);
    VehicleState *vehicle = harness.registry.current();
    vehicle->setStaleTimeoutMs(20);
    inject(harness.link, harness.peer, gps());
    inject(harness.link, harness.peer, home());

    QTest::qWait(60);
    inject(harness.link, harness.peer, heartbeat(true));
    inject(harness.link, harness.peer, gps());
    harness.registry.expireStaleData();

    QVERIFY(vehicle->homeValid());
    QVERIFY(harness.control.rtl());
    mavlink_message_t command{};
    QVERIFY(receiveMessage(harness.peer, &command));
    QCOMPARE(static_cast<int>(command.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));
    mavlink_command_long_t decoded{};
    mavlink_msg_command_long_decode(&command, &decoded);
    QCOMPARE(static_cast<int>(decoded.command),
             static_cast<int>(MAV_CMD_NAV_RETURN_TO_LAUNCH));
}

void TestFlightControl::landRequiresArmedVehicle()
{
    Harness harness;
    harness.connectVehicle(false);

    QVERIFY(!harness.control.land());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("解锁")));

    inject(harness.link, harness.peer, heartbeat(true));
    QVERIFY(harness.control.land());
}

void TestFlightControl::availableModesAreRestrictedToApprovedCopterModes()
{
    Harness harness;
    const QStringList expected = {
        QStringLiteral("STABILIZE"),
        QStringLiteral("ALT_HOLD"),
        QStringLiteral("LOITER"),
        QStringLiteral("GUIDED"),
        QStringLiteral("AUTO"),
        QStringLiteral("POSHOLD"),
        QStringLiteral("BRAKE")
    };
    QCOMPARE(harness.control.availableModes(), expected);

    harness.connectVehicle();
    for (const QString &mode : {QStringLiteral("ACRO"),
                                QStringLiteral("RTL"), QStringLiteral("LAND")}) {
        QVERIFY(!harness.control.setMode(mode));
        QVERIFY(harness.control.statusText().contains(QStringLiteral("不支持")));
        QVERIFY(!harness.peer.hasPendingDatagrams());
    }
}

void TestFlightControl::setModeSendsAcknowledgedCommand()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.control.setMode(QStringLiteral("GUIDED")));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));

    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_MODE));
    QCOMPARE(command.param1, static_cast<float>(MAV_MODE_FLAG_CUSTOM_MODE_ENABLED));
    QCOMPARE(command.param2, 4.0f);
}

void TestFlightControl::setModeAutoSendsCustomModeThree()
{
    // 任务协议配套：上传航线后由用户手动切 AUTO（custom_mode=3）按航线飞行。
    // AUTO 必须出现在模式表里，否则 UI 无法进入任务执行模式。
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.control.setMode(QStringLiteral("AUTO")));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));

    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_MODE));
    QCOMPARE(command.param2, 3.0f);
}

void TestFlightControl::acceptedCommandAckCompletesCommand()
{
    Harness harness;
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    mavlink_message_t ack{};
    mavlink_msg_command_ack_pack(1, 1, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_ACCEPTED, 100, 0, 255, 190);
    inject(harness.link, harness.peer, ack);

    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Succeeded);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("接受")));
}

void TestFlightControl::commandAckFromDifferentComponentIsIgnored()
{
    Harness harness;
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    mavlink_message_t ack{};
    mavlink_msg_command_ack_pack(1, 42, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_ACCEPTED, 100, 0, 255, 190);
    inject(harness.link, harness.peer, ack);
    QVERIFY(harness.control.busy());

    mavlink_msg_command_ack_pack(1, 1, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_ACCEPTED, 100, 0, 255, 190);
    inject(harness.link, harness.peer, ack);
    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Succeeded);
}

void TestFlightControl::deniedCommandAckExposesFailure()
{
    Harness harness;
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    mavlink_message_t ack{};
    mavlink_msg_command_ack_pack(1, 1, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_DENIED, 0, 0, 255, 190);
    inject(harness.link, harness.peer, ack);

    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Failed);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("拒绝")));
}

// FC-INPROGRESS：ArduPilot 对 arm/takeoff 常先回 IN_PROGRESS 再回终态。
// IN_PROGRESS 必须重启确认超时 —— 否则慢指令在受理阶段被误判超时失败，
// 随后真正的 ACCEPTED 因 busy=false 被丢弃，UI 报失败而飞机实际执行。
void TestFlightControl::inProgressAckKeepsWaitingForFinalAck()
{
    Harness harness;
    harness.control.setAckTimeoutMs(60);
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    mavlink_message_t ack{};
    mavlink_msg_command_ack_pack(1, 1, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_IN_PROGRESS, 0, 0, 255, 190);
    inject(harness.link, harness.peer, ack);
    QVERIFY(harness.control.busy());

    // 越过 ACK 超时窗：IN_PROGRESS 应已重启超时，不能被判失败
    QTest::qWait(120);
    QVERIFY(harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Pending);

    // 终态 ACK 仍能正常收口
    mavlink_msg_command_ack_pack(1, 1, &ack,
                                 MAV_CMD_COMPONENT_ARM_DISARM,
                                 MAV_RESULT_ACCEPTED, 100, 0, 255, 190);
    inject(harness.link, harness.peer, ack);
    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Succeeded);
}

// EXTENDED_SYS_STATE 缺失（部分飞控不流式发送）时，disarm 的失败文案
// 必须区分"没有数据"与"不在地面"—— 统一文案会把可自愈的数据缺失
// 报成操作违规，误导操作员。
void TestFlightControl::disarmWithoutLandedStateGivesExplicitReason()
{
    Harness harness;
    harness.connectVehicle();   // heartbeat armed=0
    // 强制 armed：直接注入 armed 心跳
    inject(harness.link, harness.peer, heartbeat(true, 0));

    QVERIFY(harness.control.disarm() == false);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("落地状态")));
    QVERIFY(!harness.control.statusText().contains(QStringLiteral("仅允许")));
}

void TestFlightControl::commandAckTimeoutExposesFailure()
{
    Harness harness;
    harness.control.setAckTimeoutMs(20);
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    QTRY_COMPARE_WITH_TIMEOUT(harness.control.statusCode(),
                              FlightControl::Failed, 500);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("超时")));
}

void TestFlightControl::modeWaitsForHeartbeatConfirmation()
{
    Harness harness;
    harness.control.setAckTimeoutMs(50);
    harness.control.setModeTimeoutMs(50);
    harness.connectVehicle();
    QVERIFY(harness.control.setMode(QStringLiteral("GUIDED")));
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    mavlink_message_t ack{};
    mavlink_msg_command_ack_pack(1, 1, &ack, MAV_CMD_DO_SET_MODE,
                                 MAV_RESULT_ACCEPTED, 100, 0, 255, 190);
    inject(harness.link, harness.peer, ack);
    QVERIFY(harness.control.busy());

    inject(harness.link, harness.peer, heartbeat(false, 4));
    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Succeeded);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("GUIDED")));
}

void TestFlightControl::modeHeartbeatCanConfirmWithoutAck()
{
    Harness harness;
    harness.connectVehicle();
    QVERIFY(harness.control.setMode(QStringLiteral("GUIDED")));
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    inject(harness.link, harness.peer, heartbeat(false, 4));
    QVERIFY(!harness.control.busy());
    QCOMPARE(harness.control.statusCode(), FlightControl::Succeeded);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("GUIDED")));
}
