#include "videofailure.h"

#include <QAbstractSocket>
#include <QByteArray>
#include <QList>
#include <QObject>
#include <QString>
#include <QUrl>
#include <QVector>

class QTcpSocket;
class QTimer;

// 一路 SDP 媒体描述（m= 段 + 关联 a= 属性）。
// 视频: codec=H264/H265, clockRate 通常 90000
// 音频: codec=MPEG4-GENERIC(AAC), channels 为声道数
struct RtspMediaTrack
{
    QString control;          // a=control 值（可能相对，配合 baseUrl 拼 track URI）
    int payloadType = 96;     // m=video 0 RTP/AVP <pt>
    QString codec;            // a=rtpmap 编码名（大写）
    int clockRate = 90000;
    int channels = 0;         // 音频声道数（视频为 0）
    QString fmtp;             // a=fmtp 原样参数串（sprop-parameter-sets / config 等）
    // track 完整 URI：baseUrl + control（control 为绝对 URL 时用其本身）
    QString absoluteControl(const QString &baseUrl) const;
};

// RTSP 1.0 客户端（RFC 2326）。
//
// 自研而非用 FFmpeg/libavformat 拉流：协议交互全程可见可测（教学与
// 排障），FFmpeg 只承担解码。支持 OPTIONS/DESCRIBE/SETUP/PLAY/TEARDOWN
// 完整序列、Basic 与 Digest 认证、TCP interleaved 与 UDP unicast 两种
// 传输、OPTIONS 保活。
//
// 状态机自驱：connectToHost() 后按 OPTIONS → DESCRIBE → 逐 track SETUP
// → PLAY 推进，每步完成发对应信号；任一步失败/超时统一 failed(message)
// 收口（socket 关闭，状态回 Idle），上层只需处理成功与失败两态。
//
// 日志：每个请求/响应首行经 logMessage 信号输出，前缀 [RTSP]，便于
// UI 呈现与问题定位。
class RtspClient : public QObject
{
    Q_OBJECT
public:
    enum State {
        Idle,        // 未连接/已断开
        Connecting,  // TCP 握手中
        Options,
        Describe,
        Setup,
        Playing,
        TearingDown
    };
    Q_ENUM(State)

    enum Transport {
        TcpInterleaved,  // RTP/RTCP 复用 RTSP TCP 连接（$ 通道帧），NAT 友好
        UdpUnicast       // 独立 UDP 端口对（低延迟），需要双向可达
    };
    Q_ENUM(Transport)

    explicit RtspClient(QObject *parent = nullptr);
    ~RtspClient() override;

    // rtsp://[user:pass@]host[:port][/path]，端口缺省 554
    void setUrl(const QUrl &url);
    void setTransport(Transport transport);
    // UDP 模式的客户端 RTP 端口（必须偶数，RTCP = RTP+1）。0 = 由系统分配。
    void setRtpClientPort(int port);
    // 请求超时毫秒（单步指令等待响应，默认 5000）
    void setTimeoutMs(int ms);

    State state() const { return m_state; }
    QString session() const { return m_session; }
    int serverPort() const { return m_url.port(554); }
    bool isTcpInterleaved() const { return m_transport == TcpInterleaved; }

    // 发起连接并自驱完整握手（OPTIONS → DESCRIBE → SETUP×N → PLAY）
    void connectToHost();
    // 拆流收口：PLAYING → TEARDOWN → 断开（不触发 failed）
    void teardown();
    // 立即断开（不握手），状态回 Idle
    void abortConnection();

