#pragma once

#include <QObject>

// MissionFile 文件层契约（2026-10-27 航线 bug 修复批补齐）：
//   · WPL110 存/读回环保真（seq 从 1 重排、Home 行剥离）；
//   · 草稿生命周期（hasDraft / removeDraft 幂等 / 删光航点清草稿——
//     "删除的航线重开复活"bug 的回归守护）；
//   · 每机目录隔离（A 机保存的文件不出现在 B 机列表）。
class TestMissionFile : public QObject
{
    Q_OBJECT
private slots:
    void saveLoadRoundTripPreservesWaypoints();
    void draftLifecycleAndRemoveClearsStaleDraft();
    void perDroneDirectoriesAreIsolated();
    // QGC .plan 互操作（P1 2026-11-04）：结构与字段布局符合 QGC 期望
    //（fileType/plannedHomePosition/SimpleItem·frame 3·params[4..6]），
    // 往返保真，非 Plan JSON 不得被当作任务载入。
    void planRoundTripMatchesQgcLayout();
};
