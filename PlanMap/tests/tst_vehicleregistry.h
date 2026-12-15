#pragma once

#include <QObject>

class TestVehicleRegistry : public QObject
{
    Q_OBJECT
private slots:
    void createsOneStatePerSysid();
    void firstHeartbeatBecomesCurrent();
    void ignoresGroundStationHeartbeat();
    // 伴飞端/机载计算机心跳不得抢占当前机（2026-12-02 审查 S-07）
    void nonAutopilotHeartbeatDoesNotBecomeCurrent();
    void expiresDataForEveryVehicle();
    void vehiclesAreDestroyedWithRegistry();
    void silentVehicleIsRemovedAfterGracePeriod();
    // 只发非心跳报文、从不发心跳的组件：旧实现 heartbeatSilenceMs() 恒 -1，
    // 永不回收 → 7×24 无界泄漏；修复后按注册年龄（2× 宽限期）回退回收。
    void neverHeartbeatVehicleIsReclaimedByRegistrationAge();
    // 首包非心跳、但在回退窗口内补发心跳的飞控：必须存活，不得被注册
    // 年龄回退误杀（误杀会让正常上线的飞机瞬断）。
    void lateHeartbeatSavesVehicleFromAgeReclaim();
    void activeVehicleIsNeverRemoved();
    void currentIsClearedWhenCurrentVehicleRemoved();
    void vehicleRemovedSignalFiresBeforeDeletion();
    // 机群面板三用例已随恒单机化退役（2026-11-12）：setCurrentSysid /
    // fleetSnapshot / linkIdForSysid 接口物理删除
    // 链路销毁守卫（2026-10-27 评审高危修复，语义改为单上行）：LinkManager
    // 销毁链路后 Registry 必须清掉单上行——宽限窗口内 linkForSysid/
    // sendToSysid 不得解引用已释放对象（UAF），且下一帧报文可重建上行
    void linkDestroyedClearsRouteBinding();
};
