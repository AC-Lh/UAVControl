#pragma once

#include <QObject>

class TestParameterControl : public QObject
{
    Q_OBJECT

private slots:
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
    // 整型经 float 通道往返
    void integerRoundTrip();
};
