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
    // 录制暂停：暂停期间报文不落盘，继续后同一会话恢复写入
    void flightRecorderPauseSkipsPackets();
    // 独立播放器：25 帧节拍驱动数据推进（无视频也能跑）
    void sessionPlayerAdvancesAt25Fps();
    // 回放隔离：tlog 含 GCS(255) 命令/心跳时不得污染飞控系统号/模式/解锁
    void sessionPlayerIgnoresGcsTraffic();
    // 回放数据断档 >1s 标记 dataStale，UI 据此显示“—”而非旧值
    void sessionPlayerDetectsDataGap();
};
