#include "rtspclient.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDebug>
#include <QElapsedTimer>
#include <QHostAddress>
#include <QNetworkDatagram>
#include <QTcpSocket>
#include <QTimer>
#include <QUdpSocket>

#include <algorithm>

namespace {
const char kUserAgent[] = "PlanMap-GCS/1.0";
const char kCrlf[] = "\r\n";
// 单条 RTSP 响应体上限（SDP 通常几 KB；超出视为异常响应）
const int kMaxResponseBodyBytes = 1024 * 1024;

// 解析 "96 H264/90000" 形式的 rtpmap 值
bool parseRtpmap(const QString &value, int *pt, QString *codec,
                 int *clock, int *channels)
{
    const QStringList parts = value.trimmed().split(' ');
    if (parts.size() < 2)
        return false;
    bool ok = false;
    const int payload = parts.at(0).toInt(&ok);
    if (!ok)
        return false;
    const QStringList codecParts = parts.at(1).split('/');
    if (codecParts.isEmpty())
        return false;
    int rate = 90000;
    if (codecParts.size() > 1) {
        rate = codecParts.at(1).toInt(&ok);
        if (!ok)
            rate = 90000;
    }
    int ch = 0;
    if (codecParts.size() > 2) {
        ch = codecParts.at(2).toInt(&ok);
        if (!ok)
            ch = 0;
    }
    *pt = payload;
    *codec = codecParts.at(0).toUpper();
    *clock = rate;
    *channels = ch;
    return true;
}
} // namespace

// UDP 模式下 RTP/RTCP 两个收包 socket（pimpl：不让 .h 引入 QUdpSocket）
class RtspClient::UdpPorts
{
public:
    QUdpSocket rtp;
    QUdpSocket rtcp;
    bool hooked = false; // readyRead 连接只挂一次（多 track SETUP / 401 重试复用）
};

QString RtspMediaTrack::absoluteControl(const QString &baseUrl) const
{
    if (control.startsWith(QStringLiteral("rtsp://")))
        return control;
    QString base = baseUrl;
    if (!base.endsWith(QLatin1Char('/')) && !control.startsWith(QLatin1Char('/')))
        base += QLatin1Char('/');
    // a=control 常见形态 "trackID=0"（拼在路径后）与 "/trackID=0"（拼根下）。
    // 带 scheme 的绝对 URL 直接用；相对形如 "trackID=0" 时按同一路径层级拼接：
    // 大多数实现（live55s/ffmpeg/rtsp-simple-server）都接受 "路径/trackID=0"。
    return base + control;
}

RtspClient::RtspClient(QObject *parent)
    : QObject(parent)
{
    qRegisterMetaType<RtspMediaTrack>();
    qRegisterMetaType<QVector<RtspMediaTrack>>();
    m_socket = new QTcpSocket(this);
    connect(m_socket, &QTcpSocket::connected,
            this, &RtspClient::onConnected);
    connect(m_socket, &QTcpSocket::readyRead,
            this, &RtspClient::onReadyRead);
    connect(m_socket, &QTcpSocket::disconnected, this, [this]() {
        if (m_state != Idle && m_state != TearingDown)
            finishFailure(VideoFailure::Network, QStringLiteral("TCP 连接已断开"));
    });
    // Qt 5.12 没有 errorOccurred（5.15 才引入），用过时的 error 信号；
    // error 同时是信号名与取值方法名，必须 QOverload 消歧
    connect(m_socket, QOverload<QAbstractSocket::SocketError>::of(&QTcpSocket::error),
            this, &RtspClient::onSocketError);

    m_stepTimer = new QTimer(this);
    m_stepTimer->setSingleShot(true);
    connect(m_stepTimer, &QTimer::timeout, this, &RtspClient::onStepTimeout);

    m_keepaliveTimer = new QTimer(this);
    connect(m_keepaliveTimer, &QTimer::timeout, this, &RtspClient::onKeepalive);
}

