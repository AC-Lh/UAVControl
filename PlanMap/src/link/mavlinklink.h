#pragma once

#include "mavlinkchannel.h"

#include <QElapsedTimer>
#include <QHostAddress>
#include <QObject>
#include <QString>

class QUdpSocket;
class QTimer;

// 链路层：只负责"字节 ↔ 报文"，不含任何业务语义（不知道什么是姿态、航点）。
// 上行一律发往从入站数据报学到的 peer —— mavproxy 的 --out 使用临时源端口
// 且不监听 14550，所以不能假定对端端口固定。
class MavlinkLink : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int linkState READ linkState NOTIFY linkStateChanged)
    Q_PROPERTY(QString peerText READ peerText NOTIFY peerChanged)
    Q_PROPERTY(qulonglong packetsReceived READ packetsReceived NOTIFY statisticsChanged)
    Q_PROPERTY(qulonglong packetsDropped READ packetsDropped NOTIFY statisticsChanged)

public:
    enum LinkState {
        Disconnected = 0, // 未监听
        Bound,            // 已绑定端口，尚无心跳
        Connected,        // 心跳正常
        Lost              // 曾经连上，心跳超时
    };
    Q_ENUM(LinkState)

    explicit MavlinkLink(QObject *parent = nullptr);
    ~MavlinkLink() override;

    // port = 0 时由系统分配（测试用）；返回是否绑定成功
    bool start(quint16 port = 14550);
    void stop();

    // 测试入口：直接喂入一个数据报，绕过 socket
    void handleDatagram(const QByteArray &data,
                        const QHostAddress &sender,
                        quint16 senderPort);
    bool sendMessage(const mavlink_message_t &message);
    void setHeartbeatTimeoutMs(int timeoutMs);
    void setHeartbeatIntervalMs(int intervalMs);

    // 已学到的 peer 的本地端口（测试用）
    quint16 localPort() const;

    LinkState linkState() const { return m_state; }
    QString peerText() const;
    quint32 lastMessageId() const { return m_lastMessageId; }
    qulonglong packetsReceived() const { return m_packetsReceived; }
    qulonglong packetsDropped() const { return m_packetsDropped; }

signals:
    void messageReceived(const mavlink_message_t &msg);
    void linkStateChanged(LinkState state);
    void peerChanged();
    void statisticsChanged();

private slots:
    void onReadyRead();
    void sendGcsHeartbeat();
    void checkHeartbeatTimeout();

private:
    void setLinkState(LinkState s);
    void rememberPeer(const QHostAddress &addr, quint16 port);
    void resetParser();
    void applyConfiguredPeer();

    QUdpSocket *m_socket = nullptr;
    QTimer *m_heartbeatTimer = nullptr;
    QTimer *m_stateTimer = nullptr;
    mavlink_message_t m_rxMsg{};
    mavlink_status_t m_rxStatus{};
    QHostAddress m_peerAddress;
    quint16 m_peerPort = 0;
    bool m_hasPeer = false;
    LinkState m_state = Disconnected;
    quint32 m_lastMessageId = 0;
    qulonglong m_packetsReceived = 0;
    qulonglong m_packetsDropped = 0;
    QElapsedTimer m_lastHeartbeat;
    int m_heartbeatTimeoutMs = 3000;
};
