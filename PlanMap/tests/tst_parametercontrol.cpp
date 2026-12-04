#include "tst_parametercontrol.h"

#include "control/parametercontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/linkmanager.h"
#include "link/mavlinklink.h"

#include <QDir>
#include <QFile>
#include <QStandardPaths>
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

// 指定 sysid 的心跳：切机用例需要第二架飞机
mavlink_message_t heartbeatFrom(quint8 sysid)
{
    mavlink_message_t message{};
    mavlink_msg_heartbeat_pack(sysid, 1, &message, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 0, 4);
    return message;
}

// 飞控 → GCS 的参数值
mavlink_message_t paramValue(const char *name, float value, uint8_t type,
                             uint16_t count, uint16_t index)
{
    mavlink_message_t message{};
    mavlink_msg_param_value_pack(1, 1, &message, name, value, type,
                                 count, index);
    return message;
}

void inject(MavlinkLink &link, QUdpSocket &peer,
            const mavlink_message_t &message)
{
    link.handleDatagram(serialize(message), QHostAddress::LocalHost,
                        peer.localPort());
}

// 2026-10-22 后 GCS 首条飞控心跳会主动请求遥测流（REQUEST_DATA_STREAM
// 与 SET_MESSAGE_INTERVAL 先于参数协议报文到达对端）——helper 循环读并
// 跳过这两类噪声，只把真实被测报文（PARAM_* 请求）返回给断言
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
// 非遥测流请求报文返回 false——说明被测路径非法发送了报文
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
    ParameterControl params;

    explicit Harness(bool enabled = true)
        : link(*[this]() { return links.ensureUdpLink(0) ? links.primaryLink()
                                                      : nullptr; }())
        , params(&links, &registry, enabled)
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

// M6（2026-10-26 评审）：单条读未获回包时补 2 次重发（共 3 次请求），
// 耗尽才收口失败——窄带数传首包丢失不再让操作员手动重试
void TestParameterControl::singleReadRetriesTwiceBeforeFailing()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(80);

    QVERIFY(harness.params.requestRead(QStringLiteral("BATT_CAPACITY")));

    // 等 3 个超时窗（80ms × 3）+ 余量：初次 + 2 次重发全部发出
    QTest::qWait(420);

    // 数 peer 收到的 PARAM_REQUEST_READ：初次 + 重发 = 3 条
    int requestCount = 0;
    while (harness.peer.hasPendingDatagrams()) {
        QByteArray datagram;
        datagram.resize(static_cast<int>(harness.peer.pendingDatagramSize()));
        harness.peer.readDatagram(datagram.data(), datagram.size());
        mavlink_message_t m{};
        mavlink_status_t st{};
        for (const char byte : datagram) {
            if (mavlink_parse_char(MAVLINK_COMM_2,
                                   static_cast<uint8_t>(byte),
                                   &m, &st) != MAVLINK_FRAMING_OK) {
                continue;
            }
            if (m.msgid == MAVLINK_MSG_ID_PARAM_REQUEST_READ) {
                ++requestCount;
            }
        }
    }
    QCOMPARE(requestCount, 3);
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(harness.params.statusText().contains(QStringLiteral("超时")));
}

void TestParameterControl::rejectsWithoutConnectedVehicle()
{
    Harness harness;

    QVERIFY(!harness.params.requestAll());
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkFailed));
    QVERIFY(!harness.params.statusText().isEmpty());
    QVERIFY(noUnexpectedMessages(harness.peer));
}

// 超长名（16 字符）：线上截断为前 15 字符继续流程，不再整条拒绝。
// 回包按截断名匹配 → 单条读正常收口。
void TestParameterControl::oversizedNameTruncatedOnRead()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.requestRead(QStringLiteral("ABCDEFGHIJKLMNOP"))); // 16 字符
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SinglePending));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_REQUEST_READ));
    mavlink_param_request_read_t read{};
    mavlink_msg_param_request_read_decode(&message, &read);
    QCOMPARE(QByteArray(read.param_id), QByteArray("ABCDEFGHIJKLMNO"));   // 截为 15 字符

    // 飞控按截断名回值 → pendingName（也是截断名）匹配成功
    inject(harness.link, harness.peer,
           paramValue("ABCDEFGHIJKLMNO", 1.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));
}