RtspClient::~RtspClient()
{
    abortConnection();
}

void RtspClient::setUrl(const QUrl &url)
{
    m_url = url;
    if (!m_url.hasQuery() && m_url.port(554) == 554 && !url.toString().contains(QLatin1Char(':')))
        m_url.setPort(554); // 标准端口显式化，便于日志呈现
}

void RtspClient::setTransport(Transport transport)
{
    m_transport = transport;
}

void RtspClient::setRtpClientPort(int port)
{
    m_rtpLocalPort = port;
}

void RtspClient::setTimeoutMs(int ms)
{
    m_timeoutMs = ms > 0 ? ms : 5000;
}

QString RtspClient::requestUri() const
{
    // user:pass 只用于 Authorization；请求行带凭据既不符合 RTSP 惯例，
    // 也会把密码写进 message center/日志（安全审查项）。
    // 复制后清 userInfo 再 toEncoded：保持与旧实现的百分号转义逐字一致。
    QUrl sanitized(m_url);
    sanitized.setUserInfo(QString());
    return QString::fromLatin1(sanitized.toEncoded());
}

QString RtspClient::basicAuthValue(const QString &user, const QString &password)
{
    return QStringLiteral("Basic ")
        + QString::fromLatin1(
              QStringLiteral("%1:%2").arg(user, password).toLatin1().toBase64());
}

void RtspClient::connectToHost()
{
    abortConnection();
    if (!m_url.isValid() || m_url.host().isEmpty()) {
        emit failed(VideoFailure::Url,
                    QStringLiteral("RTSP 地址无效：%1").arg(m_url.toString()));
        return;
    }
    advanceTo(Connecting);
    emit logMessage(QStringLiteral("[RTSP] connect %1:%2 (transport=%3)")
                        .arg(m_url.host())
                        .arg(m_url.port(554))
                        .arg(m_transport == TcpInterleaved
                                 ? QStringLiteral("tcp-interleaved")
                                 : QStringLiteral("udp-unicast")));
    m_socket->connectToHost(m_url.host(), static_cast<quint16>(m_url.port(554)));
    startStepTimer();
}

void RtspClient::teardown()
{
    if (m_state != Playing) {
        abortConnection();
        return;
    }
    advanceTo(TearingDown);
    m_keepaliveTimer->stop();
    sendTeardown();
    startStepTimer();
}

void RtspClient::abortConnection()
{
    m_keepaliveTimer->stop();
    m_stepTimer->stop();
    // 先归零状态再断 socket：abort() 会同步触发 disconnected，
    // 回调检查 m_state 放行（后置状态会让 stop()/析构误发 failed）
    if (m_state != Idle)
        advanceTo(Idle);
    if (m_socket->state() != QAbstractSocket::UnconnectedState)
        m_socket->abort();
    if (m_udp) {
        UdpPorts *stale = m_udp;
        m_udp = nullptr;
        // 本函数可能正处于 rtcp readyRead 发射栈内被调（RTCP BYE →
        // finishFailure → abortConnection）：立即 delete 会让控制权返回
        // QSocketNotifier 时踩到已析构的 socket。销毁延迟到事件循环顶层。
        QTimer::singleShot(0, [stale]() { delete stale; });
    }
    m_rxBuffer.clear();
    m_session.clear();
    m_wwwAuth.clear();
    m_authTried = false;
    m_keepalivePending = false;
    m_tracks.clear();
    m_setupIndex = 0;
    if (m_state != Idle) {
        advanceTo(Idle);
    }
}

void RtspClient::advanceTo(State next)
{
    if (m_state == next)
        return;
    m_state = next;
    emit stateChanged();
}

void RtspClient::finishFailure(VideoFailure code, const QString &message)
{
    emit logMessage(QStringLiteral("[RTSP] FAILED: %1").arg(message));
    abortConnection();
    emit failed(code, message);
}

