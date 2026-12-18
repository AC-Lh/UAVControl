#include "tst_flightcontrol.h"

#include "control/flightcontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/linkmanager.h"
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
    FlightControl control;

    explicit Harness(bool enabled = true)
        : link(*[this]() {
              // ensureUdpLink(0)：端口系统分配；QVERIFY 不可用于初始化列表，
              // 失败时断言放在构造体内第一条（primaryLink 为空即崩，测试
              // 会立刻失败——正常路径恒非空）
              return links.ensureUdpLink(0) ? links.primaryLink() : nullptr;
          }())
        , control(&links, &registry, enabled)
    {
        QVERIFY(link.linkState() != MavlinkLink::Lost);   // 链路已建立
        peer.bind(QHostAddress(QHostAddress::LocalHost),
                  static_cast<quint16>(0));
        link.setHeartbeatIntervalMs(60000);
        // 路线 B：注入须走双参 handleMessage 建 sysid→链路绑定——
        // 否则控制类 sendToSysid 无路由，全部指令路径挂
        QObject::connect(&link, &MavlinkLink::messageReceived,
                         [this](const mavlink_message_t &msg) {
            registry.handleMessage(msg, &link);
        });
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
    // 运行时门禁恒启用（2026-11-13 移除环境变量入口），但控制类的
    // enabled 形参保留：本用例经构造注入禁用态，验证门禁逻辑本身不退化
    Harness harness(false);

    QVERIFY(!harness.control.enabled());
    QVERIFY(!harness.control.arm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("未启用")));
}

void TestFlightControl::rejectsCommandsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.control.arm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("连接")));
}

// U1：启动文案只在没有任何链路/心跳时成立。心跳到达后必须归零——
// 否则顶栏"已连接"与控制区红字"等待 MAVLink 链路"长期同屏矛盾
//（真实截图 .screenshots/planmap_after_fix.png 复现）。
void TestFlightControl::startupStatusClearsAfterHeartbeat()
{
    Harness harness;

    QVERIFY(harness.control.statusText().contains(QStringLiteral("等待 MAVLink 链路")));

    harness.connectVehicle(false);
    QVERIFY(harness.control.canControl());
    QVERIFY2(!harness.control.statusText().contains(QStringLiteral("等待 MAVLink 链路")),
             "心跳有效后启动态文案必须被清除");
    QVERIFY(harness.control.statusText().contains(QStringLiteral("暂无控制命令")));

    // 后续心跳不得把文案抖回启动态
    inject(harness.link, harness.peer, heartbeat(false));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("暂无控制命令")));
}

// U1 反向：控制功能被禁用时（enabled=false），刷新只能保留"未启用"，
// 不能被链路类原因替代。
void TestFlightControl::startupStatusKeepsDisabledReasonWhenControlsOff()
{
    Harness harness(false);

    QVERIFY(harness.control.statusText().contains(QStringLiteral("控制功能未启用")));
    harness.connectVehicle(false);
    QVERIFY(!harness.control.canControl());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("控制功能未启用")));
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

void TestFlightControl::armAirborneUsesForceParam()
{
    Harness harness;
    harness.connectVehicle(false);
    inject(harness.link, harness.peer,
           landedState(MAV_LANDED_STATE_IN_AIR));

    QVERIFY(harness.control.arm());
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_COMPONENT_ARM_DISARM));
    QCOMPARE(command.param1, 1.0f);
    QCOMPARE(command.param2, 21196.0f);
}

void TestFlightControl::disarmIsRejectedWhileVehicleIsAirborne()
{    Harness harness;
    harness.connectVehicle(true);
    inject(harness.link, harness.peer,
           landedState(MAV_LANDED_STATE_IN_AIR));

    QVERIFY(!harness.control.disarm());
    QVERIFY(harness.control.statusText().contains(QStringLiteral("地面")));
    QVERIFY(noUnexpectedMessages(harness.peer));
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
    QVERIFY(noUnexpectedMessages(staleHarness.peer));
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
    QVERIFY(noUnexpectedMessages(harness.peer));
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

void TestFlightControl::setHomeRequiresDisarmedGpsAndValidCoordinates()
{
    // 空中改 Home 会让 RTL 目标跳变：C++ 层硬拒（不只靠 QML 置灰）
    {
        Harness airborne;
        airborne.connectVehicle(true);
        airborne.makePositionReady();
        QVERIFY(!airborne.control.setHome(39.9042, 116.4074, 52.0));
        QVERIFY(airborne.control.statusText().contains(QStringLiteral("未解锁")));
        QVERIFY(noUnexpectedMessages(airborne.peer));
    }

    Harness harness;
    harness.connectVehicle(false);
    // 无 GPS：拒绝（坐标合法也不下发）
    QVERIFY(!harness.control.setHome(39.9042, 116.4074, 52.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("GPS")));

    harness.makePositionReady();
    // 非法坐标：拒绝且不发包（NaN/坏点击不能直达飞控）
    QVERIFY(!harness.control.setHome(0.0, 0.0, 0.0));
    QVERIFY(harness.control.statusText().contains(QStringLiteral("坐标")));

    QVERIFY(harness.control.setHome(39.9042, 116.4074, 52.0));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));
    mavlink_command_long_t decoded{};
    mavlink_msg_command_long_decode(&message, &decoded);
    QCOMPARE(static_cast<int>(decoded.command),
             static_cast<int>(MAV_CMD_DO_SET_HOME));
    QCOMPARE(decoded.param1, 0.0f);
    QVERIFY(qAbs(decoded.param2 - 39.9042f) < 1e-4f);
    QVERIFY(qAbs(decoded.param3 - 116.4074f) < 1e-3f);
    QVERIFY(qAbs(decoded.param4 - 52.0f) < 1e-3f);
}