    // 测试与诊断辅助：构造 Basic 认证头值
    static QString basicAuthValue(const QString &user, const QString &password);

signals:
    void stateChanged();
    void optionsOk();
    // SDP 解析完成；baseUrl 用于拼接相对 control（形如 rtsp://host:port/path）
    void sdpReady(const QVector<RtspMediaTrack> &tracks, const QString &baseUrl);
    // 每路 track SETUP 完成。tcp: interleaveChannel 为该 track 的 RTP 通道号
    //（RTCP = +1）；udp: rtpLocalPort/rtcpLocalPort 为本地绑定端口
    void setupOk(const RtspMediaTrack &track, bool interleaved,
                 int interleaveChannel, int rtpLocalPort, int rtcpLocalPort);
    void playOk();
    void teardownOk();
    // 唯一失败出口：协议错误/超时/网络断/4xx5xx（socket 已关闭）
    void failed(VideoFailure code, const QString &message);
    // TCP interleaved 数据（RTP channel=偶，RTCP=奇）
    void interleavedData(int channel, const QByteArray &data);
    // UDP 模式的 RTP/RTCP 数据报
    void udpPayload(int channel, const QByteArray &data);
    // 协议日志（请求/响应/关键决策，已带 [RTSP] 前缀）
    void logMessage(const QString &line);

private slots:
    void onConnected();
    void onReadyRead();
    void onSocketError(QAbstractSocket::SocketError error);
    void onStepTimeout();
    void onKeepalive();

private:
    void advanceTo(State next);
    void finishFailure(VideoFailure code, const QString &message);
    void sendOptions();
    void sendKeepalive();
    void sendDescribe();
    void sendSetup();
    void sendPlay();
    void sendTeardown();
    void sendRequest(const QByteArray &method, const QString &uri,
                     const QByteArray &extraHeaders = QByteArray());
    // 请求行用的 URI：剥掉 URL 里的 user:pass（凭据只经 Authorization 头，
    // 且不得进入日志；FullyEncoded 保持与旧 toEncoded 相同的转义）
    QString requestUri() const;
    QByteArray authHeader(const QByteArray &method) const;
    // 解析 WWW-Authenticate: Digest ... → Authorization 头值；无认证信息时返回空
    QByteArray digestAuthValue(const QByteArray &challenge,
                               const QByteArray &method) const;
    bool consumeInterleavedFrame();
    bool parseOneResponse();
    // 一条 RTSP 响应在解析段之间传递的中间结果（R7 2026-12-03 拆分）：
    // 只做数据载体，不持有状态；缓冲截断仍只发生在 consumeResponseHead 内
    struct Response {
        QByteArray statusLine;   // 首行（已 trim）
        QByteArray body;         // Content-Length 指定的响应体
        QByteArray wwwAuth;      // WWW-Authenticate 原文
        QByteArray sessionField; // Session 原文（含 ;timeout 后缀）
        int contentLength = 0;
        int code = 0;
        int cseq = -1;
    };

    enum class HeadOutcome {
        NeedMore,   // 数据不完整，等更多字节
        Discarded,  // 丢弃了一段非 RTSP 脏数据，调用方继续解析
        Fatal,      // 已走失败收口（畸形 Content-Length）
        Parsed      // 响应头/体已就绪并从缓冲移除
    };

    HeadOutcome consumeResponseHead(Response *resp);
    static void parseHeaders(const QList<QByteArray> &lines, Response *resp);
    static void parseStatusLine(const QList<QByteArray> &lines, Response *resp);
    void dispatchSuccessResponse(const Response &resp);
    void parseSdp(const QByteArray &body);
    void startStepTimer();
    quint16 bindUdpPorts();

    QTcpSocket *m_socket = nullptr;
    QTimer *m_stepTimer = nullptr;      // 单步指令超时
    QTimer *m_keepaliveTimer = nullptr; // PLAY 后保活

    QUrl m_url;
    Transport m_transport = TcpInterleaved;
    State m_state = Idle;
    int m_timeoutMs = 5000;

    int m_cseq = 0;
    QString m_session;                  // SETUP 响应的 Session（去 ;timeout 后缀）
    int m_sessionTimeoutSec = 60;
    QByteArray m_wwwAuth;               // 最近一次 401 的 WWW-Authenticate 原文
    bool m_authTried = false;           // 防止 401 认证死循环
    bool m_keepalivePending = false;    // 已发保活 OPTIONS，等响应（不动状态机）

    QVector<RtspMediaTrack> m_tracks;   // DESCRIBE 解析结果
    int m_setupIndex = 0;               // 当前 SETUP 到第几路 track
    QString m_baseUrl;                  // DESCRIBE 目标 URI（拼相对 control 用）

    int m_rtpLocalPort = 0;             // UDP 模式本地 RTP 端口（绑定结果）
    class UdpPorts;
    UdpPorts *m_udp = nullptr;          // UDP 模式的两个 QUdpSocket（pimpl 隔离）

    QByteArray m_rxBuffer;              // TCP 收流缓冲（文本响应 + $ 帧混合）
};

// 信号参数进 QVariant（QSignalSpy/QML）需要元类型注册
Q_DECLARE_METATYPE(RtspMediaTrack)
Q_DECLARE_METATYPE(QVector<RtspMediaTrack>)