// 超长名写入：PARAM_SET 的 param_id 同样截为 15 字符，
// 回读校验/缓存键也用截断名（与写入侧处理完全一致）。
void TestParameterControl::oversizedNameTruncatedOnWrite()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.setParam(QStringLiteral("ABCDEFGHIJKLMNOP"), 2.0)); // 16 字符
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SinglePending));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_SET));
    mavlink_param_set_t set{};
    mavlink_msg_param_set_decode(&message, &set);
    QCOMPARE(QByteArray(set.param_id), QByteArray("ABCDEFGHIJKLMNO"));   // 截为 15 字符
    QCOMPARE(set.param_value, 2.0f);

    // 飞控按截断名回读值一致 → 写入成功，缓存键 = 截断名
    inject(harness.link, harness.peer,
           paramValue("ABCDEFGHIJKLMNO", 2.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));
    QCOMPARE(harness.params.paramValue(QStringLiteral("ABCDEFGHIJKLMNO")), 2.0);
}

// ===== 读取全部 =====

void TestParameterControl::requestAllCollectsValuesUntilQuiet()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkReading));

    // GCS → PARAM_REQUEST_LIST，目标 = 当前飞机
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_REQUEST_LIST));
    mavlink_param_request_list_t list{};
    mavlink_msg_param_request_list_decode(&message, &list);
    QCOMPARE(static_cast<int>(list.target_system), 1);
    QCOMPARE(static_cast<int>(list.target_component), 1);

    // 飞控流式回 3 个不同类型的参数
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 3, 0));
    inject(harness.link, harness.peer,
           paramValue("ARMING_CHECK", 1.0f, MAV_PARAM_TYPE_INT32, 3, 1));
    inject(harness.link, harness.peer,
           paramValue("ARMING_CHECK2", 2.0f, MAV_PARAM_TYPE_INT32, 3, 1));

    // 静默超时 → 全部收齐 → 成功
    QTest::qWait(150);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkSucceeded));
    QVERIFY(!harness.params.busy());
    QCOMPARE(harness.params.paramCount(), 3);
    QCOMPARE(harness.params.progressReceived(), 3);
    QCOMPARE(harness.params.paramValue(QStringLiteral("WPNAV_SPEED")), 100.0);
    QCOMPARE(harness.params.paramValue(QStringLiteral("ARMING_CHECK")), 1.0);
}

void TestParameterControl::duplicateValuesOverwrite()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));   // 收走 REQUEST_LIST
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 120.0f, MAV_PARAM_TYPE_REAL32, 1, 0));

    QTest::qWait(150);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkSucceeded));
    QCOMPARE(harness.params.paramCount(), 1);
    QCOMPARE(harness.params.paramValue(QStringLiteral("WPNAV_SPEED")), 120.0);
}

// PC-BULK：静默判完成无法区分"全部收齐"与"流中途断"。
// PARAM_VALUE 自带 param_count（飞控报告总数）—— 收到数 < 总数时，
// 文案必须明示不完整，不能把"已读取 3 项"包装成完整结果。
void TestParameterControl::bulkPartialStreamFlagsIncompleteness()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));   // 收走 REQUEST_LIST
    // 飞控报告共 10 项，但流在第 3 项后中断
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.0f, MAV_PARAM_TYPE_REAL32, 10, 0));
    inject(harness.link, harness.peer,
           paramValue("B_PARAM", 2.0f, MAV_PARAM_TYPE_REAL32, 10, 1));
    inject(harness.link, harness.peer,
           paramValue("C_PARAM", 3.0f, MAV_PARAM_TYPE_REAL32, 10, 2));

    QTest::qWait(150);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkSucceeded));
    QCOMPARE(harness.params.paramCount(), 3);
    // 不完整必须在状态文案里可见
    QVERIFY(harness.params.statusText().contains(QStringLiteral("10")));
    QVERIFY(harness.params.statusText().contains(QStringLiteral("不完整")));
}

void TestParameterControl::requestAllRejectsWhileBusy()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(3000);

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());

    // bulk 读取进行中：单读/写必须被拒
    QVERIFY(!harness.params.requestRead(QStringLiteral("WPNAV_SPEED")));
    QVERIFY(!harness.params.setParam(QStringLiteral("WPNAV_SPEED"), 1.0));
    QVERIFY(harness.params.busy());
}

