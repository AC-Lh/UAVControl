#include "tst_missioncontrol.h"

#include "control/missioncontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/linkmanager.h"
#include "link/mavlinklink.h"

#include <QUdpSocket>
#include <QSignalSpy>
#include <QVariantMap>
#include <QtTest>

namespace {

QByteArray serialize(const mavlink_message_t &message)
{
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    return QByteArray(reinterpret_cast<const char *>(buffer), length);
}

mavlink_message_t heartbeat(bool armed = false, quint32 mode = 0,
                            quint8 sysid = 1)
{
    mavlink_message_t message{};
    const uint8_t flags = MAV_MODE_FLAG_CUSTOM_MODE_ENABLED
        | (armed ? MAV_MODE_FLAG_SAFETY_ARMED : 0);
    mavlink_msg_heartbeat_pack(sysid, 1, &message, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               flags, mode, 4);
    return message;
}

// 飞控侧的任务请求（ArduPilot 回 MISSION_REQUEST_INT；旧版回 MISSION_REQUEST，
// 载荷前缀与 INT 版一致，测试两种都覆盖）
mavlink_message_t missionRequestInt(uint16_t seq, quint8 sysid = 1)
{
    mavlink_message_t message{};
    mavlink_msg_mission_request_int_pack(sysid, 1, &message, 255, 190, seq,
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

mavlink_message_t missionAck(uint8_t type, quint8 sysid = 1)
{
    mavlink_message_t message{};
    mavlink_msg_mission_ack_pack(sysid, 1, &message, 255, 190, type,
                                 MAV_MISSION_TYPE_MISSION);
    return message;
}

// 下载用：飞控 → GCS 的任务条数
mavlink_message_t missionCount(uint16_t count)
{
    mavlink_message_t message{};
    mavlink_msg_mission_count_pack(1, 1, &message, 255, 190, count,
                                   MAV_MISSION_TYPE_MISSION);
    return message;
}

// 下载用：飞控回的 MISSION_ITEM_INT（seq0 是飞控 home）
mavlink_message_t missionItemIntItem(uint16_t seq, uint16_t command,
                                     int32_t x, int32_t y, float z)
{
    mavlink_message_t message{};
    mavlink_msg_mission_item_int_pack(1, 1, &message, 255, 190,
                                      seq, MAV_FRAME_GLOBAL_RELATIVE_ALT,
                                      command, 0, 1,
                                      0.0f, 0.0f, 0.0f, 0.0f,
                                      x, y, z,
                                      MAV_MISSION_TYPE_MISSION);
    return message;
}

// 下载用：旧固件回的非 INT 版 MISSION_ITEM（lat/lon 为 float）
mavlink_message_t missionItemFloat(uint16_t seq, uint16_t command,
                                   float lat, float lon, float z)
{
    mavlink_message_t message{};
    mavlink_msg_mission_item_pack(1, 1, &message, 255, 190,
                                  seq, MAV_FRAME_GLOBAL_RELATIVE_ALT,
                                  command, 0, 1,
                                  0.0f, 0.0f, 0.0f, 0.0f,
                                  lat, lon, z,
                                  MAV_MISSION_TYPE_MISSION);
    return message;
}

// 命令回执：飞控对 COMMAND_LONG 的 COMMAND_ACK
mavlink_message_t commandAck(uint16_t command, uint8_t result)
{
    mavlink_message_t message{};
    mavlink_msg_command_ack_pack(1, 1, &message, command, result,
                                 0, 0, 255, 190);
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

// 2026-10-22 后 GCS 首条飞控心跳会主动请求遥测流（REQUEST_DATA_STREAM
// 与 SET_MESSAGE_INTERVAL 先于控制命令到达对端）——helper 循环读并跳过
// 这两类噪声，只把真实被测报文（命令/ACK）返回给断言
bool receiveMessage(QUdpSocket &peer, mavlink_message_t *message)
{
    QElapsedTimer timer;
    timer.start();
    while (true) {
        while (!peer.hasPendingDatagrams() && timer.elapsed() < 500) {
            QTest::qWait(5);
        }
        if (!peer.hasPendingDatagrams()) {
            return false;   // 500ms 无数据，超时
        }
        QByteArray datagram;
        datagram.resize(static_cast<int>(peer.pendingDatagramSize()));
        peer.readDatagram(datagram.data(), datagram.size());

        mavlink_message_t candidate{};
        mavlink_status_t status{};
        bool parsed = false;
        for (const char byte : datagram) {
            if (mavlink_parse_char(MAVLINK_COMM_2,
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
            continue;   // 遥测流请求噪声
        }
        if (candidate.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
            mavlink_command_long_t c;
            mavlink_msg_command_long_decode(&candidate, &c);
            if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        || c.command == MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES) {
                continue;   // 遥测流请求噪声（COMMAND_LONG 载体）
            }
        }
        *message = candidate;
        return true;
    }
}

// 拒绝路径断言"对端无报文"前调用：清空首条心跳后 GCS 发出的遥测流
// 请求噪声（REQUEST_DATA_STREAM / SET_MESSAGE_INTERVAL）；若读到任何
// 非遥测流请求报文返回 false——说明被测路径非法发送了命令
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
                if (mavlink_parse_char(MAVLINK_COMM_2,
                                       static_cast<uint8_t>(byte),
                                       &message, &status) != MAVLINK_FRAMING_OK) {
                    continue;
                }
                if (message.msgid == MAVLINK_MSG_ID_REQUEST_DATA_STREAM) {
                    continue;   // 遥测流请求噪声
                }
                if (message.msgid == MAVLINK_MSG_ID_COMMAND_LONG) {
                    mavlink_command_long_t c;
                    mavlink_msg_command_long_decode(&message, &c);
                    if (c.command == MAV_CMD_SET_MESSAGE_INTERVAL
                        || c.command == MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES) {
                        continue;   // 遥测流请求噪声
                    }
                }
                return false;   // 非遥测流报文 = 被测路径非法发送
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
    // 引用别名：全文既有 harness.link 调用点零改动（2026-10-26 路线 B）
    MavlinkLink &link;
    VehicleRegistry registry;
    MissionControl mission;

    explicit Harness(bool enabled = true)
        : link(*[this]() { return links.addUdpLink(0) ? links.primaryLink()
                                                      : nullptr; }())
        , mission(&links, &registry, enabled)
    {
        peer.bind(QHostAddress(QHostAddress::LocalHost),
                  static_cast<quint16>(0));
        link.setHeartbeatIntervalMs(60000);
        // 路线 B：注入走双参 handleMessage 建 sysid→链路绑定
        QObject::connect(&link, &MavlinkLink::messageReceived,
                         [this](const mavlink_message_t &msg) {
            registry.handleMessage(msg, &link);
        });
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
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestMissionControl::uploadRejectsWithEmptyMission()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.canUpload());
    QVERIFY(!harness.mission.uploadMission(QVariantList()));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("航线为空")));
    QVERIFY(noUnexpectedMessages(harness.peer));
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
    QVERIFY(noUnexpectedMessages(harness.peer));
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

// ===== 步骤 5：任务下载（飞控 → GCS）=====

void TestMissionControl::downloadRejectsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.mission.downloadMission());
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("链路")));
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestMissionControl::downloadRequestsListThenItemsAndEmitsWaypoints()
{
    Harness harness;
    harness.connectVehicle();
    QSignalSpy downloaded(&harness.mission, &MissionControl::missionDownloaded);

    QVERIFY(harness.mission.downloadMission());
    QVERIFY(harness.mission.busy());
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::Downloading));

    // GCS → REQUEST_LIST，目标 = 当前飞机
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_LIST));
    mavlink_mission_request_list_t listRequest{};
    mavlink_msg_mission_request_list_decode(&message, &listRequest);
    QCOMPARE(static_cast<int>(listRequest.target_system), 1);
    QCOMPARE(static_cast<int>(listRequest.target_component), 1);
    QCOMPARE(static_cast<int>(listRequest.mission_type),
             static_cast<int>(MAV_MISSION_TYPE_MISSION));

    // FC → COUNT(3)：GCS 开始逐条请求
    inject(harness.link, harness.peer, missionCount(3));
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_INT));
    mavlink_mission_request_int_t itemRequest{};
    mavlink_msg_mission_request_int_decode(&message, &itemRequest);
    QCOMPARE(static_cast<int>(itemRequest.seq), 0);

    // item0 = 飞控 home：继续请求但不进编辑器
    inject(harness.link, harness.peer,
           missionItemIntItem(0, MAV_CMD_NAV_WAYPOINT, 0, 0, 0.0f));
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_msg_mission_request_int_decode(&message, &itemRequest);
    QCOMPARE(static_cast<int>(itemRequest.seq), 1);

    inject(harness.link, harness.peer,
           missionItemIntItem(1, MAV_CMD_NAV_WAYPOINT,
                              399042000, 1164074000, 20.0f));
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_msg_mission_request_int_decode(&message, &itemRequest);
    QCOMPARE(static_cast<int>(itemRequest.seq), 2);

    inject(harness.link, harness.peer,
           missionItemIntItem(2, MAV_CMD_NAV_TAKEOFF,
                              399050000, 1164080000, 15.0f));
    // 收齐最后一项：GCS 主动回 MISSION_ACK 结束会话，并立即以实收内容
    // 收口（下载方向的 ACK 由接收方发出，飞控不会补发——等它必超时）
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_ACK));
    mavlink_mission_ack_t downloadAck{};
    mavlink_msg_mission_ack_decode(&message, &downloadAck);
    QCOMPARE(static_cast<int>(downloadAck.target_system), 1);
    QCOMPARE(static_cast<int>(downloadAck.target_component), 1);
    QCOMPARE(static_cast<int>(downloadAck.type),
             static_cast<int>(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadSucceeded));
    QVERIFY(!harness.mission.busy());
    QCOMPARE(harness.mission.progressReceived(), 3);
    QCOMPARE(harness.mission.downloadTotal(), 3);
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("已下载")));

    // missionDownloaded 载荷：2 项（home 已剥），字段与飞控报文一致
    QCOMPARE(downloaded.count(), 1);
    const QVariantList waypoints =
        downloaded.first().first().value<QVariantList>();
    QCOMPARE(waypoints.size(), 2);
    const QVariantMap first = waypoints.at(0).toMap();
    QCOMPARE(first.value(QStringLiteral("cmd")).toUInt(),
             static_cast<uint>(MAV_CMD_NAV_WAYPOINT));
    QCOMPARE(first.value(QStringLiteral("lat")).toDouble(), 39.9042);
    QCOMPARE(first.value(QStringLiteral("lon")).toDouble(), 116.4074);
    QCOMPARE(first.value(QStringLiteral("alt")).toDouble(), 20.0);
    const QVariantMap second = waypoints.at(1).toMap();
    QCOMPARE(second.value(QStringLiteral("cmd")).toUInt(),
             static_cast<uint>(MAV_CMD_NAV_TAKEOFF));
    QCOMPARE(second.value(QStringLiteral("alt")).toDouble(), 15.0);
}

