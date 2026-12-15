#include "tst_replayengine.h"

#include "core/apppaths.h"
#include "core/flightrecorder.h"
#include "core/replayengine.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "mavlinkchannel.h"
#include "player/sessionplayer.h"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QtTest>

#include <cmath>

namespace {

// tlog 记录 = 8 字节小端 uint64 时间戳 + 原始报文（与 FlightRecorder 同格式）
void appendRecord(QByteArray &out, quint64 us, const mavlink_message_t &msg)
{
    unsigned char buf[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t len = mavlink_msg_to_send_buffer(buf, &msg);
    Q_ASSERT(len > 0);
    for (int i = 0; i < 8; ++i)
        out.append(char((us >> (8 * i)) & 0xFF));
    out.append(reinterpret_cast<const char *>(buf), len);
}

// 写一个测试 tlog 到真实 flightsDir，返回文件名（便于 cleanup 删除）
QString writeTestTlog(const QByteArray &data)
{
    const QString name = QStringLiteral("_replay_test.tlog");
    QFile file(AppPaths::flightsDir() + QLatin1Char('/') + name);
    if (!file.open(QIODevice::WriteOnly))
        return QString();
    file.write(data);
    file.close();
    return name;
}

void removeTestTlog(const QString &name)
{
    QFile::remove(AppPaths::flightsDir() + QLatin1Char('/') + name);
}

// 三帧：心跳(armed/GUIDED) + 姿态 + 位置，时间戳 0/1s/2s
QByteArray buildTlog()
{
    QByteArray out;
    quint64 us = 0;

    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    appendRecord(out, us, hb);
    us += 1000000;

    mavlink_message_t att{};
    mavlink_msg_attitude_pack(1, 1, &att, 1000,
                              0.1f, 0.2f, 0.3f, 0.0f, 0.0f, 0.0f);
    appendRecord(out, us, att);
    us += 1000000;

    mavlink_message_t gpi{};
    mavlink_msg_global_position_int_pack(1, 1, &gpi, 2000,
                                         305000000, 1200000000, 10000, 5000,
                                         0, 0, 0, 90);
    appendRecord(out, us, gpi);
    return out;
}

bool waitForPlayback(ReplayEngine *engine, int timeoutMs)
{
    QElapsedTimer t;
    t.start();
    while (engine->playing() && t.elapsed() < timeoutMs)
        QTest::qWait(10);
    return !engine->playing();
}

} // namespace

void TestReplayEngine::openParsesTlogPacketCountAndDuration()
{
    const QString name = writeTestTlog(buildTlog());
    QVERIFY(!name.isEmpty());

    ReplayEngine engine;
    QVERIFY(engine.open(name));
    QCOMPARE(engine.packetCount(), 3);
    QCOMPARE(engine.durationMs(), qint64(2000));
    QVERIFY(!engine.playing());

    engine.close();
    removeTestTlog(name);
}

void TestReplayEngine::replayDrivesVehicleState()
{
    const QString name = writeTestTlog(buildTlog());
    QVERIFY(!name.isEmpty());

    ReplayEngine engine;
    VehicleRegistry registry;
    int replayed = 0;
    QObject::connect(&engine, &ReplayEngine::resetRequested, &registry,
                     [&]() { registry.reset(); });
    QObject::connect(&engine, &ReplayEngine::messageReplayed, &registry,
                     [&](const mavlink_message_t &msg) {
        ++replayed;
        registry.handleReplayMessage(msg);
    });

    QVERIFY(engine.open(name));
    engine.setSpeed(8.0);
    engine.play();
    QVERIFY(waitForPlayback(&engine, 3000));

    QCOMPARE(replayed, 3);
    VehicleState *v = registry.current();
    QVERIFY(v != nullptr);
    QCOMPARE(v->sysid(), 1);
    QVERIFY(v->armed());
    QVERIFY(v->attitudeReceived());
    QVERIFY(v->positionValid());
    QVERIFY(qAbs(v->lat() - 30.5) < 0.001);
    QVERIFY(qAbs(v->lon() - 120.0) < 0.001);

    engine.close();
    removeTestTlog(name);
}

void TestReplayEngine::seekRebuildsStateFromStart()
{
    const QString name = writeTestTlog(buildTlog());
    QVERIFY(!name.isEmpty());

    ReplayEngine engine;
    VehicleRegistry registry;
    int resets = 0;
    QObject::connect(&engine, &ReplayEngine::resetRequested, &registry,
                     [&]() { ++resets; registry.reset(); });
    QObject::connect(&engine, &ReplayEngine::messageReplayed, &registry,
                     [&](const mavlink_message_t &msg) {
        registry.handleReplayMessage(msg);
    });

    QVERIFY(engine.open(name));
    // 跳转到末尾：raw 流无快照，必须清空状态后从头快进重建
    engine.seekMs(2000);
    QVERIFY(resets >= 1);
    QCOMPARE(engine.positionMs(), qint64(2000));

    VehicleState *v = registry.current();
    QVERIFY(v != nullptr);
    QVERIFY(v->positionValid());
    QVERIFY(qAbs(v->lat() - 30.5) < 0.001);

    engine.close();
    removeTestTlog(name);
}

void TestReplayEngine::closeRestoresInactiveState()
{
    const QString name = writeTestTlog(buildTlog());
    QVERIFY(!name.isEmpty());

    ReplayEngine engine;
    QVERIFY(engine.open(name));
    QVERIFY(engine.isOpen());
    QCOMPARE(engine.packetCount(), 3);

    engine.close();
    QVERIFY(!engine.isOpen());
    QCOMPARE(engine.packetCount(), 0);
    QCOMPARE(engine.positionMs(), qint64(0));

    removeTestTlog(name);
}

void TestReplayEngine::flightRecorderWritesWallAnchorSidecar()
{
    FlightRecorder recorder;
    QVERIFY(recorder.start());
    QVERIFY(recorder.wallStartUs() > 0);
    const QString sessionName = QFileInfo(recorder.sessionDir()).fileName();
    QVERIFY(!sessionName.isEmpty());

    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    recorder.recordMessage(hb);
    recorder.stop();

    QVERIFY(recorder.wallEndUs() >= recorder.wallStartUs());
    // 一次飞行一个文件夹：data.tlog + .meta + session.json
    QVERIFY(QFile::exists(recorder.sessionDir() + QStringLiteral("/data.tlog")));
    QVERIFY(QFile::exists(recorder.filePath() + QStringLiteral(".meta")));
    QVERIFY(QFile::exists(recorder.sessionDir() + QStringLiteral("/session.json")));

    // listFlights 回填墙钟区间：name 现在是会话目录名
    QVariantList flights = recorder.listFlights();
    bool found = false;
    for (const QVariant &v : flights) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("name")).toString() != sessionName) {
            continue;
        }
        found = true;
        const qint64 ws = m.value(QStringLiteral("wallStartUs")).toLongLong();
        const qint64 we = m.value(QStringLiteral("wallEndUs")).toLongLong();
        QVERIFY(ws > 0);
        QVERIFY(we >= ws);
        QVERIFY(qAbs(ws - recorder.wallStartUs()) < 5000000);
    }
    QVERIFY(found);

    // 删除会话：整目录移除
    QVERIFY(recorder.removeFlight(sessionName));
    QVERIFY(!QFileInfo(recorder.sessionDir()).exists());
}

