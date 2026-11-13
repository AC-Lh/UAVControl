#pragma once

#include <QObject>

class TestMissionControl : public QObject
{
    Q_OBJECT

private slots:
    // 门禁：无链路/无飞机/空任务必须被拒绝且不发出任何报文
    void uploadRejectsWithoutConnectedVehicle();
    void uploadRejectsWithEmptyMission();

    // 步骤 3：成功流
    void uploadSendsMissionCountThenItemsOnRequest();
    void itemIntFieldsAreMappedCorrectly();
    void ackAcceptedCompletesUpload();

    // 步骤 4：超时与失败路径
    void requestTimeoutResendsMissionCount();
    void itemTimeoutResendsSameItem();
    void retryLimitFailsUpload();
    void rejectedAckFailsUpload();
    void linkLossAbortsUpload();

    // 步骤 5：任务下载（飞控 → GCS）
    void downloadRejectsWithoutConnectedVehicle();
    void downloadRequestsListThenItemsAndEmitsWaypoints();
    void downloadAcceptsLegacyMissionItem();
    void downloadCountZeroSucceedsWithEmptyList();
    void downloadTimeoutResendsRequestList();
    void downloadItemTimeoutResendsSameRequest();
    // 收齐即由 GCS 回 MISSION_ACK 并成功（下载方向 ACK 由接收方发出；
    // ArduPilot 不会在最后一项后补发——等它必超时，2026-11-13 实测）
    void downloadSendsAckAndSucceedsWhenComplete();
    void rejectedAckFailsDownload();
    void linkLossAbortsDownload();
    void downloadRejectsWhileUploading();
    // 机群任务轮询（2026-11-06）：按 sysid 下载的门禁 —— 未绑定链路的
    // sysid 必须直接拒绝且不占 busy（否则会卡死后续扫描队列），
    // 非法的 sysid<=0 同理。
    void fleetDownloadRejectsUnboundSysid();

    // 多机任务分配（2026-11-12）：按 sysid 上传的门禁 + 逐机收口信号
    //（成功/失败都必须发 fleetMissionUploaded，QML 串行队列才不卡死）。
    void fleetUploadRejectsUnboundSysid();
    void fleetUploadSendsCountToTargetAndEmitsSuccess();
    void fleetUploadFailureEmitsResult();

    // 步骤 6：清除任务与设置当前航点（COMMAND_LONG + COMMAND_ACK）
    void clearRejectsWithoutConnectedVehicle();
    void clearSendsCommandAndSucceedsOnAck();
    void clearRejectedAckFails();
    void clearTimeoutFails();
    void setCurrentSendsCommandAndSucceeds();
    void setCurrentRejectsNegativeSeq();
    void clearRejectsWhileUploading();
    void setCurrentRejectsWhileDownloading();
};
