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
};