void TestReplayEngine::sessionPlayerAdvancesAt25Fps()
{
    // 造一个会话文件夹（数据 + 无视频）：验证独立播放器的 25 帧节拍
    const QString name = QStringLiteral("_session_player_test");
    const QString dir = AppPaths::flightsDir() + QLatin1Char('/') + name;
    QDir().mkpath(dir);
    QFile f(dir + QStringLiteral("/data.tlog"));
    QVERIFY(f.open(QIODevice::WriteOnly));
    f.write(buildTlog());
    f.close();

    SessionPlayer player;
    QVERIFY(player.openSession(name));
    QVERIFY(!player.hasVideo());          // 本会话没有视频，也应能回放数据
    QCOMPARE(player.durationMs(), 2000);
    QVERIFY(player.currentVehicle() != nullptr);
    QVERIFY(player.currentVehicle()->property("armed").toBool());

    player.setFps(25.0);
    player.play();
    QTest::qWait(600);                    // 约 15 个 40ms 节拍
    player.pause();

    const int pos = player.positionMs();
    // 期望 ≈600ms；放宽到 300~1000 容忍调度抖动（仍能证明"在按帧推进"）
    QVERIFY2(pos >= 300 && pos <= 1000, qPrintable(QString::number(pos)));

    player.close();
    QVERIFY(!player.isOpen());
    QVERIFY(player.currentVehicle() == nullptr);
    QDir(dir).removeRecursively();
}
