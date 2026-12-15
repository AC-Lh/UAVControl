#include "apppaths.h"

#include <QDir>
#include <QStandardPaths>

QString AppPaths::tileCacheDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
           + QStringLiteral("/tiles");
}

QString AppPaths::chartsDir()
{
    // 与 ChartExporter 历史行为一致：Documents 缺失时回落到 home，
    // 不把图表写到根目录（Windows 下 "C:/PlanMap" 通常不可写）。
    const QString docs =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    return docs.isEmpty() ? QDir::homePath() + QStringLiteral("/PlanMap")
                          : docs + QStringLiteral("/PlanMap");
}

QString AppPaths::missionsDir()
{
    const QString base =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    // 与 chartsDir 同款兜底：Documents 缺失时回落 home，避免拼出根目录
    // "/PlanMap/missions"（Windows 下通常不可写，任务保存会静默失败）。
    const QString root = base.isEmpty()
        ? QDir::homePath() + QStringLiteral("/PlanMap")
        : base + QStringLiteral("/PlanMap");
    const QString dir = root + QStringLiteral("/missions");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::paramsDir()
{
    const QString base =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString root = base.isEmpty()
        ? QDir::homePath() + QStringLiteral("/PlanMap")
        : base + QStringLiteral("/PlanMap");
    const QString dir = root + QStringLiteral("/params");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::recordingsDir()
{
    const QString base =
        QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
    const QString root = base.isEmpty()
        ? QDir::homePath() + QStringLiteral("/PlanMap")
        : base + QStringLiteral("/PlanMap");
    const QString dir = root + QStringLiteral("/recordings");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::flightsDir()
{
    const QString base =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString dir = base + QStringLiteral("/PlanMap/flights");
    QDir().mkpath(dir);
    return dir;
}
