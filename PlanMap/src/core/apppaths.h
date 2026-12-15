#pragma once

#include <QString>

// 应用数据目录单一真相（2026-12-03 R14）：此前 tasks/params/charts/recordings/
// 瓦片缓存各自拼 QStandardPaths，目录名散落多文件。
//
// 硬约束：返回值必须与历史路径**逐字一致**——目录名就是现场数据位置，
// 改名会让升级后看不到历史任务/录像/参数。需要换目录时先做迁移，不能只改这里。
class AppPaths
{
public:
    // 瓦片磁盘缓存：<CacheLocation>/tiles（QNetworkDiskCache 负责建目录）
    static QString tileCacheDir();
    // 图表导出：<Documents>/PlanMap（Documents 缺失时回 <home>/PlanMap）
    static QString chartsDir();
    // 任务文件：<Documents>/PlanMap/missions（确保存在）
    static QString missionsDir();
    // 参数备份：<Documents>/PlanMap/params（确保存在）
    static QString paramsDir();
    // 录像：<Movies>/PlanMap/recordings（确保存在）
    static QString recordingsDir();
    // 飞行数据记录（tlog）：<Documents>/PlanMap/flights（确保存在）
    static QString flightsDir();
};
