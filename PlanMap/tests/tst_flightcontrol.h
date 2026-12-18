#pragma once

#include <QObject>

class TestFlightControl : public QObject
{
    Q_OBJECT

private slots:
    void controlsAreDisabledWithoutExplicitSitlOptIn();
    void rejectsCommandsWithoutConnectedVehicle();
    // U1（2026-12-15）：链路/心跳恢复后启动态"等待 MAVLink 链路"自动归零
    void startupStatusClearsAfterHeartbeat();
    void startupStatusKeepsDisabledReasonWhenControlsOff();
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
