#pragma once

#include <QObject>

class TestSrtReceiver : public QObject
{
    Q_OBJECT
private slots:
    // 未启动时 stop() 幂等不崩溃
    void stopBeforeStartIsSafe();
#ifdef HAVE_FFMPEG
    // 连接不存在的 SRT 地址 → timeout 后 failed 收口（libsrt 协议层）
    void connectFailureReportsFailed();
#endif
};
