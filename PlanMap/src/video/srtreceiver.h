#pragma once

#include <QThread>
#include <QUrl>
#include <atomic>

// SRT 拉流接收器（FFmpeg avformat 内建 libsrt 协议，BtbN 构建已确认）。
//
// 工作线程循环 av_read_frame 读 MPEG-TS 流（mediamtx 的 SRT 承载是 TS），
// TS demux 出的 H.264 即 Annex-B，直接信号透出喂 AvDecoder——不经过
// RTSP/RTP/Depacketizer 那条链。
//
// URL 约定：QML 侧给 srt://host:port[/path]，本类把 path（缺省 "stream"）
// 映射为 SRT streamid（mediamtx 以 path 名作为 streamid），并追加
// mode=caller（mediamtx 为 listener 监听 8890）与 timeout（防 read 永久阻塞）。
//
// 停止：stop() 置原子标志，并以 AVFormatContext 中断回调立即打断阻塞中的
// open/read——srt:// 还有 URL timeout（3s）兜底，但 udp:// 是监听式打开，
// 等首包会无限阻塞，没有中断回调时线程永远退不出（析构触发 qFatal 崩溃）。
// 断流（read 返回错误）→ failed 信号 → VideoController 走既有的指数退避重连。
class SrtReceiver : public QThread
{
    Q_OBJECT
public:
    explicit SrtReceiver(QObject *parent = nullptr);
    ~SrtReceiver() override;

    // 启动拉流（已在跑则先等旧循环退出，最多 3.5s）。
    // 返回 false = 旧线程未收口，本次未启动；调用方必须走失败/重连路径，
    // 不能当成功（2026-12-02 审查 S-09）
    bool start(const QUrl &url);
    void stop();
    bool isRunning() const { return m_running.load(); }

    static const int kStopWaitMs = 3500;

signals:
    // TS demux 出的 H.264 包（Annex-B），pts 为 MPEG-TS 90kHz 时间戳
    void frameReady(QByteArray frame, qint64 pts);
    void failed(const QString &message);
    // 原始字节计数（码率统计用，每包累计）
    void bytesReceived(qint64 bytes);

protected:
    void run() override;

private:
    // FFmpeg 中断回调：m_stop 置位即返回 1，让阻塞中的网络 IO 立刻退出
    static int interruptCallback(void *opaque);

    QUrl m_url;
    std::atomic_bool m_stop{false};
    std::atomic_bool m_running{false};
};
