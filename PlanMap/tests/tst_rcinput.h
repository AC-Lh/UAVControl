#pragma once

#include <QObject>

// 遥控器/手柄输入（2026-11-30）：只测与设备无关的纯逻辑——
// 轴映射串解析/序列化、原始值归一化、死区、配置夹紧与信号。
// 设备读取（XInput/WinMM）依赖现场硬件，不在单测内断言。
class TestRcInput : public QObject
{
    Q_OBJECT

private slots:
    void axisMapParsingIsTolerant();
    void normalizationMapsFullRange();
    void deadbandZeroesCenterOnly();
    void axisMapSetterCanonicalizes();
    void deadbandPercentIsClamped();
    void enabledIsOffByDefaultAndSignalsOnce();
};
