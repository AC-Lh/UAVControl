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
    void visualizationShortTermContractsPresent();
    void visualizationMidTermContractsPresent();
    // 可视化完善批：看板页（占比/对比/状态聚合）+ 交互自定义 + 降采样
    void visualizationDashboardContractsPresent();
};
