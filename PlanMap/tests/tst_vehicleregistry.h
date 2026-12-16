#pragma once

#include <QObject>

class TestVehicleRegistry : public QObject
{
    Q_OBJECT
private slots:
    void firstHeartbeatBecomesCurrent();
    void ignoresGroundStationHeartbeat();
    void ignoresSecondVehicleWhileBound();
    void expiresDataForCurrentVehicle();
    void vehiclesAreDestroyedWithRegistry();
    void silentVehicleIsRemovedAfterGracePeriod();
    void activeVehicleIsNeverRemoved();
    void currentIsClearedWhenCurrentVehicleRemoved();
    void vehicleRemovedSignalFiresBeforeDeletion();
    void newVehicleBindsAfterPreviousRemoved();
};
