#include "tst_replayengine.h"

#include "core/apppaths.h"
#include "core/flightrecorder.h"
#include "core/replayengine.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "mavlinkchannel.h"
#include "player/sessionplayer.h"
#include "video/videorecorder.h"

#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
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

bool writeFileBytes(const QString &path, const QByteArray &data)
{
    QFile f(path);
    if (!f.open(QIODevice::WriteOnly)) {
        return false;
    }
    const bool ok = f.write(data) == data.size();
    f.close();
    return ok;
}

void setMtime(const QString &path, const QDateTime &t)
{
    QFile f(path);
    if (f.open(QIODevice::ReadWrite)) {
        f.setFileTime(t, QFileDevice::FileModificationTime);
        f.close();
    }
}

int indexOfName(const QVariantList &list, const QString &name)
{
    for (int i = 0; i < list.size(); ++i) {
        if (list.at(i).toMap().value(QStringLiteral("name")).toString() == name) {
            return i;
        }
    }
    return -1;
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

void TestReplayEngine::flightRecorderPauseSkipsPackets()
{
    FlightRecorder recorder;
    QVERIFY(recorder.start());
    QVERIFY(!recorder.paused());
    const QString sessionName = QFileInfo(recorder.sessionDir()).fileName();

    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    recorder.recordMessage(hb);
    QCOMPARE(recorder.packetCount(), qulonglong(1));

    recorder.pause();
    QVERIFY(recorder.paused());
    QCOMPARE(recorder.statusText(), QStringLiteral("已暂停录制"));
    recorder.recordMessage(hb);
    QCOMPARE(recorder.packetCount(), qulonglong(1));   // 暂停期间不入盘

    recorder.pause();                                  // 幂等
    QCOMPARE(recorder.packetCount(), qulonglong(1));
    recorder.resume();
    QVERIFY(!recorder.paused());
    QCOMPARE(recorder.statusText(), QStringLiteral("记录中"));
    recorder.recordMessage(hb);
    QCOMPARE(recorder.packetCount(), qulonglong(2));

    recorder.stop();
    QVERIFY(!recorder.paused());
    QVERIFY(recorder.removeFlight(sessionName));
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

void TestReplayEngine::sessionPlayerDetectsDataGap()
{
    const QString name = QStringLiteral("_session_player_gap_test");
    const QString dir = AppPaths::flightsDir() + QLatin1Char('/') + name;
    QDir().mkpath(dir);

    QByteArray out;
    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    appendRecord(out, 0, hb);
    // 断档期间地面站自己仍在周期性发心跳：不能被 GCS 报文续命
    mavlink_message_t gcsHb{};
    mavlink_msg_heartbeat_pack(255, 190, &gcsHb, MAV_TYPE_GCS,
                               MAV_AUTOPILOT_INVALID, 0, 0, 0);
    appendRecord(out, 1500000, gcsHb);
    mavlink_message_t att{};
    mavlink_msg_attitude_pack(1, 1, &att, 1000, 0.1f, 0.2f, 0.3f, 0, 0, 0);
    appendRecord(out, 3000000, att);

    QFile f(dir + QStringLiteral("/data.tlog"));
    QVERIFY(f.open(QIODevice::WriteOnly));
    f.write(out);
    f.close();

    SessionPlayer player;
    QVERIFY(player.openSession(name));
    // 定位到两包之间的空白段：距最近重放报文 >1s → dataStale=true
    player.seekMs(1500);
    QVERIFY(player.property("dataStale").toBool());
    // 跳到第二包时刻：新报文到达 → dataStale 复位
    player.seekMs(3000);
    QVERIFY(!player.property("dataStale").toBool());

    player.close();
    QDir(dir).removeRecursively();
}

void TestReplayEngine::sessionPlayerIgnoresGcsTraffic()
{
    // 真实 tlog 是双向录制：含地面站 sysid=255 的命令与心跳。回放必须
    // 隔离这些报文，否则 GCS 心跳（custom_mode=0/base_mode=0）会把飞控的
    // GUIDED/已解锁覆盖成 STABILIZE/未解锁，系统号也会 1/255 抖动。
    const QString name = QStringLiteral("_session_player_gcs_test");
    const QString dir = AppPaths::flightsDir() + QLatin1Char('/') + name;
    QDir().mkpath(dir);

    QByteArray out;
    quint64 us = 0;
    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    appendRecord(out, us, hb);
    us += 500000;
    mavlink_message_t gcsHb{};
    mavlink_msg_heartbeat_pack(255, 190, &gcsHb, MAV_TYPE_GCS,
                               MAV_AUTOPILOT_INVALID, 0, 0, 0);
    appendRecord(out, us, gcsHb);
    us += 500000;
    mavlink_message_t att{};
    mavlink_msg_attitude_pack(1, 1, &att, 1000, 0.1f, 0.2f, 0.3f, 0, 0, 0);
    appendRecord(out, us, att);
    us += 500000;
    mavlink_message_t cmd{};
    mavlink_msg_command_long_pack(255, 190, &cmd, 1, 1,
                                  MAV_CMD_COMPONENT_ARM_DISARM, 0,
                                  0, 0, 0, 0, 0, 0, 0);
    appendRecord(out, us, cmd);

    QFile f(dir + QStringLiteral("/data.tlog"));
    QVERIFY(f.open(QIODevice::WriteOnly));
    f.write(out);
    f.close();

    SessionPlayer player;
    QVERIFY(player.openSession(name));
    QCOMPARE(player.durationMs(), 1500);
    player.seekMs(1500);

    QObject *v = player.currentVehicle();
    QVERIFY(v != nullptr);
    QCOMPARE(v->property("sysid").toInt(), 1);
    QVERIFY(v->property("armed").toBool());
    QCOMPARE(v->property("flightMode").toString(), QStringLiteral("GUIDED"));

    player.close();
    QDir(dir).removeRecursively();
}

void TestReplayEngine::sessionPlayerVideoSeekAndDuration()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg：视频回放用例不可用");
#endif
    const QString name = QStringLiteral("_session_player_video_test");
    const QString dir = AppPaths::flightsDir() + QLatin1Char('/') + name;
    QDir(dir).removeRecursively();
    QVERIFY(QDir().mkpath(dir));

    // 数据：3 包跨度 2s（绝对时间戳，供与视频 .meta 墙钟对齐）
    const qint64 dataFirstUs = 1798440000000000LL;
    QByteArray out;
    quint64 us = quint64(dataFirstUs);
    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack(1, 1, &hb, MAV_TYPE_QUADROTOR,
                               MAV_AUTOPILOT_ARDUPILOTMEGA, 128, 4, 4);
    appendRecord(out, us, hb);
    us += 1000000;
    mavlink_message_t att{};
    mavlink_msg_attitude_pack(1, 1, &att, 1000,
                              0.1f, 0.2f, 0.3f, 0, 0, 0);
    appendRecord(out, us, att);
    us += 1000000;
    mavlink_message_t gpi{};
    mavlink_msg_global_position_int_pack(1, 1, &gpi, 2000,
                                         305000000, 1200000000, 10000, 5000,
                                         0, 0, 0, 90);
    appendRecord(out, us, gpi);
    {
        QFile f(dir + QStringLiteral("/data.tlog"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(out);
        f.close();
    }

    // 视频：3 个关键帧包（PTS 0 / 0.5s / 1s），64×48 H.264 样本
    //（与 tst_videorecorder 同一黑场样本，避免测试依赖编码器）
    const QByteArray annexb = QByteArray::fromBase64(QByteArray(
        "AAAAAWdkEAqsuI9gIgAAAwACAAADABQIAAAAAWjuDyyLAAABBgX//0zcRem95tlIt5Ys2CDZI+7v"
        "eDI2NCAtIGNvcmUgMTY1IC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMt"
        "MjAyNSAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFj"
        "PTEgcmVmPTEgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4MzoweDExMyBtZT1oZXggc3VibWU9NyBw"
        "c3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0wIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0x"
        "IHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hy"
        "b21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhy"
        "ZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0"
        "cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlpbnQ9MSBrZXlpbnRfbWluPTEg"
        "c2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjPWNyZiBtYnRyZWU9MCBjcmY9MjMuMCBxY29t"
        "cD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAA"
        "gAAAAWWIhAS//vet34FNwys1a7pXOLSVreQDky2wRNS/AAAAAWdkEAqsuI9gIgAAAwACAAADABQI"
        "AAAAAWjuDyyLAAABZYiCAX/+99S3zLLuByK2C6j3opyMge4MGVGifIJ4AAAAAWdkEAqsuI9gIgAA"
        "AwACAAADABQIAAAAAWjuDyyLAAABZYiEBf/+99S3zLLuByK2C6j3opyMge4MGVGifIJ5"));
    {
        VideoRecorder rec;
        rec.setOutputDir(dir);
        QVERIFY(rec.start());
        rec.onFrame(VideoRecorder::CodecH264, annexb, 90000);
        rec.onFrame(VideoRecorder::CodecH264, annexb, 90000 + 45000);
        rec.onFrame(VideoRecorder::CodecH264, annexb, 90000 + 90000);
        rec.stop();
    }
    QVERIFY2(QFileInfo(dir + QStringLiteral("/video.ts")).size() > 0,
             "视频样本没有落盘");

    // 视频起点比数据晚 500ms、覆盖 1s（到 1.5s 结束），数据总长 2s：
    // 旧实现会把总时长截成视频末尾 1.5s，导致数据尾段不可回放。
    {
        QJsonObject meta;
        meta.insert(QStringLiteral("wallStartUs"),
                    static_cast<double>(dataFirstUs + 500000));
        meta.insert(QStringLiteral("wallEndUs"),
                    static_cast<double>(dataFirstUs + 1500000));
        QFile mf(dir + QStringLiteral("/video.ts.meta"));
        QVERIFY(mf.open(QIODevice::WriteOnly));
        mf.write(QJsonDocument(meta).toJson(QJsonDocument::Compact));
        mf.close();
    }

    SessionPlayer player;
    QVERIFY2(player.openSession(name), qPrintable(player.statusText()));
    QVERIFY(player.hasVideo());
    QCOMPARE(player.durationMs(), 2000);       // 保持数据跨度，不被视频截断
    QCOMPARE(player.videoStartMs(), 500);      // 视频起点提示基准
    QVERIFY(!player.hasFrame());               // 0 点在视频起点前，无对应画面

    // 向前跳入视频区间：TS 关键帧定位应解出画面
    player.seekMs(700);
    QTRY_VERIFY_WITH_TIMEOUT(player.hasFrame(), 3000);
    QCOMPARE(player.frame().size(), QSize(64, 48));

    // 跳到数据末尾（视频已在 1.5s 结束）：数据仍可走到 2s，视频结束置位
    player.seekMs(2000);
    QTRY_VERIFY_WITH_TIMEOUT(player.videoEnded(), 3000);
    QVERIFY(player.currentVehicle() != nullptr);
    QVERIFY(player.currentVehicle()->property("positionValid").toBool());

    // 向后跳回视频前段：重建后仍能解出画面
    player.seekMs(600);
    QTRY_VERIFY_WITH_TIMEOUT(player.hasFrame(), 3000);

    player.close();
    QDir(dir).removeRecursively();
}

void TestReplayEngine::replayRejectsOversizedTlog()
{
    const QString name = QStringLiteral("_replay_oversized.tlog");
    const QString path = AppPaths::flightsDir() + QLatin1Char('/') + name;
    QFile::remove(path);
    {
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly));
        QVERIFY(f.resize(256LL * 1024 * 1024 + 1));
        f.close();
    }
    ReplayEngine engine;
    QVERIFY(!engine.open(name));
    QVERIFY(engine.statusText().contains(QStringLiteral("过大")));
    QVERIFY(!engine.isOpen());
    QFile::remove(path);
}

void TestReplayEngine::sessionListMergesLegacyAndProtectsRecording()
{
    const QString legacyName = QStringLiteral("_legacy_order_test.tlog");
    const QString sessionName = QStringLiteral("flight_order_test");
    const QString root = AppPaths::flightsDir();
    const QString legacyPath = root + QLatin1Char('/') + legacyName;
    const QString sessionDir = root + QLatin1Char('/') + sessionName;
    QFile::remove(legacyPath);
    QDir(sessionDir).removeRecursively();
    QVERIFY(QDir().mkpath(sessionDir));

    QVERIFY(writeFileBytes(legacyPath, buildTlog()));
    QVERIFY(writeFileBytes(sessionDir + QStringLiteral("/data.tlog"),
                           buildTlog()));
    {
        QJsonObject sj;
        sj.insert(QStringLiteral("wallStartUs"), 1798440000000000.0);
        sj.insert(QStringLiteral("wallEndUs"), 1798440002000000.0);
        QVERIFY(writeFileBytes(sessionDir + QStringLiteral("/session.json"),
                               QJsonDocument(sj).toJson(QJsonDocument::Compact)));
    }

    const QDateTime now = QDateTime::currentDateTime();
    setMtime(legacyPath, now.addSecs(-120));
    setMtime(sessionDir + QStringLiteral("/data.tlog"), now.addSecs(-60));

    FlightRecorder recorder;
    SessionPlayer player;
    // 新会话在前、旧格式 tlog 在后（合并排序，不再把旧格式统一追加末尾）
    {
        const QVariantList flights = recorder.listFlights();
        const int iS = indexOfName(flights, sessionName);
        const int iL = indexOfName(flights, legacyName);
        QVERIFY(iS >= 0 && iL >= 0);
        QVERIFY2(iS < iL, "newer session must sort before older legacy tlog");

        const QVariantList sessions = player.listSessions();
        const int jS = indexOfName(sessions, sessionName);
        const int jL = indexOfName(sessions, legacyName);
        QVERIFY(jS >= 0 && jL >= 0);
        QVERIFY2(jS < jL, "newer session must sort before older legacy tlog");
    }
    // 反转修改时间：旧格式 tlog 变成最新 → 应排在会话前（openFlightReplayLatest
    // 取首项即真正的最近一次）
    setMtime(legacyPath, now.addSecs(-10));
    setMtime(sessionDir + QStringLiteral("/data.tlog"), now.addSecs(-300));
    {
        const QVariantList flights = recorder.listFlights();
        QVERIFY(indexOfName(flights, legacyName)
                < indexOfName(flights, sessionName));
        const QVariantList sessions = player.listSessions();
        QVERIFY(indexOfName(sessions, legacyName)
                < indexOfName(sessions, sessionName));
    }
    // 录制中保护：session.json 未封口（wallEndUs=0）+ data.tlog 刚修改
    {
        QJsonObject sj;
        sj.insert(QStringLiteral("wallStartUs"), 1798440000000000.0);
        sj.insert(QStringLiteral("wallEndUs"), 0.0);
        QVERIFY(writeFileBytes(sessionDir + QStringLiteral("/session.json"),
                               QJsonDocument(sj).toJson(QJsonDocument::Compact)));
    }
    setMtime(sessionDir + QStringLiteral("/data.tlog"), now);
    {
        const QVariantList sessions = player.listSessions();
        const int iS = indexOfName(sessions, sessionName);
        QVERIFY(iS >= 0);
        QVERIFY(sessions.at(iS).toMap().value(QStringLiteral("recording")).toBool());
        // 同进程"回放本次"仍允许打开录制中会话（列表/独立播放器用 recording 标记禁用入口）
        QVERIFY2(player.openSession(sessionName), qPrintable(player.statusText()));
        player.close();
    }
    // 未封口但早已停写（崩溃残留）不算录制中，仍可回放
    setMtime(sessionDir + QStringLiteral("/data.tlog"), now.addSecs(-60));
    {
        const QVariantList sessions = player.listSessions();
        const int iS = indexOfName(sessions, sessionName);
        QVERIFY(iS >= 0);
        QVERIFY(!sessions.at(iS).toMap().value(QStringLiteral("recording")).toBool());
        QVERIFY2(player.openSession(sessionName), qPrintable(player.statusText()));
        player.close();
    }
    QFile::remove(legacyPath);
    QDir(sessionDir).removeRecursively();
}