void TestParameterControl::paramListFiltersAndSorts()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));
    inject(harness.link, harness.peer,
           paramValue("B_PARAM", 2.0f, MAV_PARAM_TYPE_REAL32, 3, 1));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.0f, MAV_PARAM_TYPE_REAL32, 3, 0));
    inject(harness.link, harness.peer,
           paramValue("C_OTHER", 3.0f, MAV_PARAM_TYPE_REAL32, 3, 2));
    QTest::qWait(150);

    // 全量：按名称升序
    const QVariantList all = harness.params.paramList(QStringLiteral(""));
    QCOMPARE(all.size(), 3);
    QCOMPARE(all.at(0).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("A_PARAM"));
    QCOMPARE(all.at(1).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("B_PARAM"));
    QCOMPARE(all.at(2).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("C_OTHER"));
    // 过滤：子串匹配
    const QVariantList filtered = harness.params.paramList(QStringLiteral("PARAM"));
    QCOMPARE(filtered.size(), 2);
}

// ===== 单条读 =====

void TestParameterControl::requestReadSucceedsOnMatch()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.requestRead(QStringLiteral("WPNAV_SPEED")));
    QVERIFY(harness.params.busy());
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SinglePending));

    // GCS → PARAM_REQUEST_READ（按 id 读，index=-1）
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_REQUEST_READ));
    mavlink_param_request_read_t read{};
    mavlink_msg_param_request_read_decode(&message, &read);
    QCOMPARE(QByteArray(read.param_id), QByteArray("WPNAV_SPEED"));
    QCOMPARE(static_cast<int>(read.target_system), 1);

    // 飞控回值 → 匹配成功
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));
    QVERIFY(!harness.params.busy());
    QCOMPARE(harness.params.paramValue(QStringLiteral("WPNAV_SPEED")), 100.0);
}

void TestParameterControl::requestReadTimesOut()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(20);

    QVERIFY(harness.params.requestRead(QStringLiteral("WPNAV_SPEED")));
    QTest::qWait(150);
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(!harness.params.busy());
    QVERIFY(harness.params.statusText().contains(QStringLiteral("超时")));
}

// ===== 写 =====

void TestParameterControl::setParamSucceedsOnVerifiedValue()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.setParam(QStringLiteral("WPNAV_SPEED"), 120.0));
    QVERIFY(harness.params.busy());

    // GCS → PARAM_SET：名称/值/类型（无缓存时默认 REAL32）
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_SET));
    mavlink_param_set_t set{};
    mavlink_msg_param_set_decode(&message, &set);
    QCOMPARE(QByteArray(set.param_id), QByteArray("WPNAV_SPEED"));
    QCOMPARE(set.param_value, 120.0f);
    QCOMPARE(static_cast<int>(set.param_type),
             static_cast<int>(MAV_PARAM_TYPE_REAL32));

    // 飞控回读值一致 → 成功
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 120.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));
    QVERIFY(!harness.params.busy());
}

void TestParameterControl::setParamFailsOnMismatch()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.setParam(QStringLiteral("WPNAV_SPEED"), 120.0));
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));   // 收走 PARAM_SET

    // 回读值与期望不符 → 失败（文案含期望/实际）
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(!harness.params.busy());
    QVERIFY(harness.params.statusText().contains(QStringLiteral("120")));
    QVERIFY(harness.params.statusText().contains(QStringLiteral("100")));
}

void TestParameterControl::setParamTimesOut()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(20);

    QVERIFY(harness.params.setParam(QStringLiteral("WPNAV_SPEED"), 120.0));
    QTest::qWait(150);
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(!harness.params.busy());
}

void TestParameterControl::setParamRejectsWhileBusy()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(3000);

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());
    QVERIFY(!harness.params.setParam(QStringLiteral("WPNAV_SPEED"), 1.0));
}

// busy 冲突：bulk 读取进行中再调 requestAll 必须被拒，但绝不能停
// 进行中 bulk 的静默判完成定时器（否则 bulk 永远停在 Reading）。
void TestParameterControl::busyConflictDoesNotAbortActiveOperation()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());

    // bulk 进行中：并发 requestAll 被拒
    QVERIFY(!harness.params.requestAll());
    QVERIFY(harness.params.busy());   // 进行中操作不受影响

    // 注入一个值 → quietTimer 重启 → 静默超时后 bulk 正常收口
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QTest::qWait(150);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkSucceeded));
    QVERIFY(!harness.params.busy());
}

