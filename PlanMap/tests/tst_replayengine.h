#pragma once

#include <QObject>

class TestReplayEngine : public QObject
{
    Q_OBJECT
private slots:
    void openParsesTlogPacketCountAndDuration();
    void replayDrivesVehicleState();
    void seekRebuildsStateFromStart();
    void closeRestoresInactiveState();
    void flightRecorderWritesWallAnchorSidecar();
    // 独立播放器：25 帧节拍驱动数据推进（无视频也能跑）
    void sessionPlayerAdvancesAt25Fps();
};
