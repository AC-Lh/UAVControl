#pragma once

#include <QObject>

// QML 契约测试（M0 拆分后版本）。
// 用例按界面能力切分，命名即契约范围；断言正文与拆分前等价，
// 差异只有三类（见 .cpp 顶部注释）：用例粒度 / 负向扫描范围 / 计数参数化。
class TestMapQml : public QObject
{
    Q_OBJECT

private slots:
    // ---- 基础设施自检 ----
    void sourceScannerContract();
    void lineageCountContracts_data();
    void lineageCountContracts();
    void vehicleMarkerContractIsPresent();
    void controlRequestRoutingContract();
    void controlGateContract();
    void controlStatusUiContract();
    void confirmedModeIsDistinctFromRequestedMode();
    void telemetryNavigationBindingContract();
    void telemetryHealthFlightTimeBindingContract();
    void telemetryBadgeBindingContract();
    void attitudeCompassValidityContract();
    void verticalBarGaugeContract();
    void ringZoneGaugeContract();
    void ringShaderContract();
    void attitudeStyleContract();
    void detailScrollAndCardsContract();
    void pfdRowLayoutContract();
    void rightAreaChromeContract();
    void videoCollapseContract();
    void alarmPopupAndLegendContract();
    void compactButtonSizingContract();
    void mapTileFailureContract();
    void alarmRulesContract();
    void telemetryChartContract();
    void batteryBadgeContract();
    void chartWindowContract();
    void batteryDrainContract();
    void ekfMatrixContract();
    void homeMarkerContract();
    void altitudeTapeContract();
    void missionProgressContract();
    void alarmTimelineContract();
    void chartExportContract();
    void linkChartContract();
    void retiredDashboardContract();
    void batteryBarsEkfCellsContract();
    void pieBarChartContract();
    void chartConfigPersistenceContract();
    void chartProfileIoContract();
    void chartDecimateContract();
    void bannedColorLiteralsContract();
    void themeAlarmTokenContract();
    void timeFmtSingleSourceContract();
    void retiredQmlFilesContract();
    void videoDisplayContract();
    void videoDialogContract();
    void videoDecoderEmptyStateContract();
    void videoConfigPersistenceContract();
    void videoFloatStateContract();
    void videoFloatDragContract();
    void videoFloatSafetyGuardContract();
    void videoFloatDockHintContract();
    void videoFloatClampContract();
    void themeSingletonLoadsAndSwitches();
    void settingsEntryContract();
    void settingsPersistenceKeysContract();
    void videoPresetsSingleSourceContract();
    void settingsImmediateApplyContract();
    void mapViewMemoryContract();
    void settingsCategoryContract();
    void settingsDetailPrefsContract();
    void settingsPageLoadsAndApplies();
    void fatalAlarmLevelsContract();
    void fatalAlarmAckContract();
    void alarmBarCaptionContract();
    void fullscreenSafetyBarContract();
    void videoOverlayHintContract();
    void canvasAccessibilityContract();
    void chartToolbarContract();
    void chartFlickContract();
    void confirmSemanticColorContract();
    void armDisabledReasonContract();
    void themeTypesetTokensContract();
    void mainTypesetWiringContract();
    void settingsDataTextScaleContract();
    void componentTypesetConsumptionContract();
    void fleetPanelComponentContract();
    void fleetPanelWiringContract();
    void fleetSwitchWiringContract();
    void fleetVideoMemoryContract();
    void mapSplitLayoutContract();
    void modalTransitionContract();
    void tabFadeContract();
    void settingsMotionContract();
    void componentMotionContract();
    void themeNewTokenContract();
    void formControlContract();
    void mainTokenDriftContract();
    void componentTokenDriftContract();
    void spacingTokenContract();
};