void RtspClient::startStepTimer()
{
    m_stepTimer->start(m_timeoutMs);
}

void RtspClient::onStepTimeout()
{
    if (m_state == Idle)
        return;
    finishFailure(VideoFailure::Timeout,
                  QStringLiteral("等待 %1 响应超时（%2ms）")
                      .arg(m_state == Connecting
                               ? QStringLiteral("TCP 连接")
                               : QStringLiteral("RTSP 指令"))
                      .arg(m_timeoutMs));
}

void RtspClient::onKeepalive()
{
    if (m_state != Playing)
        return;
    // 保活不换状态机：超时由 socket 层断开信号兜底
    sendKeepalive();
}

void RtspClient::sendKeepalive()
{
    // 保活只发 OPTIONS 且保持 Playing 状态。不能复用 sendOptions()：
    // 它会把状态推进到 Options，响应回来重跑 DESCRIBE/SETUP（此时
    // m_setupIndex 已等于 m_tracks.size() 导致越界），且期间 interleaved
    // 帧会被门禁丢弃（2026-12-23 审查）。
    m_keepalivePending = true;
    sendRequest("OPTIONS", requestUri());
}

void RtspClient::onConnected()
{
    m_stepTimer->stop();
    emit logMessage(QStringLiteral("[RTSP] tcp established"));
    sendOptions();
}

void RtspClient::onSocketError(QAbstractSocket::SocketError error)
{
    if (error == QAbstractSocket::RemoteHostClosedError)
        return; // disconnected 槽已处理
    if (m_state == Idle)
        return;
    finishFailure(VideoFailure::Network,
                  QStringLiteral("网络错误：%1").arg(m_socket->errorString()));
}

// ============ 请求构造 ============

QByteArray RtspClient::authHeader(const QByteArray &method) const
{
    if (m_url.userName().isEmpty())
        return QByteArray();
    if (m_wwwAuth.startsWith("Digest"))
        return digestAuthValue(m_wwwAuth, method);
    return basicAuthValue(m_url.userName(), m_url.password()).toLatin1();
}

QByteArray RtspClient::digestAuthValue(const QByteArray &challenge,
                                       const QByteArray &method) const
{
    // RFC 2617 Digest：response = MD5(HA1 : nonce [: nc : cnonce : qop] : HA2)
    // HA1 = MD5(user:realm:pass)  HA2 = MD5(method:uri)
    const QByteArray raw = challenge;
    auto field = [&raw](const char *key) -> QByteArray {
        // 取 key="value"（引号可选，qop 等常不带引号）
        const QByteArray pattern = QByteArray(key) + "=";
        int pos = raw.indexOf(pattern);
        if (pos < 0)
            return QByteArray();
        pos += pattern.size();
        const bool quoted = pos < raw.size() && raw.at(pos) == '"';
        if (quoted)
            ++pos;
        QByteArray out;
        while (pos < raw.size()) {
            const char c = raw.at(pos);
            if (quoted && c == '"')
                break;
            if (!quoted && (c == ',' || c == '\r' || c == '\n'))
                break;
            out.append(c);
            ++pos;
        }
        return out;
    };
    const QByteArray realm = field("realm");
    const QByteArray nonce = field("nonce");
    if (nonce.isEmpty())
        return QByteArray();
    const QByteArray qopList = field("qop");
    const QByteArray opaque = field("opaque");
    const QByteArray algorithm = field("algorithm");

    const QByteArray user = m_url.userName().toUtf8();
    const QByteArray pass = m_url.password().toUtf8();
    // Request-URI 与认证 uri 必须一致；且与请求行同样剥掉 userinfo
    const QByteArray uri = requestUri().toUtf8();

    auto md5hex = [](const QByteArray &data) -> QByteArray {
        return QCryptographicHash::hash(data, QCryptographicHash::Md5).toHex();
    };
    QByteArray ha1 = md5hex(user + ':' + realm + ':' + pass);
    // algorithm=MD5-sess 时 HA1 = MD5(HA1:nonce:cnonce)（少见，摄像头基本不用）
    QByteArray ha2 = md5hex(method + ':' + uri);
    QByteArray response;
    QByteArray authPart;
    if (qopList.contains("auth")) {
        const QByteArray nc = "00000001";
        const QByteArray cnonce = QByteArray::number(
            QDateTime::currentMSecsSinceEpoch(), 16);
        response = md5hex(ha1 + ':' + nonce + ':' + nc + ':' + cnonce
                          + ":auth:" + ha2);
        authPart = ", qop=auth, nc=" + nc + ", cnonce=" + cnonce;
    } else {
        response = md5hex(ha1 + ':' + nonce + ':' + ha2);
    }
    Q_UNUSED(algorithm)
    QByteArray out = "Digest username=\"" + user + "\", realm=\"" + realm
        + "\", nonce=\"" + nonce + "\", uri=\"" + uri
        + "\", response=\"" + response + "\"" + authPart;
    if (!opaque.isEmpty())
        out += ", opaque=\"" + opaque + "\"";
    return out;
}

