#pragma once

#include <QObject>

class TestVehicleRegistry : public QObject
{
    Q_OBJECT
private slots:
    void createsOneStatePerSysid();
    void firstHeartbeatBecomesCurrent();
    void ignoresGroundStationHeartbeat();
    void expiresDataForEveryVehicle();
    void vehiclesAreDestroyedWithRegistry();
    void silentVehicleIsRemovedAfterGracePeriod();
    void activeVehicleIsNeverRemoved();
    void currentIsClearedWhenCurrentVehicleRemoved();
    void vehicleRemovedSignalFiresBeforeDeletion();
    void setCurrentSysidSwitchesCurrent();
    void fleetSnapshotListsAllVehiclesSorted();
    // 链路销毁守卫（2026-10-27 评审高危修复）：LinkManager 销毁链路后
    // Registry 必须摘除指向它的路由绑定——宽限窗口内 linkForSysid/
    // sendToSysid 不得解引用已释放对象（UAF），且该机下一帧报文可重建绑定
    void linkDestroyedClearsRouteBinding();
    // 绑定链路 id 查询（2026-11-11 链路页"多链路总览"卡）：id 经
    // objectName 回报；无绑定/越界/链路销毁摘除后均空串
    void linkIdForSysidReturnsBoundLinkId();
};