void TestMissionControl::downloadAcceptsLegacyMissionItem()
{
    Harness harness;
    harness.connectVehicle();
    QSignalSpy downloaded(&harness.mission, &MissionControl::missionDownloaded);

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_LIST));

    inject(harness.link, harness.peer, missionCount(2));
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_INT));

    // 旧固件回非 INT 版 MISSION_ITEM(39)：GCS 同样接受
    inject(harness.link, harness.peer,
           missionItemFloat(0, MAV_CMD_NAV_WAYPOINT, 0.0f, 0.0f, 0.0f));
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_mission_request_int_t request{};
    mavlink_msg_mission_request_int_decode(&message, &request);
    QCOMPARE(static_cast<int>(request.seq), 1);

    // 飞控只有 home、没有航点：ACK 后成功，载荷为空
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadSucceeded));
    QCOMPARE(downloaded.count(), 1);
    QVERIFY(downloaded.first().first().value<QVariantList>().isEmpty());
}

void TestMissionControl::downloadCountZeroSucceedsWithEmptyList()
{
    Harness harness;
    harness.connectVehicle();
    QSignalSpy downloaded(&harness.mission, &MissionControl::missionDownloaded);

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_LIST

    inject(harness.link, harness.peer, missionCount(0));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadSucceeded));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("为空")));
    QCOMPARE(downloaded.count(), 1);
    QVERIFY(downloaded.first().first().value<QVariantList>().isEmpty());
    QVERIFY(noUnexpectedMessages(harness.peer));   // 空任务不再请求 item
}

