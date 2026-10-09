#pragma once

#include <QObject>

class TestMapQml : public QObject
{
    Q_OBJECT

private slots:
    void vehicleMarkerContractIsPresent();
    void flightControlUiContractIsPresent();
    void confirmedModeIsDistinctFromRequestedMode();
    void telemetryDataBindingsContractIsPresent();
    void instrumentValidityContractIsPresent();
    void detailPaneLayoutContractIsPresent();
};
