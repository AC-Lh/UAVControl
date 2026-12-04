#include "tst_guidedcontrol.h"

#include "control/guidedcontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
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
                                 305845060, 1039862100, 51000,
                                 125, 200, 0, 0, 12,
                                 0, 0, 0, 0, 0, UINT16_MAX);
    return message;
}

mavlink_message_t position()
{
    mavlink_message_t message{};
    mavlink_msg_global_position_int_pack(1, 1, &message, 1000,
                                         305845060, 1039862100,
                                         51000, 50000, 0, 0, 0, 0);
    return message;
}

mavlink_message_t commandAck(uint16_t command, uint8_t result)
{
    mavlink_message_t message{};
    mavlink_msg_command_ack_pack(1, 1, &message, command, result,
                                 0, 0, 0, 0);
    return message;
}

void inject(MavlinkLink &link, QUdpSocket &peer,
            const mavlink_message_t &message)
{
    link.handleDatagram(serialize(message), QHostAddress::LocalHost,
                        peer.localPort());
}

// 首条心跳会触发 GCS 的遥测流请求（REQUEST_DATA_STREAM /
// SET_MESSAGE_INTERVAL / REQUEST_AUTOPILOT_CAPABILITIES）——跳过这些噪声，
// 只返回被测报文
bool receiveMessage(QUdpSocket &peer, mavlink_message_t *message)
{
    QElapsedTimer timer;
    timer.start();
    while (true) {
        while (!peer.hasPendingDatagrams() && timer.elapsed() < 500) {
            QTest::qWait(5);
        }
        if (!peer.hasPendingDatagrams()) {
            return false;
        }
        QByteArray datagram;
        datagram.resize(static_cast<int>(peer.pendingDatagramSize()));
        peer.readDatagram(datagram.data(), datagram.size());

        mavlink_message_t candidate{};
        mavlink_status_t status{};
        bool parsed = false;
        for (const char byte : datagram) {
            if (mavlink_parse_char(MAVLINK_COMM_3,
                                   static_cast<uint8_t>(byte),
                                   &candidate, &status)) {
                parsed = true;
                break;
            }
        }
        if (!parsed) {
            continue;
        }
        if (candidate.msgid == MAVLINK_MSG_ID_REQUEST_DATA_STREAM) {
            continue;
        }
        if (candidate.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
            mavlink_command_long_t c;
            mavlink_msg_command_long_decode(&candidate, &c);
            if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                    || c.command == MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES) {
                continue;
            }
        }
        *message = candidate;
        return true;
    }
}

bool noUnexpectedMessages(QUdpSocket &peer)
{
    QElapsedTimer timer;
    timer.start();
    while (peer.hasPendingDatagrams() || timer.elapsed() < 80) {
        while (peer.hasPendingDatagrams()) {
            QByteArray datagram;
            datagram.resize(static_cast<int>(peer.pendingDatagramSize()));
            peer.readDatagram(datagram.data(), datagram.size());
            mavlink_message_t message{};
            mavlink_status_t status{};
            for (const char byte : datagram) {
                if (mavlink_parse_char(MAVLINK_COMM_3,
                                       static_cast<uint8_t>(byte),
                                       &message, &status)) {
                    if (message.msgid == MAVLINK_MSG_ID_REQUEST_DATA_STREAM) {
                        break;
                    }
                    if (message.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
                        mavlink_command_long_t c;
                        mavlink_msg_command_long_decode(&message, &c);
                        if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                                || c.command
                                    == MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES) {
                            break;
                        }
                    }
                    return false;
                }
            }
        }
        QTest::qWait(10);
    }
    return true;
}

struct Harness
{
    QUdpSocket peer;
    LinkManager links;
    MavlinkLink &link;
    VehicleRegistry registry;
    GuidedControl control;

    explicit Harness(bool enabled = true)
        : link(*[this]() {
              return links.ensureUdpLink(0) ? links.primaryLink() : nullptr;
          }())
        , control(&links, &registry, enabled)
    {
        QVERIFY(link.linkState() != MavlinkLink::Lost);
        peer.bind(QHostAddress(QHostAddress::LocalHost),
                  static_cast<quint16>(0));
        link.setHeartbeatIntervalMs(60000);
        QObject::connect(&link, &MavlinkLink::messageReceived,
                         [this](const mavlink_message_t &msg) {
            registry.handleMessage(msg, &link);
        });
    }