void TestMissionControl::downloadTimeoutResendsRequestList()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_LIST));

    // 飞控不回 COUNT：超时重发 REQUEST_LIST
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_LIST));
}

void TestMissionControl::downloadItemTimeoutResendsSameRequest()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_LIST
    inject(harness.link, harness.peer, missionCount(2));

    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_INT(0)
    inject(harness.link, harness.peer,
           missionItemIntItem(0, MAV_CMD_NAV_WAYPOINT, 0, 0, 0.0f));
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_INT(1)

    // 飞控不回 item 1：超时后必须重发同 seq 的 REQUEST_INT(1)
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_REQUEST_INT));
    mavlink_mission_request_int_t request{};
    mavlink_msg_mission_request_int_decode(&message, &request);
    QCOMPARE(static_cast<int>(request.seq), 1);
}

void TestMissionControl::downloadSendsAckAndSucceedsWhenComplete()
{
    Harness harness;
    harness.connectVehicle();
    QSignalSpy downloaded(&harness.mission, &MissionControl::missionDownloaded);

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_LIST
    inject(harness.link, harness.peer, missionCount(1));
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_INT(0)
    inject(harness.link, harness.peer,
           missionItemIntItem(0, MAV_CMD_NAV_WAYPOINT, 0, 0, 0.0f));

    // 收齐（1/1）即回 MISSION_ACK 并成功：不等飞控补发 ACK（ArduPilot
    // 不发，等它会把完整下载判成"飞控未确认"失败）
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_ACK));
    mavlink_mission_ack_t ack{};
    mavlink_msg_mission_ack_decode(&message, &ack);
    QCOMPARE(static_cast<int>(ack.type),
             static_cast<int>(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadSucceeded));
    QVERIFY(!harness.mission.busy());
    QCOMPARE(downloaded.count(), 1);
}

