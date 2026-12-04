#pragma once

#include <QtTest/QtTest>

// 罗盘校准契约（2026-10-26 真机测试评审 R1/R2/R4 落地）：
// 此前 compasscalibration 不在测试工程内——60s 定时炸弹与多罗盘丢弃
// 两类高危缺陷因此长期存活，本组用例锁死修复语义。
class TestCompassCalibration : public QObject
{
    Q_OBJECT

private slots:
    // R1：校准成功 → 待接受态，校准窗不得追杀人工确认
    void successReportEntersWaitingAcceptWithoutTimingOut();
    // R1：待接受态点「接受」→ ACCEPT ACK → 保存成功
    void waitingAcceptAcceptsAndSaves();
    // R1：待接受态不开新轮
    void startCalibrationIsBlockedWhileWaitingAccept();
    // R1：接受窗收口为失败（不悬空）
    void waitingAcceptTimesOutEventually();
    // R1 防呆：待接受态又见 RUNNING 进度（retry/其余罗盘）回校准态
    void runningProgressAfterWaitingAcceptReturnsToCalibrating();
    // R2：非 0 号罗盘的失败 REPORT 不再被丢弃，整体判失败
    void secondCompassFailureFailsTheWholeCalibration();
    // R2：多罗盘进度取最慢、质量系数取最差
    void multiCompassProgressAggregatesSlowest();
    // R4：其他组件的 ACK 不串扰状态机
    void ackFromWrongComponentIsIgnored();
};
