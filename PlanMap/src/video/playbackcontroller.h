#pragma once

#include <QElapsedTimer>
#include <QImage>
#include <QMutex>
#include <QObject>
#include <QTimer>

class AvDecoder;
class QQuickImageProvider;

// 前置声明隔离 FFmpeg 头（同 AvDecoder/VideoRecorder 模式）
struct AVFormatContext;
struct AVPacket;

// 录像回放控制器：读本地录像文件（TS）→ AvDecoder 解码 → 帧信号，
// 供设置页"视频回放"分类的内嵌播放器消费。
//
// 设计取舍：
//   · 独立控制器而不复用 VideoController——回放挂了不能影响实时图传
//     （隔离原则：两条链路唯一的共享件是 AvDecoder 解码逻辑本身）；
//   · 音频不播放（与实时链路同一约定，解码侧本就只出视频）；
//   · 播放节拍用 QTimer 逐包读（间隔按流帧率，读不到用 30fps），
//     不开线程——文件读 + 单帧解码在主线程的耗时（~1-2ms/帧）远低于
//     帧间隔，卡顿风险低；换来与全工程一致的单线程无锁模型。
//   · seek 只到关键帧（AVSEEK_FLAG_BACKWARD）：TS 无 seek index，
//     前向精确 seek 要逐帧解到目标，开销不可控——回退到最近关键帧
//     是回放器通行做法（进度条手感：往回拖即时、往前拖吸到关键帧）。
class PlaybackController : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool open READ isOpen NOTIFY stateChanged)
    Q_PROPERTY(bool playing READ playing NOTIFY stateChanged)
    Q_PROPERTY(QString fileName READ fileName NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(int durationMs READ durationMs NOTIFY stateChanged)
    // 播放进度逐包推进：独立 NOTIFY（不能挂 stateChanged——那会让
    // statusText/open 等无关绑定按帧重算，且进度条根本不会刷新）
    Q_PROPERTY(int positionMs READ positionMs NOTIFY positionChanged)
    // 每解出一帧 +1：QML Image 绑定 "image://playback/<frameId>" 驱动重取
    Q_PROPERTY(quint64 frameId READ frameId NOTIFY frameIdChanged)
    // 当前是否已解出有效帧（QML 只在有帧时绑定图像源，避免空图加载告警）
    Q_PROPERTY(bool hasFrame READ hasFrame NOTIFY frameIdChanged)

public:
    explicit PlaybackController(QObject *parent = nullptr);
    ~PlaybackController() override;

    bool isOpen() const { return m_open; }
    bool playing() const { return m_playing; }
    QString fileName() const { return m_fileName; }
    QString statusText() const { return m_statusText; }
    int durationMs() const { return m_durationMs; }
    int positionMs() const { return m_positionMs; }
    quint64 frameId() const { return m_frameId; }
    bool hasFrame() const { return m_hasFrame; }
    QImage frame() const;

    Q_INVOKABLE bool open(const QString &fileName);
    // 打开绝对路径视频（2026-12-14 会话文件夹）：只接受 flights 与
    // recordings 两个受控目录下的文件，避免任意路径读取。
    Q_INVOKABLE bool openPath(const QString &absolutePath);
    Q_INVOKABLE void close();
    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void togglePlayPause();
    Q_INVOKABLE void seekMs(int ms);

    // 帧供给器工厂（main.cpp addImageProvider 用；heap 构造，引擎接管）
    QQuickImageProvider *createImageProvider();

signals:
    void stateChanged();
    void frameIdChanged();
    void positionChanged();

private:
    void setStatus(const QString &text);
    // open/openPath 的共用主体：path 为绝对路径，displayName 仅用于状态文本
    bool openInternal(const QString &path, const QString &displayName);
    void tick();                    // 按真实经过时间推进播放水位
    bool readNextVideoPacket();     // 读下一视频包并记录其时间轴位置
    // 解码所有到 targetMs 为止的包；budgetMs >= 0 时为墙钟预算（seek 用）
    void pumpTo(qint64 targetMs, int budgetMs = -1);
    void handleEof();
    void setPlaying(bool on);

    AVFormatContext *m_fmt = nullptr;
    AVPacket *m_pkt = nullptr;
    int m_videoStream = -1;
    AvDecoder *m_decoder = nullptr;
    QTimer m_tick;
    QElapsedTimer m_playClock;      // 播放态真实经过时间（QTimer 会漂移）
    qint64 m_playTargetMs = 0;      // 当前允许解码到的位置
    bool m_eof = false;
    bool m_pendingValid = false;    // m_pkt 已读出但尚未到时刻
    qint64 m_pendingPosMs = 0;

    bool m_open = false;
    bool m_playing = false;
    QString m_fileName;
    QString m_statusText;
    int m_durationMs = 0;
    int m_positionMs = 0;
    qint64 m_basePts = -1;          // pts 归零基准（TS 起始可为任意值）
    // 帧指针交接锁（与 VideoController 同模型）：写侧主线程（解码回调），
    // 读侧 QML 图像线程（requestImage）——无锁读取 QImage 的 d 指针是
    // 结构性数据竞争（帧更新时读到正在析构的像素缓冲）
    mutable QMutex m_frameMutex;
    QImage m_frame;
    quint64 m_frameId = 0;
    bool m_hasFrame = false;
};
