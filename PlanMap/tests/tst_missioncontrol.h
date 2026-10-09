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
};