void RtspClient::sendRequest(const QByteArray &method, const QString &uri,
                             const QByteArray &extraHeaders)
{
    ++m_cseq;
    QByteArray req;
    req += method + ' ' + uri.toUtf8() + " RTSP/1.0" + kCrlf;
    req += "CSeq: " + QByteArray::number(m_cseq) + kCrlf;
    req += "User-Agent: " + QByteArray(kUserAgent) + kCrlf;
    req += QByteArray("Accept: application/sdp") + kCrlf;
    const QByteArray auth = authHeader(method);
    if (!auth.isEmpty())
        req += "Authorization: " + auth + kCrlf;
    if (!m_session.isEmpty() && method != "OPTIONS")
        req += "Session: " + m_session.toLatin1() + kCrlf;
    req += extraHeaders;
    req += kCrlf;
    emit logMessage(QStringLiteral("[RTSP] >> %1 %2 (CSeq %3)")
                        .arg(QString::fromLatin1(method), uri)
                        .arg(m_cseq));
    m_socket->write(req);
}

void RtspClient::sendOptions()
{
    advanceTo(Options);
    sendRequest("OPTIONS", requestUri());
    startStepTimer();
}

void RtspClient::sendDescribe()
{
    advanceTo(Describe);
    sendRequest("DESCRIBE", requestUri());
    startStepTimer();
}