// QML 端 parseFloat 对非法输入回 NaN：不能把非有限数发给飞控
void TestParameterControl::setParamRejectsNonFiniteValue()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    QVERIFY(!harness.params.setParam(QStringLiteral("WPNAV_SPEED"),
                                     qQNaN()));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(!harness.params.setParam(QStringLiteral("WPNAV_SPEED"),
                                     qInf()));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleFailed));
    QVERIFY(!harness.params.busy());
    QVERIFY(noUnexpectedMessages(harness.peer));   // 一个包都没发出去
}

// ===== 链路 =====

void TestParameterControl::linkLossAbortsBulkRead()
{
    Harness harness;
    harness.link.setHeartbeatTimeoutMs(30);
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(3000);

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());

    // 心跳超时 → 链路断开 → bulk 读取立即失败
    QTest::qWait(300);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkFailed));
    QVERIFY(!harness.params.busy());
    QVERIFY(harness.params.statusText().contains(QStringLiteral("链路")));
}

// 切机：参数缓存按飞机隔离。A 机参数不能在切到 B 机后继续显示/写入。
void TestParameterControl::switchingVehicleClearsCache()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);

    // A 机（sysid 1）读取到 1 项参数
    QVERIFY(harness.params.requestAll());
    inject(harness.link, harness.peer,
           paramValue("WPNAV_SPEED", 100.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QTest::qWait(150);
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkSucceeded));
    QCOMPARE(harness.params.paramCount(), 1);

    // A 机失联被回收（current → nullptr），B 机上线占用 current
    harness.registry.setRemovalTimeoutMs(20);
    QTest::qWait(60);
    harness.registry.expireStaleData();
    QVERIFY(harness.registry.current() == nullptr);
    inject(harness.link, harness.peer, heartbeatFrom(2));

    // 切机后缓存必须清空
    QCOMPARE(harness.params.paramCount(), 0);
    QVERIFY(harness.params.statusText().contains(QStringLiteral("切换飞机")));
}

// 切机时进行中的 bulk 读取必须中止（目标 sysid 已换，继续等只会
// 收到错机的包或永远静默）。
void TestParameterControl::switchingVehicleAbortsActiveOperation()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(3000);   // bulk 不被静默收口

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());

    // bulk 进行中：A 机被回收、B 机上线 → 切机中止
    harness.registry.setRemovalTimeoutMs(20);
    QTest::qWait(60);
    harness.registry.expireStaleData();
    inject(harness.link, harness.peer, heartbeatFrom(2));

    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkFailed));
    QVERIFY(!harness.params.busy());
}

// 当前机静默被回收（current→null）时进行中的 bulk 必须中止（排查轮 C1）：
// 目标机已从 registry 消失，静默判完成会误报"读取成功"（回包永远不会来）。
// 与切机中止的差异：缓存保留（换电池/重启场景同机会回来），文案明示离线。
void TestParameterControl::vehicleRemovedAbortsActiveOperation()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(3000);   // bulk 不被静默收口

    QVERIFY(harness.params.requestAll());
    QVERIFY(harness.params.busy());

    // A 机静默超限被回收，无后继占用 → current→null
    harness.registry.setRemovalTimeoutMs(20);
    QTest::qWait(60);
    harness.registry.expireStaleData();

    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkFailed));
    QVERIFY(!harness.params.busy());
    QVERIFY(harness.params.statusText().contains(QStringLiteral("离线")));
}

// ===== 整型经 float 通道往返 =====

void TestParameterControl::integerRoundTrip()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setStepTimeoutMs(200);

    // 先读一次：让缓存记录 ARMING_CHECK 的 INT32 类型
    QVERIFY(harness.params.requestRead(QStringLiteral("ARMING_CHECK")));
    mavlink_message_t probe{};
    QVERIFY(receiveMessage(harness.peer, &probe));   // 收走 REQUEST_READ
    inject(harness.link, harness.peer,
           paramValue("ARMING_CHECK", 1.0f, MAV_PARAM_TYPE_INT32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));

    // 再写：PARAM_SET 应沿用缓存中的 INT32 类型
    QVERIFY(harness.params.setParam(QStringLiteral("ARMING_CHECK"), 1.0));

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    mavlink_param_set_t set{};
    mavlink_msg_param_set_decode(&message, &set);
    QCOMPARE(static_cast<int>(set.param_type),
             static_cast<int>(MAV_PARAM_TYPE_INT32));

    inject(harness.link, harness.peer,
           paramValue("ARMING_CHECK", 1.0f, MAV_PARAM_TYPE_INT32, 1, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));
    QCOMPARE(harness.params.paramValue(QStringLiteral("ARMING_CHECK")), 1.0);
}

