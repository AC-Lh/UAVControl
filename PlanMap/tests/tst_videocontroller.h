#pragma once

#include <QObject>

class TestVideoController : public QObject
{
    Q_OBJECT
private slots:
    // 端到端（TCP interleaved）：mock RTSP 服务器 + RTP 注入 →
    // 握手完成、RTP 统计生效、无 FFmpeg 时状态文案正确
    void handshakeAndMetricsOverTcp();
    // 服务器断连 → 指数退避重连 → 第二次握手成功
    void reconnectAfterDrop();
    // 非 rtsp:// scheme 直接拒绝（不发起连接）
    void nonRtspUrlRejected();
    // udp:// 走 FFmpeg 直收通道（不是 RTSP 客户端）：状态应为"等待画面…"
    void udpUrlUsesDirectReceiver();
    // stop() 之后不再自动重连
    void stopDisablesReconnect();
    // transport 属性必须有 NOTIFY 且同值不重复通知（S-29）
    void transportPropertyNotifies();
    // 失败分类（ER-02）：无额外网络依赖的 url/stop 路径
    void failureKindClassifiedFromStatus();
    // 组播地址标准化：仅组播补 localaddr，单播/监听地址/显式绑定不动
    void multicastUrlNormalization();
    void legacyMulticastMigration();
    // H.264 SEI 采集时间戳解析（Pi 每帧注入）
    void h264SeiStampExtraction();
    // 无画面超时文案：亚秒阈值不得整数截断成"0 秒"
    void noFrameTimeoutTextIsPrecise();
};