quint16 RtspClient::bindUdpPorts()
{
    if (!m_udp)
        m_udp = new UdpPorts;
    // 多 track SETUP / 401 重试会再次进入：端口对已按通告值绑定时直接
    // 复用——重绑会让 track0 已通告的 client_port 失效
    if (m_udp->rtp.state() == QAbstractSocket::BoundState
            && m_udp->rtcp.state() == QAbstractSocket::BoundState
            && m_rtpLocalPort > 0
            && m_udp->rtp.localPort() == quint16(m_rtpLocalPort)
            && m_udp->rtcp.localPort() == quint16(m_rtpLocalPort + 1)) {
        return static_cast<quint16>(m_rtpLocalPort);
    }
    quint16 base = 0;
    // 客户端 RTP 端口必须偶数（RTCP = RTP+1，RFC 3551）
    if (m_rtpLocalPort > 0 && m_rtpLocalPort % 2 == 0) {
        base = static_cast<quint16>(m_rtpLocalPort);
        if (!(m_udp->rtp.bind(QHostAddress::AnyIPv4, base)
                && m_udp->rtcp.bind(QHostAddress::AnyIPv4, base + 1))) {
            emit logMessage(QStringLiteral("[RTSP] 指定端口 %1 绑定失败，改用系统分配")
                                .arg(base));
            delete m_udp;
            m_udp = new UdpPorts;
            base = 0;
        }
    }
    if (base == 0) {
        for (int attempt = 0; attempt < 32; ++attempt) {
            const quint16 cand = static_cast<quint16>(50000 + attempt * 2);
            if (m_udp->rtp.bind(QHostAddress::AnyIPv4, cand)
                    && m_udp->rtcp.bind(QHostAddress::AnyIPv4, cand + 1)) {
                base = cand;
                break;
            }
        }
    }
    if (base == 0)
        return 0; // 全部失败由 SETUP 错误路径收口
    // readyRead 只挂一次：Qt::UniqueConnection 对 functor 无效，多 track
    // SETUP / 401 重试反复进入时靠 hooked 标志去重
    if (!m_udp->hooked) {
        m_udp->hooked = true;
        connect(&m_udp->rtp, &QUdpSocket::readyRead, this, [this]() {
            while (m_udp && m_udp->rtp.hasPendingDatagrams()) {
                const QNetworkDatagram d = m_udp->rtp.receiveDatagram(65536);
                emit udpPayload(0, d.data());
            }
        });
        connect(&m_udp->rtcp, &QUdpSocket::readyRead, this, [this]() {
            while (m_udp && m_udp->rtcp.hasPendingDatagrams()) {
                const QNetworkDatagram d = m_udp->rtcp.receiveDatagram(65536);
                emit udpPayload(1, d.data());
            }
        });
    }
    return base;
}

void RtspClient::sendSetup()
{
    advanceTo(Setup);
    if (m_setupIndex < 0 || m_setupIndex >= m_tracks.size()) {
        finishFailure(VideoFailure::Protocol,
                      QStringLiteral("SDP 媒体轨索引越界（track %1/%2）")
                          .arg(m_setupIndex).arg(m_tracks.size()));
        return;
    }
    const RtspMediaTrack &track = m_tracks.at(m_setupIndex);
    const QString trackUri = track.absoluteControl(m_baseUrl);
    QByteArray transport;
    if (m_transport == TcpInterleaved) {
        const int channel = m_setupIndex * 2;
        transport = "Transport: RTP/AVP/TCP;interleaved="
            + QByteArray::number(channel) + '-'
            + QByteArray::number(channel + 1) + kCrlf;
    } else {
        const quint16 base = bindUdpPorts();
        if (base == 0) {
            finishFailure(VideoFailure::Network,
                          QStringLiteral("本地 UDP 端口绑定失败"));
            return;
        }
        m_rtpLocalPort = base;
        transport = "Transport: RTP/AVP;unicast;client_port="
            + QByteArray::number(base) + '-'
            + QByteArray::number(base + 1) + kCrlf;
    }
    sendRequest("SETUP", trackUri, transport);
    startStepTimer();
}

void RtspClient::sendPlay()
{
    advanceTo(Playing);
    QByteArray extra = "Range: npt=0.000-" + QByteArray(kCrlf);
    sendRequest("PLAY", requestUri(), extra);
    startStepTimer();
}

void RtspClient::sendTeardown()
{
    sendRequest("TEARDOWN", requestUri());
    startStepTimer();
}

// ============ 响应解析 ============

void RtspClient::onReadyRead()
{
    m_rxBuffer += m_socket->readAll();
    // 流上是文本响应与 $ 二进制帧交错，先吃二进制帧（帧长明确），
    // 剩余再按文本解析，直到两者都推不动
    for (;;) {
        if (consumeInterleavedFrame())
            continue;
        if (parseOneResponse())
            continue;
        break;
    }
    if (m_rxBuffer.size() > 4 * 1024 * 1024) {
        // 服务器行为异常（无界头/超大 body），防内存失控
        finishFailure(VideoFailure::Protocol,
                      QStringLiteral("RTSP 接收缓冲异常膨胀，已断开"));
    }
}

