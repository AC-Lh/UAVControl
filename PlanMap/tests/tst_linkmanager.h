#pragma once

#include <QtTest/QtTest>

// 链路管理器契约（2026-11-12 恒单机化）：单 UDP 常驻 + 串口并存语义、
// ensureUdpLink 幂等、重启语义、单上行路由（签名不变的 sendToSysid）。
class TestLinkManager : public QObject
{
    Q_OBJECT

private slots:
    // 聚合刻度（单链路形态）：Bound → 1；Connected → 2；丢失 → 3
    void aggregateStateFollowsBestLink();
    // ensureUdpLink 幂等 + removeLink 串口断开语义
    void addRemoveLinkDynamics();
    // restartAll：UDP 链路原地重开，条目不丢
    void restartAllKeepsUdpEntries();
    // 串口链路打开失败：干净回退（无真串口的离线可测路径）
    void serialLinkOpenFailureCleansUp();
    // 单上行路由：来源链路刷新上行、sendToSysid 仅当前机放行
    void registryBindingFollowsSourceLink();
    // P-1：ICMP 探测超时有上界，且非 IPv4 字面量快速返回
    void rttProbeTimeoutIsBounded();
    // 冷启动死锁破除：无 peer 时 GCS 心跳照样发出（修复前被门禁 skip）
    void heartbeatGoesOutWithoutPeer();
    // 仅 IP 锁定（无端口）同样发心跳；自身回环不产生 peer 学习与状态跃迁
    void lockedIpWithoutPortStillSendsHeartbeat();
};
