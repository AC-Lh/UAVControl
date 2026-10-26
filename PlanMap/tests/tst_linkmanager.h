#pragma once

#include <QtTest/QtTest>

// 多链路管理器契约（2026-10-26 路线 B）：聚合状态刻度、动态增删、
// 重启语义、sysid→链路绑定路由。
class TestLinkManager : public QObject
{
    Q_OBJECT

private slots:
    // 聚合刻度：任一 Connected → 2；全部曾连上的丢光 → 3；Bound → 1
    void aggregateStateFollowsBestLink();
    // 动态增删：重复添加幂等、removeLink 生效
    void addRemoveLinkDynamics();
    // restartAll：UDP 链路原地重开，条目不丢
    void restartAllKeepsUdpEntries();
    // 串口链路打开失败：干净回退（无真串口的离线可测路径）
    void serialLinkOpenFailureCleansUp();
    // sysid→链路绑定：双参注入建绑定、换链路来包更新绑定
    void registryBindingFollowsSourceLink();
};