bool RtspClient::consumeInterleavedFrame()
{
    if (m_rxBuffer.isEmpty() || m_rxBuffer.at(0) != '$')
        return false;
    if (m_rxBuffer.size() < 4)
        return false; // 帧头不完整，等更多数据
    const int channel = static_cast<quint8>(m_rxBuffer.at(1));
    const int length = (static_cast<quint8>(m_rxBuffer.at(2)) << 8)
        | static_cast<quint8>(m_rxBuffer.at(3));
    if (length < 0 || length > 65535)
        return false;
    if (m_rxBuffer.size() < 4 + length)
        return false; // 帧体不完整
    const QByteArray payload = m_rxBuffer.mid(4, length);
    m_rxBuffer.remove(0, 4 + length);
    if (m_state == Playing || m_state == Setup)
        emit interleavedData(channel, payload);
    return true;
}

bool RtspClient::parseOneResponse()
{
    Response resp;
    switch (consumeResponseHead(&resp)) {
    case HeadOutcome::Parsed:
        break;
    case HeadOutcome::Discarded:
        return true;   // 已丢掉一段脏数据，调用方继续解析
    case HeadOutcome::NeedMore:
    case HeadOutcome::Fatal:
    default:
        // 数据不完整，或已在失败的收口路径上
        return false;
    }

    emit logMessage(QStringLiteral("[RTSP] << %1 (CSeq %2)")
                        .arg(QString::fromLatin1(resp.statusLine))
                        .arg(resp.cseq));
    if (resp.cseq != m_cseq && resp.code >= 200) {
        finishFailure(VideoFailure::Protocol,
                      QStringLiteral("CSeq 错位（期待 %1 收到 %2），服务器协议异常")
                          .arg(m_cseq).arg(resp.cseq));
        return false;
    }

    if (resp.code == 401 && !m_authTried && !m_url.userName().isEmpty()) {
        m_wwwAuth = resp.wwwAuth;
        m_authTried = true;
        emit logMessage(QStringLiteral("[RTSP] 401 认证质询，重发当前指令"));
        if (m_keepalivePending) {
            sendKeepalive();
            return true;
        }
        switch (m_state) {
        case Options:    sendOptions(); break;
        case Describe:   sendDescribe(); break;
        case Setup:      sendSetup(); break;
        case Playing:    sendPlay(); break;
        case TearingDown: sendTeardown(); break;
        default: break;
        }
        return true;
    }
    if (resp.code == 401) {
        finishFailure(VideoFailure::Auth, QStringLiteral("认证失败（401）"));
        return false;
    }
    if (resp.code >= 400) {
        VideoFailure code = VideoFailure::Media;
        if (resp.code == 403)
            code = VideoFailure::Auth;
        else if (resp.code == 404)
            code = VideoFailure::NoVideo;
        else if (resp.code >= 500)
            code = VideoFailure::Network;
        finishFailure(code, QStringLiteral("服务器拒绝：%1").arg(
                          QString::fromLatin1(resp.statusLine)));
        return false;
    }
    if (resp.code < 200) {
        return true; // 1xx 临时响应，忽略等正式响应
    }
    if (m_keepalivePending) {
        // 保活 OPTIONS 的 2xx：只确认会话存活，不推进状态机、不重复 playOk
        m_keepalivePending = false;
        return true;
    }

    // 成功响应按当前状态分发
    dispatchSuccessResponse(resp);
    return true;
}

// 状态行解析：RTSP/1.0 <code> <reason>，CSeq 取自头部行。
// 语义与 R7 拆分前完全一致（code 解析失败为 0，CSeq 缺失为 -1）。
void RtspClient::parseStatusLine(const QList<QByteArray> &lines, Response *resp)
{
    const QList<QByteArray> statusParts = resp->statusLine.split(' ');
    if (statusParts.size() >= 2)
        resp->code = statusParts.at(1).toInt();
    for (const QByteArray &line : lines) {
        if (line.toUpper().startsWith("CSEQ:")) {
            resp->cseq = line.mid(5).trimmed().toInt();
            break;
        }
    }
}

