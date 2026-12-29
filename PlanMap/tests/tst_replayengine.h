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
    // 视频回放（2026-12-28）：总时长不被视频末尾截断、视频起点提示基准、
    // 关键帧定位 seek（前向/后向）仍能解出画面
    void sessionPlayerVideoSeekAndDuration();
    // ReplayEngine 拒绝超过上限的 tlog 文件（不让异常大文件打满内存）
    void replayRejectsOversizedTlog();
    // 会话/旧格式 tlog 按时间全局归并 + 录制中会话跨进程保护
    void sessionListMergesLegacyAndProtectsRecording();
};