void TestMissionControl::rejectedAckFailsDownload()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.downloadMission());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_LIST
    // COUNT 声明 2 项，只回 1 项后飞控主动发拒绝 ACK：走兼容分支判失败
    inject(harness.link, harness.peer, missionCount(2));
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_INT(0)
    inject(harness.link, harness.peer,
           missionItemIntItem(0, MAV_CMD_NAV_WAYPOINT, 0, 0, 0.0f));
    QVERIFY(receiveMessage(harness.peer, &message));   // REQUEST_INT(1)

    inject(harness.link, harness.peer, missionAck(MAV_MISSION_INVALID));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("拒绝")));
}

void TestMissionControl::linkLossAbortsDownload()
{
    Harness harness;
    harness.link.setHeartbeatTimeoutMs(30);
    harness.connectVehicle();

    QVERIFY(harness.mission.downloadMission());
    QVERIFY(harness.mission.busy());

    // 对端心跳超时 → 链路断开 → 进行中的下载必须立即失败
    QTest::qWait(300);
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("链路丢失")));
}

void TestMissionControl::downloadRejectsWhileUploading()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));
    QVERIFY(harness.mission.busy());

    // 上传进行中：下载必须被拒，且不得干扰上传状态
    QVERIFY(!harness.mission.downloadMission());
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::DownloadFailed));
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Uploading));
    QVERIFY(harness.mission.busy());
}

