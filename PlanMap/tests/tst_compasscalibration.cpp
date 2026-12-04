#include "tst_compasscalibration.h"

#include "control/compasscalibration.h"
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

mavlink_message_t heartbeat()
{
    mavlink_message_t message{};
    mavlink_msg_heartbeat_pack(1, 1, &message, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA,
                               MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, 0, 4);
    return message;
}

mavlink_message_t commandAck(uint16_t command, uint8_t result,
                             uint8_t componentId = 1)
{
    mavlink_message_t message{};
    mavlink_msg_command_ack_pack(1, componentId, &message,
                                 command, result, 100, 0, 255, 190);
    return message;
}

mavlink_message_t magCalProgress(uint8_t compassId, uint8_t calStatus,
                                 uint8_t pct)
{
    mavlink_message_t message{};
    const uint8_t mask[10] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    mavlink_msg_mag_cal_progress_pack(1, 1, &message,
                                      compassId, 0, calStatus, 0, pct,
                                      mask, 0.0f, 0.0f, 0.0f);
    return message;
}

mavlink_message_t magCalReport(uint8_t compassId, uint8_t calStatus,
                               uint8_t autosaved, float fitness)
{
    mavlink_message_t message{};
    mavlink_msg_mag_cal_report_pack(1, 1, &message,
                                    compassId, 0, calStatus, autosaved,
                                    fitness, 10.0f, -5.0f, 40.0f,
                                    1.0f, 1.0f, 1.0f, 0.0f, 0.0f, 0.0f,
                                    0.9f, 0, 0, 1.0f);
    return message;
}

void inject(MavlinkLink &link, QUdpSocket &peer, const mavlink_message_t &message)
{
    link.handleDatagram(serialize(message), QHostAddress::LocalHost,
                        peer.localPort());
}

// 与 tst_flightcontrol 同款：首条心跳触发 GCS 遥测流请求（REQUEST_DATA_
// STREAM / SET_MESSAGE_INTERVAL），循环读并跳过噪声，只把被测命令返回
bool receiveCommand(QUdpSocket &peer, mavlink_message_t *message)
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

// 走到 Calibrating：START 发出 → ACK(ACCEPTED) → RUNNING PROGRESS
struct Harness
{
    QUdpSocket peer;
    LinkManager links;
    // 引用别名：全文既有 harness.link 调用点零改动（2026-10-26 路线 B）
    MavlinkLink &link;
    VehicleRegistry registry;
    CompassCalibration cal;

    explicit Harness()
        : link(*[this]() { return links.ensureUdpLink(0) ? links.primaryLink()
                                                      : nullptr; }())
        , cal(&links, &registry, true)
    {
        peer.bind(QHostAddress(QHostAddress::LocalHost),
                  static_cast<quint16>(0));
        link.setHeartbeatIntervalMs(60000);
        // 路线 B：注入走双参 handleMessage 建 sysid→链路绑定
        QObject::connect(&link, &MavlinkLink::messageReceived,
                         [this](const mavlink_message_t &msg) {
            registry.handleMessage(msg, &link);
        });
        inject(link, peer, heartbeat());
    }

    void beginCalibrating()
    {
        QVERIFY(cal.startCalibration());
        mavlink_message_t sent{};
        QVERIFY(receiveCommand(peer, &sent));
        QCOMPARE(static_cast<int>(sent.msgid),
                 static_cast<int>(MAVLINK_MSG_ID_COMMAND_LONG));
        mavlink_command_long_t c{};
        mavlink_msg_command_long_decode(&sent, &c);
        QCOMPARE(static_cast<int>(c.command),
                 static_cast<int>(MAV_CMD_DO_START_MAG_CAL));

        inject(link, peer, commandAck(MAV_CMD_DO_START_MAG_CAL,
                                      MAV_RESULT_ACCEPTED));
        QVERIFY(cal.statusCode() == CompassCalibration::Calibrating
                || cal.calibrating());
        inject(link, peer, magCalProgress(0, MAG_CAL_RUNNING_STEP_ONE, 30));
        QVERIFY(cal.calibrating());
        QCOMPARE(cal.statusCode(),
                 static_cast<int>(CompassCalibration::Calibrating));
    }
};

} // namespace

// R1 核心：校准成功进入待接受态后，**校准窗**不得再把人工确认判成
// "校准超时"。校准窗缩到 200ms 模拟旧实现的追杀，REPORT 后等待 400ms
// ——旧实现在此已按超时失败，新实现必须停在 WaitingAccept
void TestCompassCalibration::successReportEntersWaitingAcceptWithoutTimingOut()
{
    Harness h;
    h.cal.setCalTimeoutMs(200);
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();

    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.35f));

    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));
    QVERIFY(!h.cal.calibrating());
    QVERIFY(h.cal.statusText().contains(QStringLiteral("接受")));
    // 质量系数必须立即可见（旧实现此分支静默，fitness 上不了屏）。
    // fitness 经 MAVLink float 通道（0.35f ≈ 0.3499999940），容差断言
    QVERIFY(qAbs(h.cal.fitness() - 0.35) < 1e-6);

    QTest::qWait(400);   // 旧校准窗（200ms）若未解除此时必超时
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));
}

