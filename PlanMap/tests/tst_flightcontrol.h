#pragma once

#include <QObject>

class TestFlightControl : public QObject
{
    Q_OBJECT

private slots:
    void controlsAreDisabledWithoutExplicitSitlOptIn();
    void rejectsCommandsWithoutConnectedVehicle();
    void sendFailureDoesNotLeaveCommandPending();
    void armSendsCommandLongToCurrentVehicle();
    void armAirborneUsesForceParam();
    void disarmIsRejectedWhileVehicleIsAirborne();
    void disarmRequiresFreshOnGroundState();
    void takeoffRequiresGuidedArmedGpsAndValidPosition();
    void takeoffRejectsAltitudeOutsideSitlLimit();
    void rtlRequiresGpsAndHome();
    void rtlUsesRetainedHomePosition();
    void landRequiresArmedVehicle();
    void setHomeRequiresDisarmedGpsAndValidCoordinates();
    void availableModesAreRestrictedToApprovedCopterModes();
    void setModeSendsAcknowledgedCommand();
    void setModeAutoSendsCustomModeThree();
    void setModeRtlSendsCustomModeSix();
    void acceptedCommandAckCompletesCommand();
    void commandAckFromDifferentComponentIsIgnored();
    void deniedCommandAckExposesFailure();
    void commandAckTimeoutExposesFailure();
    void commandTimeoutResendsThenFails();
    void inProgressAckKeepsWaitingForFinalAck();
    void disarmWithoutLandedStateGivesExplicitReason();
    void modeWaitsForHeartbeatConfirmation();
    void modeHeartbeatCanConfirmWithoutAck();
};
