#pragma once

#include <QObject>

class TestParameterControl : public QObject
{
    Q_OBJECT

private slots:
    void singleReadRetriesTwiceBeforeFailing();
    // 门禁
    void rejectsWithoutConnectedVehicle();
    // 超长名截断到线上宽度（15 字符），不整条拒绝
    void oversizedNameTruncatedOnRead();
    void oversizedNameTruncatedOnWrite();
    // 读取全部（流式 + 静默超时判完成）
    void requestAllCollectsValuesUntilQuiet();
    void duplicateValuesOverwrite();
    void requestAllRejectsWhileBusy();
    void paramListFiltersAndSorts();
    // 流中途断（收到数 < 飞控报告总数）必须在文案里明示不完整
    void bulkPartialStreamFlagsIncompleteness();
    // 单条读
    void requestReadSucceedsOnMatch();
    void requestReadTimesOut();
    // 写（回读校验）
    void setParamSucceedsOnVerifiedValue();
    void setParamFailsOnMismatch();
    void setParamTimesOut();
    void setParamRejectsWhileBusy();
    // busy 冲突只拒绝新请求，不得杀进行中操作的定时器
    void busyConflictDoesNotAbortActiveOperation();
    // NaN/Inf 不能发给飞控
    void setParamRejectsNonFiniteValue();
    // 链路
    void linkLossAbortsBulkRead();
    // 切机：缓存按飞机隔离，进行中传输中止
    void switchingVehicleClearsCache();
    void switchingVehicleAbortsActiveOperation();
    // 当前机被回收（current→null）时中止进行中传输（排查轮 C1）
    void vehicleRemovedAbortsActiveOperation();
    // 整型经 float 通道往返
    void integerRoundTrip();
    // 参数备份/恢复（2026-11-06 设置页）：文本导出 + 批量顺序写入
    void exportWritesParamFile();
    void restoreWritesChangedParamsSequentially();
    void restoreSkipsUnknownAndSameWithoutWriting();
    void restoreRequiresBaselineCache();
    // "仅显示已修改"：与读取全部时的基线对比
    void paramListMarksModifiedAgainstBaseline();
    // 连接后自动读取（2026-11-27 用户决策）：链路+心跳就绪自动发
    // PARAM_REQUEST_LIST；默认关闭（测试/嵌入形态不受打扰）
    void autoReadsParametersAfterConnect();
    void autoReadDisabledByDefault();
};