    void connectVehicle(bool armed = false, quint32 mode = 0)
    {
        inject(link, peer, heartbeat(armed, mode));
    }

    void makeGuidedFlightReady()
    {
        connectVehicle(true, 4);   // armed + GUIDED
        inject(link, peer, gps());
        inject(link, peer, position());
    }

    void makeRcModeReady(quint32 mode)
    {
        connectVehicle(true, mode);
        inject(link, peer, gps());
        inject(link, peer, position());
    }
};

} // namespace

void TestGuidedControl::rejectsCommandsWithoutConnectedVehicle()
{
    Harness harness;
    QVERIFY(!harness.control.gotoLocation(30.5, 103.9, 10.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("连接")));
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestGuidedControl::gotoRequiresArmedGuidedWithPosition()
{
    Harness harness;
    harness.connectVehicle(false, 4);
    QVERIFY(!harness.control.gotoLocation(30.5, 103.9, 10.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("解锁")));

    Harness loiter;
    loiter.connectVehicle(true, 5);   // armed 但 LOITER
    QVERIFY(!loiter.control.gotoLocation(30.5, 103.9, 10.0));
    QVERIFY(loiter.control.statusText().contains(QStringLiteral("GUIDED")));
    QVERIFY(noUnexpectedMessages(loiter.peer));
}

void TestGuidedControl::gotoRejectsInvalidCoordinates()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(!harness.control.gotoLocation(91.0, 103.9, 10.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("无效")));
    QVERIFY(!harness.control.gotoLocation(30.5, 103.9, -1.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("高度")));
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestGuidedControl::gotoSendsPositionTargetWithGuidedSemantics()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(harness.control.gotoLocation(30.6, 104.0, 25.0));
    QCOMPARE(harness.control.statusCode(), GuidedControl::Succeeded);

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_SET_POSITION_TARGET_GLOBAL_INT));

    mavlink_set_position_target_global_int_t target{};
    mavlink_msg_set_position_target_global_int_decode(&message, &target);
    QCOMPARE(static_cast<int>(target.target_system), 1);
    // GUIDED 位置目标必须是"相对高度 + 本机坐标系"，帧错会飞错高度基准
    QCOMPARE(static_cast<int>(target.coordinate_frame),
             static_cast<int>(MAV_FRAME_GLOBAL_RELATIVE_ALT_INT));
    // 位置有效、速度/加速度/偏航全忽略（0x0DF8）
    QCOMPARE(static_cast<int>(target.type_mask), 0x0DF8);
    QCOMPARE(target.lat_int, static_cast<int32_t>(qRound64(30.6 * 1e7)));
    QCOMPARE(target.lon_int, static_cast<int32_t>(qRound64(104.0 * 1e7)));
    QCOMPARE(target.alt, 25.0f);
    QCOMPARE(target.vx, 0.0f);
    QCOMPARE(target.yaw, 0.0f);
}

void TestGuidedControl::changeAltUsesCurrentHorizontalPosition()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(harness.control.changeAlt(40.0));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_SET_POSITION_TARGET_GLOBAL_INT));
    mavlink_set_position_target_global_int_t target{};
    mavlink_msg_set_position_target_global_int_decode(&message, &target);
    // 只改高度：水平坐标保持当前飞机位置（GPS 注入的 30.584506/103.986210）
    QCOMPARE(target.lat_int, static_cast<int32_t>(qRound64(30.584506 * 1e7)));
    QCOMPARE(target.lon_int, static_cast<int32_t>(qRound64(103.986210 * 1e7)));
    QCOMPARE(target.alt, 40.0f);
}

void TestGuidedControl::changeSpeedSendsCommandLongAndCompletesOnAck()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(harness.control.changeSpeed(8.0));
    QVERIFY(harness.control.busy());

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_CHANGE_SPEED));
    QCOMPARE(command.param1, 1.0f);    // 地速
    QCOMPARE(command.param2, 8.0f);
    QCOMPARE(command.param3, -1.0f);   // 不动油门

    inject(harness.link, harness.peer,
           commandAck(MAV_CMD_DO_CHANGE_SPEED, MAV_RESULT_ACCEPTED));
    QTRY_COMPARE(harness.control.statusCode(), GuidedControl::Succeeded);
    QVERIFY(!harness.control.busy());
}

