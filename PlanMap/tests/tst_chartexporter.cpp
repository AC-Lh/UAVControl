#include "tst_chartexporter.h"
#include "core/chartexporter.h"
#include "core/apppaths.h"

#include <QtTest>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QStandardPaths>
#include <QVariantMap>

void TestChartExporter::init()
{
    QVERIFY(m_dir.isValid());
    // 每个用例一个独立子目录：测试间互不污染（QDir::Time 排序断言需要）
    const QString sub = m_dir.path()
        + QString("/case%1_%2").arg(++m_run)
              .arg(QDateTime::currentMSecsSinceEpoch());
    QVERIFY(QDir().mkpath(sub));
    qputenv("PLANMAP_EXPORT_DIR", sub.toLocal8Bit());
}

void TestChartExporter::cleanup()
{
    qputenv("PLANMAP_EXPORT_DIR", "");
}

// 配置 profile 往返：export → read 内容一致（含嵌套数组/布尔）→
// delete → read 为空
void TestChartExporter::profileRoundtrip()
{
    ChartExporter exporter;

    QVariantMap field;
    field.insert(QStringLiteral("key"), QStringLiteral("alt"));
    field.insert(QStringLiteral("enabled"), false);
    field.insert(QStringLiteral("axis"), QStringLiteral("r"));
    QVariantList fields;
    fields.append(field);

    QVariantMap profile;
    profile.insert(QStringLiteral("version"), 1);
    profile.insert(QStringLiteral("chartWindowSec"), 900);
    profile.insert(QStringLiteral("fields"), fields);

    QVERIFY(exporter.exportProfile(QStringLiteral("roundtrip"), profile));

    const QVariantMap read = exporter.readProfile(QStringLiteral("roundtrip"));
    QCOMPARE(read.value(QStringLiteral("version")).toInt(), 1);
    QCOMPARE(read.value(QStringLiteral("chartWindowSec")).toInt(), 900);
    const QVariantList rf = read.value(QStringLiteral("fields")).toList();
    QCOMPARE(rf.size(), 1);
    QCOMPARE(rf.at(0).toMap().value(QStringLiteral("key")).toString(),
             QStringLiteral("alt"));
    QCOMPARE(rf.at(0).toMap().value(QStringLiteral("enabled")).toBool(), false);
    QCOMPARE(rf.at(0).toMap().value(QStringLiteral("axis")).toString(),
             QStringLiteral("r"));

    QVERIFY(exporter.deleteProfile(QStringLiteral("roundtrip")));
    QVERIFY(exporter.readProfile(QStringLiteral("roundtrip")).isEmpty());
    QVERIFY(!exporter.lastOk());
}

// 名字白名单：路径分隔符与点号全部剥除——即使调用方传入穿越串，
// 落盘位置也只能在导出目录内
void TestChartExporter::profileNameSanitized()
{
    QCOMPARE(ChartExporter::sanitizeProfileName(QStringLiteral("../../pwn/abc")),
             QStringLiteral("pwnabc"));
    QCOMPARE(ChartExporter::sanitizeProfileName(QStringLiteral("..")),
             QString());
    QCOMPARE(ChartExporter::sanitizeProfileName(QStringLiteral("my config v2")),
             QStringLiteral("myconfigv2"));
    QCOMPARE(ChartExporter::sanitizeProfileName(QStringLiteral("巡检配置-01")),
             QStringLiteral("巡检配置-01"));

    ChartExporter exporter;
    QVERIFY(exporter.exportProfile(QStringLiteral("../../../evil"),
                                   QVariantMap{{QStringLiteral("v"), 1}}));
    const QStringList jsons = QDir(exporter.defaultDir())
                                  .entryList(QStringList() << QStringLiteral("*.json"));
    QCOMPARE(jsons.size(), 1);
    QCOMPARE(jsons.first(), QStringLiteral("evil.json"));
}

// listProfiles 列出全部配置并按修改时间倒序（最新在前）
void TestChartExporter::listProfilesFindsExported()
{
    ChartExporter exporter;
    QVERIFY(exporter.exportProfile(QStringLiteral("older"), QVariantMap{{QStringLiteral("v"), 1}}));
    QVERIFY(exporter.exportProfile(QStringLiteral("newer"), QVariantMap{{QStringLiteral("v"), 2}}));

    // 显式拉开修改时间：同秒内创建的两个文件 mtime 可能相同，
    // QDir::Time 对相同 mtime 的排序是未定义的，不能拿去断言。
    // setFileTime 是实例方法，需先打开文件。
    const QString olderPath = exporter.defaultDir() + QStringLiteral("/older.json");
    QFile olderFile(olderPath);
    QVERIFY(olderFile.open(QIODevice::ReadWrite));
    QVERIFY(olderFile.setFileTime(QDateTime::currentDateTime().addSecs(-60),
                                  QFileDevice::FileModificationTime));
    olderFile.close();

    const QVariantList list = exporter.listProfiles();
    QCOMPARE(list.size(), 2);
    QCOMPARE(list.at(0).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("newer"));
    QCOMPARE(list.at(1).toMap().value(QStringLiteral("name")).toString(),
             QStringLiteral("older"));
}

