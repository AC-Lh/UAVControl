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
    // 机群面板三用例已随恒单机化退役（2026-11-12）：setCurrentSysid /
    // fleetSnapshot / linkIdForSysid 接口物理删除
    // 链路销毁守卫（2026-10-27 评审高危修复，语义改为单上行）：LinkManager
    // 销毁链路后 Registry 必须清掉单上行——宽限窗口内 linkForSysid/
    // sendToSysid 不得解引用已释放对象（UAF），且下一帧报文可重建上行
    void linkDestroyedClearsRouteBinding();
};