void TestGuidedControl::changeSpeedAckTimeoutResendsThenFails()
{
    Harness harness;
    harness.makeGuidedFlightReady();
    harness.control.setAckTimeoutMs(20);
    harness.control.setMaxRetries(1);

    QVERIFY(harness.control.changeSpeed(5.0));
    mavlink_message_t first{};
    QVERIFY(receiveMessage(harness.peer, &first));
    // 超时重发同一条报文（未收到任何 ACK）
    mavlink_message_t resent{};
    QVERIFY(receiveMessage(harness.peer, &resent));
    mavlink_command_long_t r{};
    mavlink_msg_command_long_decode(&resent, &r);
    QCOMPARE(static_cast<int>(r.command),
             static_cast<int>(MAV_CMD_DO_CHANGE_SPEED));
    QTRY_COMPARE(harness.control.statusCode(), GuidedControl::Failed);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("超时")));
}

void TestGuidedControl::roiLocationSendsLatLonParams()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(harness.control.roiLocation(30.61, 104.01, 0.0));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_ROI_LOCATION));
    QCOMPARE(command.param5, static_cast<float>(30.61));
    QCOMPARE(command.param6, static_cast<float>(104.01));
    inject(harness.link, harness.peer,
           commandAck(MAV_CMD_DO_SET_ROI_LOCATION, MAV_RESULT_ACCEPTED));
    QTRY_COMPARE(harness.control.statusCode(), GuidedControl::Succeeded);
}

void TestGuidedControl::roiClearSendsNoneCommand()
{
    Harness harness;
    harness.makeGuidedFlightReady();

    QVERIFY(harness.control.roiClear());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_ROI_NONE));
}

void TestGuidedControl::manualControlRequiresRcMode()
{
    Harness guided;
    guided.makeGuidedFlightReady();   // GUIDED：RC 覆盖会被忽略
    QVERIFY(!guided.control.manualControlAllowed());
    QVERIFY(guided.control.manualControlHint().contains(QStringLiteral("不响应")));
    QVERIFY(!guided.control.manualControl(0, 0, 500, 0));
    QVERIFY(noUnexpectedMessages(guided.peer));

    Harness unarmed;
    unarmed.connectVehicle(false, 5);
    QVERIFY(!unarmed.control.manualControl(0, 0, 500, 0));
    QVERIFY(unarmed.control.manualControlHint().contains(QStringLiteral("解锁")));
}

void TestGuidedControl::manualControlSendsClampedAxes()
{
    Harness harness;
    harness.makeRcModeReady(5);   // armed + LOITER

    QVERIFY(harness.control.manualControlAllowed());
    QVERIFY(harness.control.manualControl(2000, -2000, 1500, 300));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MANUAL_CONTROL));
    mavlink_manual_control_t manual{};
    mavlink_msg_manual_control_decode(&message, &manual);
    QCOMPARE(static_cast<int>(manual.target), 1);
    QCOMPARE(static_cast<int>(manual.x), 1000);    // pitch 夹紧上限
    QCOMPARE(static_cast<int>(manual.y), -1000);   // roll 夹紧下限
    QCOMPARE(static_cast<int>(manual.z), 1000);    // throttle 上限
    QCOMPARE(static_cast<int>(manual.r), 300);     // yaw 原样
}

void TestGuidedControl::orbitRequiresGuidanceAndStopsOnModeExit()
{
    Harness notGuided;
    notGuided.connectVehicle(true, 5);
    inject(notGuided.link, notGuided.peer, gps());
    inject(notGuided.link, notGuided.peer, position());
    QVERIFY(!notGuided.control.orbitStart(10.0));
    QVERIFY(!notGuided.control.orbitActive());

    Harness harness;
    harness.makeGuidedFlightReady();
    QVERIFY(!harness.control.orbitStart(1.0));    // 半径下限 2m
    QVERIFY(harness.control.orbitStart(20.0));
    QVERIFY(harness.control.orbitActive());

    // 绕点推进：第一拍就应下发位置目标
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_SET_POSITION_TARGET_GLOBAL_INT));

    // 切出 GUIDED（心跳改 LOITER）→ 下一拍必须自动收口，不再盲发
    inject(harness.link, harness.peer, heartbeat(true, 5));
    QTRY_VERIFY_WITH_TIMEOUT(!harness.control.orbitActive(), 2000);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("绕点")));
}
