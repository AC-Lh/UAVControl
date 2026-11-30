#pragma once

#include <QObject>

class TestGuidedControl : public QObject
{
    Q_OBJECT

private slots:
    void rejectsCommandsWithoutConnectedVehicle();
    void gotoRequiresArmedGuidedWithPosition();
    void gotoRejectsInvalidCoordinates();
    void gotoSendsPositionTargetWithGuidedSemantics();
    void changeAltUsesCurrentHorizontalPosition();
    void changeSpeedSendsCommandLongAndCompletesOnAck();
    void changeSpeedAckTimeoutResendsThenFails();
    void roiLocationSendsLatLonParams();
    void roiClearSendsNoneCommand();
    void manualControlRequiresRcMode();
    void manualControlSendsClampedAxes();
    void orbitRequiresGuidanceAndStopsOnModeExit();
};