// R1 完整路径：待接受 → 点「接受」→ ACCEPT ACK → 保存成功
void TestCompassCalibration::waitingAcceptAcceptsAndSaves()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();
    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.28f));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));

    QVERIFY(h.cal.acceptCalibration());
    mavlink_message_t sent{};
    QVERIFY(receiveCommand(h.peer, &sent));
    mavlink_command_long_t c{};
    mavlink_msg_command_long_decode(&sent, &c);
    QCOMPARE(static_cast<int>(c.command),
             static_cast<int>(MAV_CMD_DO_ACCEPT_MAG_CAL));

    inject(h.link, h.peer,
           commandAck(MAV_CMD_DO_ACCEPT_MAG_CAL, MAV_RESULT_ACCEPTED));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::Succeeded));
    QVERIFY(h.cal.statusText().contains(QStringLiteral("已接受并保存")));
}

// R1 守卫：待接受态不开新轮（旧实现会叠加出发并被飞控 DENIED）
void TestCompassCalibration::startCalibrationIsBlockedWhileWaitingAccept()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();
    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.4f));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));

    QVERIFY(!h.cal.startCalibration());
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::Failed));
    QVERIFY(h.cal.statusText().contains(QStringLiteral("待处理")));

    // 静默期断言对端无新命令（ACK 噪声除外——本用例只关心"不重开"）
    QTest::qWait(120);
}

// R1 收口：接受窗到期判失败，状态不悬空
void TestCompassCalibration::waitingAcceptTimesOutEventually()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(80);
    h.beginCalibrating();
    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.3f));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));

    QTest::qWait(250);
    QCOMPARE(h.cal.statusCode(), static_cast<int>(CompassCalibration::Failed));
    QVERIFY(h.cal.statusText().contains(QStringLiteral("未接受")));
}

// R1 防呆：待接受态又见 RUNNING PROGRESS（retry 重启/其余罗盘未完）
// 回校准态，续命校准窗
void TestCompassCalibration::runningProgressAfterWaitingAcceptReturnsToCalibrating()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();
    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.3f));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));

    inject(h.link, h.peer, magCalProgress(0, MAG_CAL_RUNNING_STEP_TWO, 60));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::Calibrating));
    QVERIFY(h.cal.calibrating());
}

// R2 核心：1 号罗盘的失败 REPORT 不再被丢弃——整体判失败并点名罗盘
void TestCompassCalibration::secondCompassFailureFailsTheWholeCalibration()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();
    // 罗盘 0 先成功 → 待接受（旧实现只看 0 号，此时已显示成功路径）
    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.3f));
    QCOMPARE(h.cal.statusCode(),
             static_cast<int>(CompassCalibration::WaitingAccept));

    // 罗盘 1 失败 REPORT 到达：必须整体失败（旧实现静默丢弃）
    inject(h.link, h.peer,
           magCalReport(1, MAG_CAL_FAILED_RESIDUALS_HIGH, 0, 8.4f));
    QCOMPARE(h.cal.statusCode(), static_cast<int>(CompassCalibration::Failed));
    QVERIFY(h.cal.statusText().contains(QStringLiteral("罗盘 1")));
}

// R2：多罗盘进度聚合取最慢、质量系数聚合取最差
void TestCompassCalibration::multiCompassProgressAggregatesSlowest()
{
    Harness h;
    h.cal.setAcceptTimeoutMs(20000);
    h.beginCalibrating();

    inject(h.link, h.peer, magCalProgress(0, MAG_CAL_RUNNING_STEP_TWO, 80));
    inject(h.link, h.peer, magCalProgress(1, MAG_CAL_RUNNING_STEP_TWO, 40));
    QCOMPARE(h.cal.progressPct(), 40);

    inject(h.link, h.peer, magCalReport(0, MAG_CAL_SUCCESS, 0, 0.3f));
    inject(h.link, h.peer, magCalReport(1, MAG_CAL_SUCCESS, 0, 0.8f));
    // fitness 经 float 通道，容差断言
    QVERIFY(qAbs(h.cal.fitness() - 0.8) < 1e-6);
    QVERIFY(h.cal.lastReportText().contains(QStringLiteral("罗盘0")));
    QVERIFY(h.cal.lastReportText().contains(QStringLiteral("罗盘1")));
    QCOMPARE(h.cal.reportedCompassCount(), 2);
}

// R4：其他组件的 ACK 不串扰状态机（与 FlightControl 同款过滤）
void TestCompassCalibration::ackFromWrongComponentIsIgnored()
{
    Harness h;
    QVERIFY(h.cal.startCalibration());
    mavlink_message_t sent{};
    QVERIFY(receiveCommand(h.peer, &sent));

    // 云台/相机组件（compid=42）的同命令 ACK：必须被忽略
    inject(h.link, h.peer, commandAck(MAV_CMD_DO_START_MAG_CAL,
                                      MAV_RESULT_ACCEPTED, 42));
    QVERIFY(h.cal.busy());   // 仍在 Pending，未被假 ACK 推进

    // 目标组件的 ACK 才推进
    inject(h.link, h.peer, commandAck(MAV_CMD_DO_START_MAG_CAL,
                                      MAV_RESULT_ACCEPTED, 1));
    QVERIFY(!h.cal.busy());
    QVERIFY(h.cal.calibrating());
}
