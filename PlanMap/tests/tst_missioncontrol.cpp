#include "tst_missioncontrol.h"

#include "control/missioncontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"

#include <QUdpSocket>
#include <QVariantMap>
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

// 飞控侧的任务请求（ArduPilot 回 MISSION_REQUEST_INT；旧版回 MISSION_REQUEST，
// 载荷前缀与 INT 版一致，测试两种都覆盖）
mavlink_message_t missionRequestInt(uint16_t seq)
{
    mavlink_message_t message{};
    mavlink_msg_mission_request_int_pack(1, 1, &message, 255, 190, seq,
                                         MAV_MISSION_TYPE_MISSION);
    return message;
}

mavlink_message_t missionRequest(uint16_t seq)
{
    mavlink_message_t message{};
    mavlink_msg_mission_request_pack(1, 1, &message, 255, 190, seq,
                                     MAV_MISSION_TYPE_MISSION);
    return message;
}

mavlink_message_t missionAck(uint8_t type)
{
    mavlink_message_t message{};
    mavlink_msg_mission_ack_pack(1, 1, &message, 255, 190, type,
                                 MAV_MISSION_TYPE_MISSION);
    return message;
}

QVariantList sampleWaypoints()
{
    return QVariantList{
        QVariantMap{{"seq", 1}, {"cmd", 16},
                    {"lat", 39.9042}, {"lon", 116.4074}, {"alt", 20.0}},
        QVariantMap{{"seq", 2}, {"cmd", 22},
                    {"lat", 39.9050}, {"lon", 116.4080}, {"alt", 15.0}},
        QVariantMap{{"seq", 3}, {"cmd", 19},
                    {"lat", 39.9060}, {"lon", 116.4090}, {"alt", 30.0}},
        QVariantMap{{"seq", 4}, {"cmd", 20},
                    {"lat", 0.0}, {"lon", 0.0}, {"alt", 0.0}},
        QVariantMap{{"seq", 5}, {"cmd", 21},
                    {"lat", 39.9042}, {"lon", 116.4074}, {"alt", 0.0}}
    };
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
    MissionControl mission;

    explicit Harness(bool enabled = true)
        : mission(&link, &registry, enabled)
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
};

} // namespace

void TestMissionControl::uploadRejectsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.mission.uploadMission(sampleWaypoints()));
    QVERIFY(!harness.mission.canUpload());
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("链路")));
    QVERIFY(!harness.peer.hasPendingDatagrams());
}

void TestMissionControl::uploadRejectsWithEmptyMission()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.canUpload());
    QVERIFY(!harness.mission.uploadMission(QVariantList()));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("航线为空")));
    QVERIFY(!harness.peer.hasPendingDatagrams());
}

void TestMissionControl::uploadSendsMissionCountThenItemsOnRequest()
{
    Harness harness;
    harness.connectVehicle();

    const QVariantList waypoints = sampleWaypoints();   // 5 个航点
    QVERIFY(harness.mission.uploadMission(waypoints));
    QVERIFY(harness.mission.busy());
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Uploading));
    // N+1：seq 0 占位 home + 5 个航点，与飞控 WP0..N 对齐
    QCOMPARE(harness.mission.progressTotal(), 6);

    // 首包必须是 MISSION_COUNT，count = N+1，目标 = 当前飞机
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));
    mavlink_mission_count_t count{};
    mavlink_msg_mission_count_decode(&message, &count);
    QCOMPARE(static_cast<int>(count.target_system), 1);
    QCOMPARE(static_cast<int>(count.target_component), 1);
    QCOMPARE(static_cast<int>(count.count), 6);

    // 飞控逐条请求，GCS 逐条回 item；驱完全部 6 个
    for (int seq = 0; seq < 6; ++seq) {
        inject(harness.link, harness.peer,
               missionRequestInt(static_cast<uint16_t>(seq)));
        QVERIFY(receiveMessage(harness.peer, &message));
        QCOMPARE(static_cast<int>(message.msgid),
                 static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));
    }
    QCOMPARE(harness.mission.progressSent(), 6);

    // 飞控确认 → 上传成功
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Succeeded));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("已上传")));
}