// 头部字段解析：只认 Content-Length / WWW-Authenticate / Session 三项
//（与拆分前同一组字段、同一顺序）。
void RtspClient::parseHeaders(const QList<QByteArray> &lines, Response *resp)
{
    // Qt 5.12 的 QByteArray::startsWith 无大小写参数，用 toUpper 前缀比较
    for (int i = 1; i < lines.size(); ++i) {
        const QByteArray upper = lines.at(i).trimmed().toUpper();
        if (upper.startsWith("CONTENT-LENGTH:"))
            resp->contentLength = lines.at(i).mid(15).trimmed().toInt();
        else if (upper.startsWith("WWW-AUTHENTICATE:"))
            resp->wwwAuth = lines.at(i).mid(17).trimmed();
        else if (upper.startsWith("SESSION:"))
            resp->sessionField = lines.at(i).mid(8).trimmed();
    }
}

// 从接收缓冲切出一条完整响应（头 + 按 Content-Length 的体）。
// 关键约束：m_rxBuffer 的截断只在这里发生，且截断位置与拆分前逐字一致。
RtspClient::HeadOutcome RtspClient::consumeResponseHead(Response *resp)
{
    // 跳过响应间的前导空行（部分服务器 Keep-Alive 会多发 CRLF；
    // 残尾空行污染下一响应会让整个响应被判非 RTSP 而丢弃）
    while (m_rxBuffer.startsWith("\r\n"))
        m_rxBuffer.remove(0, 2);
    // RTSP 响应以空行结束（无 body 时）；有 body 时按 Content-Length 读
    const int headerEnd = m_rxBuffer.indexOf("\r\n\r\n");
    if (headerEnd < 0)
        return HeadOutcome::NeedMore;
    const QByteArray head = m_rxBuffer.left(headerEnd);
    const QList<QByteArray> lines = head.split('\n');
    if (lines.isEmpty())
        return HeadOutcome::NeedMore;
    resp->statusLine = lines.first().trimmed();
    if (!resp->statusLine.startsWith("RTSP/")) {
        // 不是响应：可能是残留脏数据，丢一行再试
        m_rxBuffer.remove(0, headerEnd + 4);
        return HeadOutcome::Discarded;
    }
    parseHeaders(lines, resp);
    if (resp->contentLength < 0 || resp->contentLength > kMaxResponseBodyBytes) {
        // 恶意/畸形响应：负 Content-Length 或超大值会让 totalLen 回绕、
        // 缓冲原样保留，解析循环死转（2026-12-23 审查）。防御性断开
        finishFailure(VideoFailure::Protocol,
                      QStringLiteral("RTSP 响应 Content-Length 非法，服务器协议异常"));
        return HeadOutcome::Fatal;
    }
    const qint64 totalLen = qint64(headerEnd) + 4 + resp->contentLength;
    if (qint64(m_rxBuffer.size()) < totalLen)
        return HeadOutcome::NeedMore; // body 未收全
    resp->body = m_rxBuffer.mid(headerEnd + 4, resp->contentLength);
    m_rxBuffer.remove(0, static_cast<int>(totalLen));
    parseStatusLine(lines, resp);
    return HeadOutcome::Parsed;
}

