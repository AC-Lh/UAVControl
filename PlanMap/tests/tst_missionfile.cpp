#include "tst_missionfile.h"

#include "mission/missionfile.h"

#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QVariantMap>
#include <QtTest>

namespace {

QVariantList sampleWaypoints()
{
    // 两个航点：坐标取北京城区有效域（非原点——全零坐标会被
    // HOME_POSITION 哨兵逻辑拒绝，也不该出现在测试里）。
    return QVariantList{
        QVariantMap{ { "cmd", 16 }, { "lat", 39.9042 }, { "lon", 116.4074 }, { "alt", 50.0 } },
        QVariantMap{ { "cmd", 21 }, { "lat", 39.9050 }, { "lon", 116.4090 }, { "alt", 60.0 } }
    };
}

} // namespace

void TestMissionFile::saveLoadRoundTripPreservesWaypoints()
{
    QStandardPaths::setTestModeEnabled(true);   // 隔离真实文档目录
    MissionFile mf;
    const QString key = QStringLiteral("tst_roundtrip");

    // 清场：目录可能残留上次运行的文件
    QDir(mf.droneDir(key)).removeRecursively();

    QVERIFY(mf.saveWpl(key, QStringLiteral("tst_m"),
                       sampleWaypoints(), 39.9042, 116.4074, false));

    const QVariantList loaded = mf.loadWpl(key, QStringLiteral("tst_m"));
    QCOMPARE(loaded.size(), 2);
    // seq 从 1 重建（Home 行剥离，不占任务序号）
    QCOMPARE(loaded.at(0).toMap().value("seq").toInt(), 1);
    QCOMPARE(loaded.at(1).toMap().value("seq").toInt(), 2);
    QCOMPARE(loaded.at(0).toMap().value("cmd").toInt(), 16);
    QCOMPARE(loaded.at(1).toMap().value("cmd").toInt(), 21);
    QCOMPARE(loaded.at(0).toMap().value("lat").toDouble(), 39.9042);
    QCOMPARE(loaded.at(1).toMap().value("alt").toDouble(), 60.0);

    QDir(mf.droneDir(key)).removeRecursively();
}

void TestMissionFile::draftLifecycleAndRemoveClearsStaleDraft()
{
    QStandardPaths::setTestModeEnabled(true);
    MissionFile mf;
    const QString key = QStringLiteral("tst_draft");

    QDir(mf.droneDir(key)).removeRecursively();
    QVERIFY(!mf.hasDraft(key));

    // 保存草稿 → 有草稿；removeDraft → 无草稿（幂等：再删一次仍 true）
    QVERIFY(mf.saveWpl(key, QStringLiteral("_draft"),
                       sampleWaypoints(), 39.9042, 116.4074, false));
    QVERIFY(mf.hasDraft(key));
    // UX-ER-06：会话恢复卡摘要（exists/航点数/时间戳）
    const QVariantMap draft = mf.draftInfo(key);
    QCOMPARE(draft.value(QStringLiteral("exists")).toBool(), true);
    QCOMPARE(draft.value(QStringLiteral("waypoints")).toInt(), 2);
    QVERIFY(draft.value(QStringLiteral("modifiedMs")).toLongLong() > 0);
    QVERIFY(!draft.value(QStringLiteral("modifiedText")).toString().isEmpty());
    QVERIFY(mf.removeDraft(key));
    QVERIFY(!mf.hasDraft(key));
    QVERIFY(mf.removeDraft(key));   // 幂等

    // 核心回归（2026-10-27 "删除的航线重开复活"）：清草稿后读取必须为空
    QVERIFY(mf.loadWpl(key, QStringLiteral("_draft")).isEmpty());

    QDir(mf.droneDir(key)).removeRecursively();
}

void TestMissionFile::perDroneDirectoriesAreIsolated()
{
    QStandardPaths::setTestModeEnabled(true);
    MissionFile mf;
    const QString keyA = QStringLiteral("tst_droneA");
    const QString keyB = QStringLiteral("tst_droneB");

    QDir(mf.droneDir(keyA)).removeRecursively();
    QDir(mf.droneDir(keyB)).removeRecursively();

    // A 机保存 → B 机列表必须为空（草稿/任务按目录天然隔离）
    QVERIFY(mf.saveWpl(keyA, QStringLiteral("shared_name"),
                       sampleWaypoints(), 39.9042, 116.4074, false));
    QVERIFY(mf.listMissions(keyB).isEmpty());
    QCOMPARE(mf.listMissions(keyA).size(), 1);
    QVERIFY(!mf.hasDraft(keyB));   // A 的草稿不该让 B 误以为有

    QDir(mf.droneDir(keyA)).removeRecursively();
    QDir(mf.droneDir(keyB)).removeRecursively();
}