// 剥空的名字（纯符号/纯点）拒绝，不产生任何文件
void TestChartExporter::rejectsEmptyAfterSanitize()
{
    ChartExporter exporter;
    QVERIFY(!exporter.exportProfile(QStringLiteral("...///..."), QVariantMap()));
    QVERIFY(exporter.listProfiles().isEmpty());
    QVERIFY(exporter.readProfile(QStringLiteral("...")).isEmpty());
    QVERIFY(!exporter.deleteProfile(QStringLiteral("...")));
}

// readProfile 大小上限（排查轮 D2）：>1MB 的配置文件拒绝读取并报明确原因
void TestChartExporter::readProfileRejectsOversizedFile()
{
    ChartExporter exporter;
    const QString path = exporter.defaultDir() + QStringLiteral("/huge.json");
    QFile huge(path);
    QVERIFY(huge.open(QIODevice::WriteOnly));
    huge.write("{\"pad\":\"");
    huge.write(QByteArray(1024 * 1024, 'a'));
    huge.write("\"}");
    huge.close();

    QVERIFY(exporter.readProfile(QStringLiteral("huge")).isEmpty());
    QVERIFY(!exporter.lastOk());
    QVERIFY(exporter.lastMessage().contains(QStringLiteral("1MB")));
    QFile::remove(path);
}

// CSV 公式注入守卫（排查轮 D8）：= + - @ 开头的非数字字段前置单引号；
// 负数与普通数字不受影响（数值列不能被破坏成文本）
void TestChartExporter::csvFormulaInjectionGuarded()
{
    ChartExporter exporter;
    const QString path = exporter.defaultDir() + QStringLiteral("/inject.csv");
    // 显式 QVariant 包装：QList::append(const QList&) 重载语义是**拼接元素**
    // 而非追加列表——rows.append(rowList) 会把行内 QString 直接拼进 rows
    //（本轮实测 firstType=QString 的教训），必须 QVariant(rowList) 整体包装
    QVariantList rowFormula; rowFormula.append(QStringLiteral("=1+1"));
    QVariantList rowNegative; rowNegative.append(QStringLiteral("-12.3"));
    QVariantList rowPlus; rowPlus.append(QStringLiteral("+cmd"));
    QVariantList rowPlain; rowPlain.append(QStringLiteral("5"));
    QVariantList rows;
    rows.append(QVariant(rowFormula));
    rows.append(QVariant(rowNegative));
    rows.append(QVariant(rowPlus));
    rows.append(QVariant(rowPlain));
    QVERIFY(exporter.exportCsv(path, QStringList{QStringLiteral("c")}, rows));

    QFile f(path);
    QVERIFY(f.open(QIODevice::ReadOnly));
    const QString text = QString::fromUtf8(f.readAll());
    f.close();
    QVERIFY(text.contains(QStringLiteral("'=1+1")));
    QVERIFY(text.contains(QStringLiteral("'+cmd")));
    QVERIFY(text.contains(QStringLiteral("-12.3")));
    // 单列 CSV 的 "5" 独占一行（行首无逗号）
    QVERIFY(text.contains(QStringLiteral("\n5\r\n")));
    QVERIFY(!text.contains(QStringLiteral("'-12.3")));
    QFile::remove(path);
}

// 路径单点（2026-12-03 R14）：这些目录名就是现场数据位置，
// 升级后看不到历史任务/录像/参数是最不可接受的回归，故逐字锚定。
void TestChartExporter::appPathsAreStable()
{
    const QString docs =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    QCOMPARE(AppPaths::missionsDir(),
             docs + QStringLiteral("/PlanMap/missions"));
    QCOMPARE(AppPaths::paramsDir(),
             docs + QStringLiteral("/PlanMap/params"));
    // Documents 缺失时才回 home（与 ChartExporter 历史行为一致）
    QVERIFY(AppPaths::chartsDir() == docs + QStringLiteral("/PlanMap")
            || AppPaths::chartsDir()
                   == QDir::homePath() + QStringLiteral("/PlanMap"));
    const QString movies =
        QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
    QCOMPARE(AppPaths::recordingsDir(),
             movies + QStringLiteral("/PlanMap/recordings"));
    QCOMPARE(AppPaths::tileCacheDir(),
             QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
                 + QStringLiteral("/tiles"));
}