// ===== 参数备份/恢复（2026-11-06 设置页）=====

void TestParameterControl::exportWritesParamFile()
{
    QStandardPaths::setTestModeEnabled(true);
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);
    QDir(harness.params.paramsRoot()).removeRecursively();

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.5f, MAV_PARAM_TYPE_REAL32, 2, 0));
    inject(harness.link, harness.peer,
           paramValue("B_PARAM", 42.0f, MAV_PARAM_TYPE_INT32, 2, 1));
    QTest::qWait(150);
    QCOMPARE(harness.params.paramCount(), 2);

    // 文件名净化：空白与路径分隔符替换为下划线，自动补 .param
    QVERIFY(harness.params.exportParams(QStringLiteral("备份 A/1")));
    const QString path = harness.params.paramsRoot()
        + QStringLiteral("/备份_A_1.param");
    QVERIFY(QFile::exists(path));
    QFile file(path);
    QVERIFY(file.open(QIODevice::ReadOnly | QIODevice::Text));
    const QString content = QString::fromUtf8(file.readAll());
    file.close();
    QVERIFY(content.contains(QStringLiteral("# PlanMap")));
    QVERIFY(content.contains(QStringLiteral("A_PARAM,1.5")));
    QVERIFY(content.contains(QStringLiteral("B_PARAM,42")));

    // 列表能看到刚导出的文件（恢复对话框的数据源）
    const QVariantList files = harness.params.listParamFiles();
    QCOMPARE(files.size(), 1);
    QCOMPARE(files.at(0).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("备份_A_1.param"));
    QDir(harness.params.paramsRoot()).removeRecursively();
}

void TestParameterControl::restoreWritesChangedParamsSequentially()
{
    QStandardPaths::setTestModeEnabled(true);
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);
    harness.params.setStepTimeoutMs(200);
    QDir(harness.params.paramsRoot()).removeRecursively();

    // 建立缓存基线：A=1 / B=2
    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.0f, MAV_PARAM_TYPE_REAL32, 2, 0));
    inject(harness.link, harness.peer,
           paramValue("B_PARAM", 2.0f, MAV_PARAM_TYPE_REAL32, 2, 1));
    QTest::qWait(150);
    QCOMPARE(harness.params.paramCount(), 2);

    // 恢复文件：A 需写、B 与飞控一致（跳过）、Z 不在飞控（跳过）
    const QString path = harness.params.paramsRoot()
        + QStringLiteral("/restore.param");
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Text));
    file.write(QStringLiteral(
        "# backup\nA_PARAM,5\nB_PARAM,2  # 一致\nZ_UNKNOWN,9\n").toUtf8());
    file.close();

    QVERIFY(harness.params.startRestore(QStringLiteral("restore")));
    QCOMPARE(harness.params.restoreState(),
             static_cast<int>(ParameterControl::RestoreRunning));
    QCOMPARE(harness.params.restoreTotal(), 1);   // 只有 A 需要写

    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_SET));
    mavlink_param_set_t set{};
    mavlink_msg_param_set_decode(&message, &set);
    QCOMPARE(QByteArray(set.param_id), QByteArray("A_PARAM"));
    QCOMPARE(set.param_value, 5.0f);

    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 5.0f, MAV_PARAM_TYPE_REAL32, 2, 0));
    QCOMPARE(harness.params.restoreState(),
             static_cast<int>(ParameterControl::RestoreSucceeded));
    QCOMPARE(harness.params.restoreDone(), 1);
    QCOMPARE(harness.params.paramValue(QStringLiteral("A_PARAM")), 5.0);
    QVERIFY(!harness.params.busy());

    // 一致/未知项不产生任何 PARAM_SET
    QVERIFY(noUnexpectedMessages(harness.peer));
    QDir(harness.params.paramsRoot()).removeRecursively();
}