void TestMissionFile::planRoundTripMatchesQgcLayout()
{
    QStandardPaths::setTestModeEnabled(true);
    MissionFile mf;
    const QString key = QStringLiteral("tst_plan");
    QDir(mf.droneDir(key)).removeRecursively();

    QVERIFY(mf.savePlan(key, QStringLiteral("tst_plan_m"),
                        sampleWaypoints(), 39.9042, 116.4074, false));

    // 直接读 JSON 断言 QGC 结构（外部工具按这些键解析，改名即失效）：
    // fileType/version、mission.plannedHomePosition、items 的
    // type/command/frame/params[4..6]
    QFile f(mf.droneDir(key) + QStringLiteral("/tst_plan_m.plan"));
    QVERIFY(f.open(QIODevice::ReadOnly));
    const QJsonObject root = QJsonDocument::fromJson(f.readAll()).object();
    f.close();

    QCOMPARE(root.value(QStringLiteral("fileType")).toString(), QStringLiteral("Plan"));
    QCOMPARE(root.value(QStringLiteral("version")).toInt(), 1);

    const QJsonObject mission = root.value(QStringLiteral("mission")).toObject();
    const QJsonArray home = mission.value(QStringLiteral("plannedHomePosition")).toArray();
    QCOMPARE(home.size(), 3);
    QVERIFY(qAbs(home.at(0).toDouble() - 39.9042) < 1e-9);
    QVERIFY(qAbs(home.at(1).toDouble() - 116.4074) < 1e-9);

    const QJsonArray items = mission.value(QStringLiteral("items")).toArray();
    QCOMPARE(items.size(), 2);
    const QJsonObject first = items.at(0).toObject();
    QCOMPARE(first.value(QStringLiteral("type")).toString(), QStringLiteral("SimpleItem"));
    QCOMPARE(first.value(QStringLiteral("command")).toInt(), 16);
    // frame 3 = GLOBAL_RELATIVE_ALT：写成 MSL 会让 QGC/飞控把它当海拔
    QCOMPARE(first.value(QStringLiteral("frame")).toInt(), 3);
    const QJsonArray params = first.value(QStringLiteral("params")).toArray();
    QCOMPARE(params.size(), 7);
    QVERIFY(qAbs(params.at(4).toDouble() - 39.9042) < 1e-9);
    QVERIFY(qAbs(params.at(5).toDouble() - 116.4074) < 1e-9);
    QVERIFY(qAbs(params.at(6).toDouble() - 50.0) < 1e-9);

    // 往返保真（命令与高度不丢）
    const QVariantList loaded = mf.loadPlan(key, QStringLiteral("tst_plan_m"));
    QCOMPARE(loaded.size(), 2);
    QCOMPARE(loaded.at(0).toMap().value(QStringLiteral("cmd")).toInt(), 16);
    QCOMPARE(loaded.at(1).toMap().value(QStringLiteral("cmd")).toInt(), 21);
    QVERIFY(qAbs(loaded.at(1).toMap().value(QStringLiteral("alt")).toDouble() - 60.0) < 1e-9);

    // 非 Plan 的 JSON 不得被当作任务载入（避免把任意 JSON 当航线）
    QFile bogus(mf.droneDir(key) + QStringLiteral("/tst_bogus.plan"));
    QVERIFY(bogus.open(QIODevice::WriteOnly));
    bogus.write("{\"fileType\":\"NotAPlan\",\"mission\":{\"items\":[]}}");
    bogus.close();
    QVERIFY(mf.loadPlan(key, QStringLiteral("tst_bogus")).isEmpty());
    QVERIFY(!mf.lastOk());

    // 空航线拒绝保存（与 WPL 同语义）
    QVERIFY(!mf.savePlan(key, QStringLiteral("tst_empty"),
                         QVariantList(), 39.9042, 116.4074, false));

    QDir(mf.droneDir(key)).removeRecursively();
}