void TestFlightControl::availableModesAreRestrictedToApprovedCopterModes()
{
    Harness harness;
    // 2026-10-26 真机测试（风险评估 H2）：RTL(11) 加入白名单——
    // NAV_RETURN_TO_LAUNCH 路径被 homeValid 门禁拦，模式切换是紧急
    // 返航的第二条路，不依赖 HOME_POSITION 到流。
    // GCS-03：LAND 作为应急手动模式加入白名单（COMMAND_LONG 可能被拒/丢包）。
    const QStringList expected = {
        QStringLiteral("STABILIZE"),
        QStringLiteral("ALT_HOLD"),
        QStringLiteral("LOITER"),
        QStringLiteral("GUIDED"),
        QStringLiteral("AUTO"),
        QStringLiteral("RTL"),
        QStringLiteral("POSHOLD"),
        QStringLiteral("BRAKE"),
        QStringLiteral("LAND")
    };
    QCOMPARE(harness.control.availableModes(), expected);

    harness.connectVehicle();
    for (const QString &mode : {QStringLiteral("ACRO")}) {
        QVERIFY(!harness.control.setMode(mode));
        QVERIFY(harness.control.statusText().contains(QStringLiteral("不支持")));
        QVERIFY(noUnexpectedMessages(harness.peer));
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

void TestFlightControl::setModeRtlSendsCustomModeSix()
{
    // RTL 兜底路径（2026-10-26 真机测试风险评估 H2）：紧急返航的第二条
    // 路。ArduCopter 的 RTL custom_mode=6（flightModeName 的 SITL 实测
    // 映射同源）——曾误写 11（DRIFT），数值断言防回归
    Harness harness;
    harness.connectVehicle();

    QVERIFY(harness.control.setMode(QStringLiteral("RTL")));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));

    mavlink_command_long_t command{};
    mavlink_msg_command_long_decode(&message, &command);
    QCOMPARE(static_cast<int>(command.command),
             static_cast<int>(MAV_CMD_DO_SET_MODE));
    QCOMPARE(command.param2, 6.0f);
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
    harness.control.setMaxRetries(0);   // 本用例只验证"超时暴露失败"
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    QTRY_COMPARE_WITH_TIMEOUT(harness.control.statusCode(),
                              FlightControl::Failed, 500);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("超时")));
}

// 真机链路丢包：未收到任何 ACK 时按 maxRetries 重发同一条报文，超过次数
// 才判失败（与 MissionControl 的超时重发惯例一致）。
void TestFlightControl::commandTimeoutResendsThenFails()
{
    Harness harness;
    harness.control.setAckTimeoutMs(20);
    harness.control.setMaxRetries(2);
    harness.connectVehicle();
    QVERIFY(harness.control.arm());
    mavlink_message_t sent{};
    QVERIFY(receiveMessage(harness.peer, &sent));

    // 两次超时各重发一次，报文与原命令一致
    for (int i = 0; i < 2; ++i) {
        QVERIFY(receiveMessage(harness.peer, &sent));
        mavlink_command_long_t cmd{};
        mavlink_msg_command_long_decode(&sent, &cmd);
        QCOMPARE(static_cast<int>(cmd.command),
                 static_cast<int>(MAV_CMD_COMPONENT_ARM_DISARM));
        QVERIFY(harness.control.busy());
    }

    // 第三次超时后判失败
    QTRY_COMPARE_WITH_TIMEOUT(harness.control.statusCode(),
                              FlightControl::Failed, 500);
    QVERIFY(harness.control.statusText().contains(QStringLiteral("超时")));
    QVERIFY(!harness.control.busy());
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