void TestParameterControl::restoreSkipsUnknownAndSameWithoutWriting()
{
    QStandardPaths::setTestModeEnabled(true);
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);
    QDir(harness.params.paramsRoot()).removeRecursively();

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.0f, MAV_PARAM_TYPE_REAL32, 1, 0));
    QTest::qWait(150);

    const QString path = harness.params.paramsRoot()
        + QStringLiteral("/skip.param");
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Text));
    file.write(QStringLiteral(
        "# 全部无需写入\nA_PARAM,1\nZ_UNKNOWN,9\nbrokenline\n").toUtf8());
    file.close();

    QVERIFY(harness.params.startRestore(QStringLiteral("skip")));
    QCOMPARE(harness.params.restoreState(),
             static_cast<int>(ParameterControl::RestoreSucceeded));
    QCOMPARE(harness.params.restoreTotal(), 0);
    QVERIFY(harness.params.statusText().contains(QStringLiteral("无需写入")));
    QVERIFY(harness.params.statusText().contains(QStringLiteral("无法解析")));
    QVERIFY(noUnexpectedMessages(harness.peer));
    QDir(harness.params.paramsRoot()).removeRecursively();
}

void TestParameterControl::restoreRequiresBaselineCache()
{
    Harness harness;
    harness.connectVehicle();
    // 未读取过参数：PARAM_SET 的类型无从得知，必须拒绝并给出明确指引
    QVERIFY(!harness.params.startRestore(QStringLiteral("anything")));
    QCOMPARE(harness.params.restoreState(),
             static_cast<int>(ParameterControl::RestoreFailed));
    QVERIFY(harness.params.statusText().contains(
        QStringLiteral("请先读取全部参数")));
    QVERIFY(!harness.params.busy());
}

void TestParameterControl::paramListMarksModifiedAgainstBaseline()
{
    Harness harness;
    harness.connectVehicle();
    harness.params.setQuietTimeoutMs(20);
    harness.params.setStepTimeoutMs(200);

    QVERIFY(harness.params.requestAll());
    mavlink_message_t drained{};
    QVERIFY(receiveMessage(harness.peer, &drained));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 1.0f, MAV_PARAM_TYPE_REAL32, 2, 0));
    inject(harness.link, harness.peer,
           paramValue("B_PARAM", 2.0f, MAV_PARAM_TYPE_REAL32, 2, 1));
    QTest::qWait(150);

    auto modifiedOf = [&harness](const QString &name) {
        const QVariantList list = harness.params.paramList(QString());
        for (const QVariant &entry : list) {
            const QVariantMap row = entry.toMap();
            if (row.value(QStringLiteral("name")).toString() == name) {
                return row.value(QStringLiteral("modified")).toBool();
            }
        }
        return true;   // 找不到按"已修改"处理，让断言失败可见
    };
    QVERIFY(!modifiedOf(QStringLiteral("A_PARAM")));
    QVERIFY(!modifiedOf(QStringLiteral("B_PARAM")));

    // 写 A 到 9 并确认 → 基线仍是读取时的 1，modified 变 true
    QVERIFY(harness.params.setParam(QStringLiteral("A_PARAM"), 9.0));
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    inject(harness.link, harness.peer,
           paramValue("A_PARAM", 9.0f, MAV_PARAM_TYPE_REAL32, 2, 0));
    QCOMPARE(harness.params.singleState(),
             static_cast<int>(ParameterControl::SingleSucceeded));

    QVERIFY(modifiedOf(QStringLiteral("A_PARAM")));
    QVERIFY(!modifiedOf(QStringLiteral("B_PARAM")));
}

// 连接后自动读取（2026-11-27 用户决策）：链路 + 心跳门禁就绪后，
// 延迟窗一到就自动发 PARAM_REQUEST_LIST，操作员不必手点"读取全部参数"。
void TestParameterControl::autoReadsParametersAfterConnect()
{
    Harness harness;
    harness.params.setAutoReadOnConnect(true);
    harness.params.setAutoReadDelayMs(50);
    harness.connectVehicle();

    // 跳过心跳触发的遥测流请求噪声，取第一条真实报文
    mavlink_message_t message{};
    QVERIFY(receiveMessage(harness.peer, &message));
    QCOMPARE(static_cast<int>(message.msgid),
             static_cast<int>(MAVLINK_MSG_ID_PARAM_REQUEST_LIST));
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkReading));
}

// 默认不自动读取：嵌入形态/测试用例不被参数流打扰；手动按钮永远是
// 显式入口（自动读取只是"连接后的一次便利"，不是常驻轮询）。
void TestParameterControl::autoReadDisabledByDefault()
{
    Harness harness;
    harness.params.setAutoReadDelayMs(30);
    harness.connectVehicle();
    QTest::qWait(250);
    QVERIFY(noUnexpectedMessages(harness.peer));
    QCOMPARE(harness.params.bulkState(),
             static_cast<int>(ParameterControl::BulkIdle));
}
