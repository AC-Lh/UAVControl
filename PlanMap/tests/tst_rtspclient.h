#pragma once

#include <QObject>

class TestRtspClient : public QObject
{
    Q_OBJECT
private slots:
    // 完整握手（TCP interleaved）：OPTIONS → DESCRIBE → SETUP → PLAY，
    // 请求序列 / Transport 头 / track URI 逐项断言
    void fullHandshakeTcpInterleaved();
    // SDP 双轨解析（视频 H264 + 音频 MPEG4-GENERIC）字段逐项断言
    void sdpTwoTracksParsed();
    // 401 Digest 质询 → 带认证重试 → 成功；response 哈希可验证
    void digestAuthentication();
    // PLAY 后 interleaved 帧透出（$ 帧 demux）
    void interleavedFramesForwarded();
    // SETUP 被拒（454）→ failed 收口
    void serverRejectSetupFails();
    // 服务器不响应 → 指令超时失败
    void stepTimeoutFails();
    // TEARDOWN → teardownOk → 干净断开
    void teardownSequence();
};