// 机群任务轮询门禁（2026-11-06）：未绑定链路的 sysid 直接拒绝，
// 且**不得占用 busy** —— 机群扫描是串行队列，一次拒绝若把 busy 置住，
// 整个队列（QML 侧 pumpFleetScan）会永久卡死。
void TestMissionControl::fleetDownloadRejectsUnboundSysid()
{
    Harness harness;
    harness.connectVehicle();          // 只有 sysid=1 有绑定

    // 未注册/未绑定的 sysid
    QVERIFY(!harness.mission.downloadMissionFor(3));
    QVERIFY(!harness.mission.busy());
    // 非法 sysid
    QVERIFY(!harness.mission.downloadMissionFor(0));
    QVERIFY(!harness.mission.downloadMissionFor(-1));
    QVERIFY(!harness.mission.busy());
    // 被拒时不得发出任何 MISSION_REQUEST_LIST（不污染链路）
    QVERIFY(noUnexpectedMessages(harness.peer));
    // 队列推进的前提：拒绝后仍可正常启动下一次下载
    QVERIFY(harness.mission.canDownload());
}

// ===== 多机任务分配（2026-11-12）=====

// 门禁：未绑定链路/非法 sysid/空航线一律直接拒绝，不占 busy、不发报文
// —— QML 串行队列靠"立即返回 false"继续推进下一架。
void TestMissionControl::fleetUploadRejectsUnboundSysid()
{
    Harness harness;
    harness.connectVehicle();          // 只有 sysid=1 有绑定

    QSignalSpy spy(&harness.mission,
                   &MissionControl::fleetMissionUploaded);
    QVERIFY(!harness.mission.uploadMissionFor(3, sampleWaypoints()));
    QVERIFY(!harness.mission.busy());
    QVERIFY(!harness.mission.uploadMissionFor(0, sampleWaypoints()));
    QVERIFY(!harness.mission.uploadMissionFor(-1, sampleWaypoints()));
    QVERIFY(!harness.mission.uploadMissionFor(1, QVariantList()));
    QVERIFY(!harness.mission.busy());
    QVERIFY(spy.isEmpty());
    QVERIFY(noUnexpectedMessages(harness.peer));
}

// 按 sysid 上传成功：MISSION_COUNT 目标 = 3，逐条应答全部来自 3，
// 收口发 fleetMissionUploaded(3, true)，且"当前机"保持 sysid=1。
void TestMissionControl::fleetUploadSendsCountToTargetAndEmitsSuccess()
{
    Harness harness;
    harness.connectVehicle();                                  // 当前机 = 1
    inject(harness.link, harness.peer, heartbeat(false, 0, 3)); // 目标机 = 3
    QCOMPARE(harness.registry.current()->sysid(), 1);

    QSignalSpy spy(&harness.mission,
                   &MissionControl::fleetMissionUploaded);
    QVERIFY(harness.mission.uploadMissionFor(3, sampleWaypoints()));
    QVERIFY(harness.mission.busy());
    QCOMPARE(harness.mission.uploadTargetSysid(), 3);

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_COUNT));
    mavlink_mission_count_t count{};
    mavlink_msg_mission_count_decode(&message, &count);
    QCOMPARE(static_cast<int>(count.target_system), 3);
    QCOMPARE(static_cast<int>(count.count), 6);   // home + 5 航点

    for (int seq = 0; seq < 6; ++seq) {
        inject(harness.link, harness.peer, missionRequestInt(seq, 3));
        QVERIFY(receiveMessage(harness.peer, &message));
        QCOMPARE(static_cast<int>(message.msgid),
                 static_cast<int>(MAVLINK_MSG_ID_MISSION_ITEM_INT));
    }
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_ACCEPTED, 3));

    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Succeeded));
    QVERIFY(!harness.mission.busy());
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toInt(), 3);
    QCOMPARE(spy.at(0).at(1).toBool(), true);
    // 机群分配不得改变"当前选中机"语义
    QCOMPARE(harness.registry.current()->sysid(), 1);
}

// 失败也必须发收口信号（拒绝 ACK 路径）：否则 QML 队列会停在这一架。
void TestMissionControl::fleetUploadFailureEmitsResult()
{
    Harness harness;
    harness.connectVehicle();
    inject(harness.link, harness.peer, heartbeat(false, 0, 3));

    QSignalSpy spy(&harness.mission,
                   &MissionControl::fleetMissionUploaded);
    QVERIFY(harness.mission.uploadMissionFor(3, sampleWaypoints()));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));   // MISSION_COUNT
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_NO_SPACE, 3));

    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Failed));
    QVERIFY(!harness.mission.busy());
    QCOMPARE(spy.count(), 1);
    QCOMPARE(spy.at(0).at(0).toInt(), 3);
    QCOMPARE(spy.at(0).at(1).toBool(), false);
    QVERIFY(spy.at(0).at(2).toString().contains(QStringLiteral("空间")));
}

