#pragma once

#include <QObject>

class TestVisionLink : public QObject
{
    Q_OBJECT

private slots:
    // 返航入槽命令（方案 v1.1 2.③）：RETURN 必须按行协议原样发出
    void returnDockingSendsReturnCommand();
    // 既有两条命令不回退：START / ABORT
    void startAndAbortSendProtocolLines();
    // 断线期间的中止不能丢：提示"未发送"，重连后补发（2026-12-02 审查 S-06）
    void offlineAbortIsQueuedAndResentOnReconnect();
};