void TestMissionControl::itemIntFieldsAreMappedCorrectly()
{
    Harness harness;
    harness.connectVehicle();

    // 3 个航点覆盖三种代表性命令：16 航点 / 22 起飞 / 21 降落
    QVariantList waypoints;
    waypoints.append(QVariantMap{{"cmd", 16},
                                 {"lat", 39.9042}, {"lon", 116.4074}, {"alt", 20.0}});
    waypoints.append(QVariantMap{{"cmd", 22},
                                 {"lat", 39.9050}, {"lon", 116.4080}, {"alt", 15.0}});
    waypoints.append(QVariantMap{{"cmd", 21},
                                 {"lat", 39.9060}, {"lon", 116.4090}, {"alt", 0.0}});
    QVERIFY(harness.mission.uploadMission(waypoints));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // MISSION_COUNT
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));

    for (int seq = 0; seq < 4; ++seq) {
        inject(harness.link, harness.peer,
               missionRequestInt(static_cast<uint16_t>(seq)));
        QVERIFY(receiveMessage(harness.peer, &message));
        QCOMPARE(static_cast<int>(message.msgid),
                 static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));

        mavlink_mission_item_int_t item{};
        mavlink_msg_mission_item_int_decode(&message, &item);
        QCOMPARE(static_cast<int>(item.seq), seq);
        QCOMPARE(static_cast<int>(item.frame),
                 static_cast<int>(MAV_FRAME_GLOBAL_RELATIVE_ALT));
        QCOMPARE(static_cast<int>(item.current), 0);
        QCOMPARE(static_cast<int>(item.autocontinue), 1);
        QCOMPARE(static_cast<int>(item.mission_type),
                 static_cast<int>(MAV_MISSION_TYPE_MISSION));
        QCOMPARE(static_cast<int>(item.target_system), 1);
        QCOMPARE(static_cast<int>(item.target_component), 1);
        // param1-4 未被用户编辑，一律 0 —— 不发明参数
        QCOMPARE(item.param1, 0.0f);
        QCOMPARE(item.param2, 0.0f);
        QCOMPARE(item.param3, 0.0f);
        QCOMPARE(item.param4, 0.0f);

        if (seq == 0) {
            // 占位 home：命令 16，坐标全 0（ArduPilot 不校验 item0 坐标）
            QCOMPARE(static_cast<int>(item.command),
                     static_cast<int>(MAV_CMD_NAV_WAYPOINT));
            QCOMPARE(item.x, 0);
            QCOMPARE(item.y, 0);
            QCOMPARE(item.z, 0.0f);
        } else if (seq == 1) {
            // 航点：1e7 缩放经纬度（四舍五入，不能截断丢 1）、相对高度
            QCOMPARE(static_cast<int>(item.command),
                     static_cast<int>(MAV_CMD_NAV_WAYPOINT));
            QCOMPARE(static_cast<int>(item.x), 399042000);
            QCOMPARE(static_cast<int>(item.y), 1164074000);
            QCOMPARE(item.z, 20.0f);
        } else if (seq == 2) {
            // 起飞：高度放 z（即 param7 槽位），与 FlightControl::takeoff 一致
            QCOMPARE(static_cast<int>(item.command),
                     static_cast<int>(MAV_CMD_NAV_TAKEOFF));
            QCOMPARE(item.z, 15.0f);
        } else {
            QCOMPARE(static_cast<int>(item.command),
                     static_cast<int>(MAV_CMD_NAV_LAND));
        }
    }
}

void TestMissionControl::ackAcceptedCompletesUpload()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));

    // 先收掉 MISSION_COUNT：队列里留着它会干扰后续按包断言
    mavlink_message_t first{};
    QVERIFY(receiveMessage(harness.peer, &first));
    QCOMPARE(static_cast<int>(first.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));

    // seq 0 用旧版 MISSION_REQUEST(40)，其余用 MISSION_REQUEST_INT(51)：
    // 两种请求 GCS 都必须接受（ArduPilot 新版发 INT，旧版/mavproxy 发非 INT）
    for (int seq = 0; seq < 6; ++seq) {
        inject(harness.link, harness.peer,
               seq == 0 ? missionRequest(0)
                        : missionRequestInt(static_cast<uint16_t>(seq)));
        mavlink_message_t message{};
        QVERIFY(receiveMessage(harness.peer, &message));
        QCOMPARE(static_cast<int>(message.msgid),
                 static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));
    }

    inject(harness.link, harness.peer, missionAck(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Succeeded));
    QCOMPARE(harness.mission.progressSent(), 6);
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("已上传")));
    QVERIFY(harness.mission.canUpload());   // 上传完成后恢复可再次上传
}

void TestMissionControl::requestTimeoutResendsMissionCount()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);
    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // 首个 COUNT
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));

    // 飞控不回 REQUEST：超时后重发 COUNT（仍是 COUNT，未推进到 item）
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));
}

void TestMissionControl::itemTimeoutResendsSameItem()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);
    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));

    // 正常推进：COUNT → REQUEST(0) → item 0
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // COUNT
    inject(harness.link, harness.peer, missionRequestInt(0));
    QVERIFY(receiveMessage(harness.peer, &message));   // item 0
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));

    // 飞控没收到 item 0（丢包），不会再请求 seq 1：
    // 超时后 GCS 必须重发 item 0，而不是跳到 seq 1
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));
    mavlink_mission_item_int_t item{};
    mavlink_msg_mission_item_int_decode(&message, &item);
    QCOMPARE(static_cast<int>(item.seq), 0);
}

void TestMissionControl::retryLimitFailsUpload()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);
    harness.mission.setMaxRetries(2);
    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));

    // 飞控完全不响应：COUNT + 2 次重传后放弃
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // COUNT
    QVERIFY(receiveMessage(harness.peer, &message));   // 重试 1
    QVERIFY(receiveMessage(harness.peer, &message));   // 重试 2
    QTest::qWait(150);   // 第 3 次超时 → 判定失败，不再发送
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Failed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("重试")));
    QVERIFY(!harness.peer.hasPendingDatagrams());
}

void TestMissionControl::rejectedAckFailsUpload()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_NO_SPACE));

    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Failed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("拒绝")));
}

void TestMissionControl::linkLossAbortsUpload()
{
    Harness harness;
    harness.link.setHeartbeatTimeoutMs(30);
    harness.connectVehicle();

    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));
    QVERIFY(harness.mission.busy());

    // 对端心跳超时 → 链路断开 → 进行中的上传必须立即失败
    QTest::qWait(300);
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Failed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("链路丢失")));
}
