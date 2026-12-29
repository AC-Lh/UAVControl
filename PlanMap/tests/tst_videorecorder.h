#pragma once

#include <QObject>

// VideoRecorder 文件层契约（2026-10-27 视频回放功能）：
//   · 空会话不落文件（没等到关键帧就停 → 删除）；
//   · SRT 直写模式：TS 包原样拼接，字节级一致；
//   · RTP mux 模式：非关键帧忽略（起录门控），IDR 起录，读回可解；
//   · 列表/删除 + 路径穿越拒绝。
class TestVideoRecorder : public QObject
{
    Q_OBJECT
private slots:
    void startStopWithoutDataLeavesNoFile();
    void directWriteAppendsPacketsAndManagesList();
    void muxModeWaitsForKeyFrameThenWrites();
    // 回放链路回归：录制出的 TS 经 PlaybackController 打开后必须出画面
    //（2026-11-03 审查修复：解码帧没有连接，frameId 恒 0 → 回放永远黑屏）
    void playbackReceivesDecodedFrames();
    // 手动录像回放：按 PTS 真实时间推进 + seek 后位置/画面刷新
    void playbackSeekAndRealTimePacing();
    // 容量清理：按修改时间从最旧删起，保留最新录像（长航时录制不吃满磁盘）
    void pruneKeepsNewestWithinBudget();
    // 录像容量预算可配（2026-11-06 设置页）：默认 2048、夹紧、起录前按预算清理
    void budgetMbIsConfigurableAndClamped();
    void startPrunesByConfiguredBudget();
    // MJPEG 经 mpegts 封装后无视频轨：录制侧必须明确拒绝而不是落不可回放文件
    void mjpegRecordingRejectedWithStatus();
};
