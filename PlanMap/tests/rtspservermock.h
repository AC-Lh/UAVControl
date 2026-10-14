#pragma once

#include <QHostAddress>
#include <QObject>
#include <QTcpServer>
#include <QTcpSocket>
#include <QVector>

// 最小 RTSP 服务器 mock（TCP interleaved 模式）：按收到的请求回标准
// 响应，供 RtspClient / VideoController 的环回测试。
//
// 可调行为：Digest 认证质询、SETUP 拒绝、指定 CSeq 沉默（测超时）、
// interleaved 媒体帧注入、主动断开（测重连）。请求文本全部留档供断言。
class RtspServerMock : public QObject
{
    Q_OBJECT
public:
    bool requireDigest = false;      // 无 Authorization 时回 401 质询
    bool failSetup = false;          // SETUP 回 454
    int silenceCseq = 0;             // 该 CSeq 不响应（测指令超时）
    QByteArray sdpBody =
        "v=0\r\n"
        "o=- 0 0 IN IP4 127.0.0.1\r\n"
        "s=PlanMapMock\r\n"
        "t=0 0\r\n"
        "m=video 0 RTP/AVP 96\r\n"
        "a=rtpmap:96 H264/90000\r\n"
        "a=fmtp:96 packetization-mode=1;sprop-parameter-sets=Z2QAH6zZQFAFuwFsgAAAAwAQAAADAyDqIjkA=,aOvjyyLA\r\n"
        "a=control:trackID=0\r\n";

    QVector<QByteArray> requestLines; // 每个请求的首行（METHOD uri RTSP/1.0）
    QVector<QByteArray> rawRequests;  // 完整请求文本

    bool start()
    {
        connect(&m_server, &QTcpServer::newConnection,
                this, &RtspServerMock::onNewConnection);
        return m_server.listen(QHostAddress::LocalHost,
                               static_cast<quint16>(0));
    }
    quint16 port() const { return m_server.serverPort(); }
    int connectionCount() const { return m_connections; }

    // 向客户端注入一个 TCP interleaved 帧（$ + channel + len + payload）
    void injectInterleaved(int channel, const QByteArray &payload)
    {
        if (!m_client)
            return;
        QByteArray frame;
        frame.append(char('$'));
        frame.append(char(channel));
        const quint16 len = static_cast<quint16>(payload.size());
        frame.append(char((len >> 8) & 0xFF));
        frame.append(char(len & 0xFF));
        frame.append(payload);
        m_client->write(frame);
    }

    void closeClient()
    {
        if (m_client) {
            m_client->disconnectFromHost();
        }
    }

private slots:
    void onNewConnection()
    {
        m_client = m_server.nextPendingConnection();
        ++m_connections;
        connect(m_client, &QTcpSocket::readyRead,
                this, &RtspServerMock::onReadyRead);
    }

    void onReadyRead()
    {
        m_buffer += m_client->readAll();
        for (;;) {
            const int end = m_buffer.indexOf("\r\n\r\n");
            if (end < 0)
                return;
            const QByteArray head = m_buffer.left(end);
            int contentLength = 0;
            const QList<QByteArray> lines = head.split('\n');
            for (const QByteArray &line : lines) {
                if (line.toUpper().startsWith("CONTENT-LENGTH:"))
                    contentLength = line.mid(15).trimmed().toInt();
            }
            const int total = end + 4 + contentLength;
            if (m_buffer.size() < total)
                return;
            const QByteArray request = m_buffer.left(total);
            m_buffer.remove(0, total);
            respond(request);
        }
    }

private:
    void respond(const QByteArray &request)
    {
        rawRequests.append(request);
        const QList<QByteArray> lines = request.split('\n');
        const QByteArray firstLine = lines.first().trimmed();
        requestLines.append(firstLine);

        // 解析 CSeq 与 Authorization
        int cseq = 0;
        bool hasAuth = false;
        QByteArray authValue;
        QByteArray transport;
        for (const QByteArray &line : lines) {
            const QByteArray upper = line.trimmed().toUpper();
            if (upper.startsWith("CSEQ:"))
                cseq = line.mid(5).trimmed().toInt();
            else if (upper.startsWith("AUTHORIZATION:")) {
                hasAuth = true;
                authValue = line.mid(14).trimmed();
            } else if (upper.startsWith("TRANSPORT:"))
                transport = line.mid(10).trimmed();
            else if (upper.startsWith("SESSION:"))
                m_lastSessionRequest = line.mid(8).trimmed();
        }
        if (firstLine.startsWith("SETUP"))
            m_lastSetupTransport = transport;

        const QList<QByteArray> parts = firstLine.split(' ');
        const QByteArray method = parts.value(0);

        if (cseq == silenceCseq)
            return; // 沉默，让客户端超时

        // requireDigest 模式下必须携带 Digest 认证（Basic 也算未认证，
        // 才能真实触发 401 质询 → 客户端 Digest 重试链）
        const bool authOk = !requireDigest || authValue.startsWith("Digest");

        QByteArray resp = "RTSP/1.0 200 OK\r\n";
        resp += "CSeq: " + QByteArray::number(cseq) + "\r\n";

        if (method == "OPTIONS") {
            if (!authOk) {
                resp = "RTSP/1.0 401 Unauthorized\r\n";
                resp += "CSeq: " + QByteArray::number(cseq) + "\r\n";
                resp += "WWW-Authenticate: Digest realm=\"PlanMap\", "
                        "nonce=\"5cada9f0e1b24d97\", qop=\"auth\"\r\n\r\n";
                m_client->write(resp);
                return;
            }
            resp += "Public: OPTIONS, DESCRIBE, SETUP, PLAY, TEARDOWN\r\n\r\n";
        } else if (method == "DESCRIBE") {
            if (!authOk) {
                resp = "RTSP/1.0 401 Unauthorized\r\n";
                resp += "CSeq: " + QByteArray::number(cseq) + "\r\n";
                resp += "WWW-Authenticate: Digest realm=\"PlanMap\", "
                        "nonce=\"5cada9f0e1b24d97\", qop=\"auth\"\r\n\r\n";
                m_client->write(resp);
                return;
            }
            resp += "Content-Type: application/sdp\r\n";
            resp += "Content-Length: "
                + QByteArray::number(sdpBody.size()) + "\r\n\r\n";
            resp += sdpBody;
        } else if (method == "SETUP") {
            if (failSetup) {
                resp = "RTSP/1.0 454 Session Not Found\r\n";
                resp += "CSeq: " + QByteArray::number(cseq) + "\r\n\r\n";
                m_client->write(resp);
                return;
            }
            resp += "Session: 0123456789;timeout=30\r\n";
            resp += "Transport: " + transport + "\r\n\r\n";
        } else if (method == "PLAY") {
            resp += "Session: 0123456789\r\n";
            resp += "RTP-Info: url=trackID=0;seq=1;rtptime=0\r\n\r\n";
        } else if (method == "TEARDOWN") {
            resp += "Session: 0123456789\r\n\r\n";
        }
        // 各分支已带完整 CRLF 收尾（body 按语义不加尾行），勿再补空行——
        // 残尾 "\r\n" 曾污染客户端下一响应解析（现客户端已健壮化，仍保持干净）
        m_client->write(resp);
    }

public:
    QByteArray lastSetupTransport() const { return m_lastSetupTransport; }
    QByteArray lastSessionHeader() const { return m_lastSessionRequest; }

private:
    QTcpServer m_server;
    QTcpSocket *m_client = nullptr;
    QByteArray m_buffer;
    QByteArray m_lastSetupTransport;
    QByteArray m_lastSessionRequest;
    int m_connections = 0;
};