// 成功响应（2xx/3xx）按当前状态分发：Options/Describe/Setup/Playing/
// TearingDown 各自的落点与信号顺序不变（Describe 段负责 SDP 就绪判定）。
void RtspClient::dispatchSuccessResponse(const Response &resp)
{
    switch (m_state) {
    case Options: {
        m_stepTimer->stop();
        // 401 重试场景下 m_authTried 已置位；首次 OPTIONS 成功后清除防重试标志，
        // 后续指令若再遇 401 仍可重试一次
        m_authTried = false;
        emit optionsOk();
        sendDescribe();
        break;
    }
    case Describe: {
        m_stepTimer->stop();
        m_baseUrl = requestUri();
        parseSdp(resp.body);
        if (m_tracks.isEmpty()) {
            finishFailure(VideoFailure::NoVideo,
                          QStringLiteral("SDP 中没有任何媒体轨（m= 段）"));
            return;
        }
        emit sdpReady(m_tracks, m_baseUrl);
        sendSetup();
        break;
    }
    case Setup: {
        m_stepTimer->stop();
        if (!resp.sessionField.isEmpty()) {
            const QByteArray sessionField = resp.sessionField;
            const int semi = sessionField.indexOf(';');
            m_session = semi > 0 ? QString::fromLatin1(sessionField.left(semi).trimmed())
                                 : QString::fromLatin1(sessionField);
            // 无 ";timeout=" 时不能把整个 Session id 当超时解析：纯数字
            // session id（常见）会被读成数千万秒，保活间隔随之失控，
            // 服务端会话先超时断开（2026-12-09 审查）。
            bool ok = false;
            const int timeout = semi > 0
                ? sessionField.mid(semi + 1).toLongLong(&ok) : 0;
            m_sessionTimeoutSec = ok && timeout > 0 ? static_cast<int>(timeout) : 60;
        }
        const RtspMediaTrack &track = m_tracks.at(m_setupIndex);
        const bool interleaved = m_transport == TcpInterleaved;
        emit setupOk(track, interleaved, m_setupIndex * 2,
                     interleaved ? 0 : m_rtpLocalPort,
                     interleaved ? 0 : (m_udp ? m_rtpLocalPort + 1 : 0));
        ++m_setupIndex;
        if (m_setupIndex < m_tracks.size())
            sendSetup();
        else
            sendPlay();
        break;
    }
    case Playing: {
        m_stepTimer->stop();
        m_keepaliveTimer->start(
            (std::max)(10, m_sessionTimeoutSec / 2) * 1000);
        emit playOk();
        break;
    }
    case TearingDown: {
        m_stepTimer->stop();
        emit teardownOk();
        abortConnection();
        break;
    }
    default:
        break;
    }
}

void RtspClient::parseSdp(const QByteArray &body)
{
    m_tracks.clear();
    m_setupIndex = 0;
    RtspMediaTrack current;
    bool inMedia = false;
    const QString text = QString::fromUtf8(body);
    const QStringList lines = text.split(QLatin1Char('\n'));
    for (QString line : lines) {
        line = line.trimmed();
        if (line.isEmpty())
            continue;
        if (line.startsWith(QLatin1String("m="))) {
            // 新媒体段开始：保存上一段
            if (inMedia && !current.codec.isEmpty())
                m_tracks.append(current);
            current = RtspMediaTrack();
            // m=video 0 RTP/AVP 96
            const QStringList parts = line.mid(2).split(' ');
            if (parts.size() >= 4) {
                current.payloadType = parts.at(3).toInt();
            }
            inMedia = true;
        } else if (inMedia && line.startsWith(QLatin1String("a=rtpmap:"))) {
            int pt = 0, clock = 0, channels = 0;
            QString codec;
            if (parseRtpmap(line.mid(9), &pt, &codec, &clock, &channels)) {
                current.payloadType = pt;
                current.codec = codec;
                current.clockRate = clock;
                current.channels = channels;
            }
        } else if (inMedia && line.startsWith(QLatin1String("a=fmtp:"))) {
            // a=fmtp:96 packetization-mode=1;...
            const QString rest = line.mid(7);
            const int space = rest.indexOf(QLatin1Char(' '));
            if (space > 0)
                current.fmtp = rest.mid(space + 1).trimmed();
        } else if (inMedia && line.startsWith(QLatin1String("a=control:"))) {
            current.control = line.mid(10).trimmed();
        }
    }
    if (inMedia && !current.codec.isEmpty())
        m_tracks.append(current);
}
