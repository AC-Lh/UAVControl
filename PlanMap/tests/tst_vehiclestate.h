#pragma once

#include <QObject>

class TestVehicleState : public QObject
{
    Q_OBJECT
private slots:
    void heartbeatUpdatesModeAndArmed();
    void attitudeUpdatesDegrees();
    void globalPositionUpdatesLocationAndAltitude();
    void batteryUpdatesPowerState();
    void missionCurrentUpdatesSequence();
    void missionSequenceIsUnavailableWithoutReportedMission();
    void navControllerOutputUpdatesTarget();
    void navigationTargetBecomesStale();
    void computesHomeDistanceAndBearing();
    void staleAttitudeBecomesInvalid();
    void staleNavigationBecomesInvalid();
    void staleGpsBecomesInvalid();
    void staleBatteryBecomesInvalid();
    void homeRemainsValidWithoutRepeat();
    void staleLandedStateBecomesInvalid();
    void tracksWhetherAttitudeWasReceived();
    void radioStatusExposesReportedMetrics();
    void radioStatusBecomesStale();
    void systemSensorsDistinguishHealthStates();
    void sysStatusBecomesStaleMarksSensorsUnknown();
    void ekfFlagsBecomeStale();
    void flightInformationUsesTakeoffTime();
    void observedArmedDurationHasExplicitSource();
    void batteriesRemainSeparatedById();
    void batterySentinelsStayUnavailable();
    void sysStatusIsSingleBatteryFallback();
    void batteryCurrentUsesCentiampUnits();
    void gpsHdopSentinelIsUnavailable();
};
