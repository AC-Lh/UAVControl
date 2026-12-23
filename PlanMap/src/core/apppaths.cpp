#include "apppaths.h"

#include <QDir>
#include <QStandardPaths>

namespace {

// 目录类配置外化（2026-12-22）：环境变量优先，未配置/空白保持历史默认路径。
// 默认值不变，升级后历史任务/录像/参数/缓存仍按原位置读取。
QString envDir(const char *name)
{
    return qEnvironmentVariable(name).trimmed();
}

QString dataRoot()
{
    const QString overrideDir = envDir("PLANMAP_DATA_DIR");
    if (!overrideDir.isEmpty())
        return overrideDir;
    // 与 ChartExporter 历史行为一致：Documents 缺失时回落到 home，
    // 不把图表写到根目录（Windows 下 "C:/PlanMap" 通常不可写）。
    const QString docs =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    return docs.isEmpty() ? QDir::homePath() + QStringLiteral("/PlanMap")
                          : docs + QStringLiteral("/PlanMap");
}

QString recordingsRoot()
{
    const QString overrideDir = envDir("PLANMAP_RECORDINGS_DIR");
    if (!overrideDir.isEmpty())
        return overrideDir;
    const QString movies =
        QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
    return movies.isEmpty() ? QDir::homePath() + QStringLiteral("/PlanMap")
                            : movies + QStringLiteral("/PlanMap");
}

} // namespace

QString AppPaths::tileCacheDir()
{
    const QString overrideDir = envDir("PLANMAP_TILE_CACHE_DIR");
    if (!overrideDir.isEmpty())
        return overrideDir;
    return QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
           + QStringLiteral("/tiles");
}

QString AppPaths::chartsDir()
{
    return dataRoot();
}

QString AppPaths::missionsDir()
{
    const QString dir = dataRoot() + QStringLiteral("/missions");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::paramsDir()
{
    const QString dir = dataRoot() + QStringLiteral("/params");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::recordingsDir()
{
    const QString dir = recordingsRoot() + QStringLiteral("/recordings");
    QDir().mkpath(dir);
    return dir;
}

QString AppPaths::flightsDir()
{
    const QString dir = dataRoot() + QStringLiteral("/flights");
    QDir().mkpath(dir);
    return dir;
}