// ===== 步骤 6：清除任务与设置当前航点 =====

void TestMissionControl::clearRejectsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.mission.clearMission());
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("链路")));
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestMissionControl::clearSendsCommandAndSucceedsOnAck()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.clearMission());
    QVERIFY(harness.mission.busy());
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandPending));

    // GCS → MISSION_CLEAR_ALL（任务协议的清除消息，非 COMMAND_LONG），
    // 目标 = 当前飞机，mission_type = MISSION
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_CLEAR_ALL));
    mavlink_mission_clear_all_t clearAll{};
    mavlink_msg_mission_clear_all_decode(&message, &clearAll);
    QCOMPARE(static_cast<int>(clearAll.target_system), 1);
    QCOMPARE(static_cast<int>(clearAll.target_component), 1);
    QCOMPARE(static_cast<int>(clearAll.mission_type),
             static_cast<int>(MAV_MISSION_TYPE_MISSION));

    // 飞控回 MISSION_ACK(ACCEPTED)（任务协议族应答，与上传/下载同族）
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_ACCEPTED));
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandSucceeded));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("清除")));
}

void TestMissionControl::clearRejectedAckFails()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.clearMission());
    inject(harness.link, harness.peer, missionAck(MAV_MISSION_INVALID));
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("拒绝")));
}

void TestMissionControl::clearTimeoutFails()
{
    Harness harness;
    harness.connectVehicle();
    harness.mission.setStepTimeoutMs(20);

    QVERIFY(harness.mission.clearMission());
    // 先消费发出的 CLEAR_ALL：否则它一直留在对端队列里，
    // 末尾"不再有数据报"的断言会把这个原始帧误判成"超时后又发了帧"
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_MISSION_CLEAR_ALL));
    // 飞控不回 ACK：超时判失败，且命令类不重发（与 FlightControl 语义一致）
    QTest::qWait(150);
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("超时")));
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestMissionControl::setCurrentSendsCommandAndSucceeds()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.setCurrentItem(2));
    QVERIFY(harness.mission.busy());

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_MISSION_CURRENT));
    QCOMPARE(command.param1, 2.0f);

    inject(harness.link, harness.peer,
           commandAck(MAV_CMD_DO_SET_MISSION_CURRENT, MAV_RESULT_ACCEPTED));
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandSucceeded));
    QVERIFY(!harness.mission.busy());
    QVERIFY(harness.mission.statusText().contains(QStringLiteral("2")));
}

void TestMissionControl::setCurrentRejectsNegativeSeq()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(!harness.mission.setCurrentItem(-1));
    QCOMPARE(harness.mission.commandState(),
             static_cast<int>(MissionControl::CommandFailed));
    QVERIFY(!harness.mission.busy());
    QVERIFY(noUnexpectedMessages(harness.peer));
}

void TestMissionControl::clearRejectsWhileUploading()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.uploadMission(sampleWaypoints()));
    QVERIFY(harness.mission.busy());

    // 上传进行中：清除必须被拒，且不得干扰上传状态
    QVERIFY(!harness.mission.clearMission());
    QCOMPARE(harness.mission.uploadState(),
             static_cast<int>(MissionControl::Uploading));
    QVERIFY(harness.mission.busy());
}

void TestMissionControl::setCurrentRejectsWhileDownloading()
{
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.mission.downloadMission());
    QVERIFY(harness.mission.busy());

    // 下载进行中：设置当前航点必须被拒，且不得干扰下载状态
    QVERIFY(!harness.mission.setCurrentItem(1));
    QCOMPARE(harness.mission.downloadState(),
             static_cast<int>(MissionControl::Downloading));
    QVERIFY(harness.mission.busy());
}
