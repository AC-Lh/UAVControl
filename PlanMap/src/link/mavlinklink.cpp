#include "mavlinklink.h"

#include <QDebug>
#include <QHostInfo>
#include <QNetworkDatagram>
#include <QTimer>
#include <QUdpSocket>

MavlinkLink::MavlinkLink(QObject *parent)
    : QObject(parent)
{
    // 让 mavlink_message_t 能进信号槽（QSignalSpy 需要）
    qRegisterMetaType<mavlink_message_t>("mavlink_message_t");

    m_socket = new QUdpSocket(this);
    connect(m_socket, &QUdpSocket::readyRead, this, &MavlinkLink::onReadyRead);

    m_heartbeatTimer = new QTimer(this);
    m_heartbeatTimer->setInterval(1000);
    connect(m_heartbeatTimer, &QTimer::timeout,
            this, &MavlinkLink::sendGcsHeartbeat);

    m_stateTimer = new QTimer(this);
    m_stateTimer->setInterval(100);
    connect(m_stateTimer, &QTimer::timeout,
            this, &MavlinkLink::checkHeartbeatTimeout);
}

MavlinkLink::~MavlinkLink()
{
    stop();
}

bool MavlinkLink::start(quint16 port)
{
    stop();
    resetParser();

    const bool ok = m_socket->bind(QHostAddress::AnyIPv4, port,
                                   QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint);
    if (!ok) {
        qWarning() << "[MAVLink] bind failed on udp port" << port
                   << ":" << m_socket->errorString();
        setLinkState(Disconnected);
        return false;
    }

    applyConfiguredPeer();
    // 先赋端口再发状态信号：listenPort 的 NOTIFY 挂在 linkStateChanged 上，
    // QML 在信号里立即重读 listenPort——先通知后赋值会让绑定窗口期读到 0
    m_listenPort = m_socket->localPort();
    setLinkState(Bound);
    m_heartbeatTimer->start();
    m_stateTimer->start();
    qInfo() << "[MAVLink] listening on udp:0.0.0.0:" << m_socket->localPort();
    return true;
}

void MavlinkLink::stop()
{
    if (m_heartbeatTimer) {
        m_heartbeatTimer->stop();
    }
    if (m_stateTimer) {
        m_stateTimer->stop();
    }
    if (m_socket->state() == QAbstractSocket::BoundState) {
        m_socket->close();
    }
    m_listenPort = 0;
    m_hasPeer = false;
    m_peerLocked = false;
    m_lockPort = 0;
    m_peerAddress.clear();
    m_peerPort = 0;
    m_lastHeartbeat.invalidate();
    resetParser();
    setLinkState(Disconnected);
}

bool MavlinkLink::sendMessage(const mavlink_message_t &message)
{
    if (!m_hasPeer || m_peerPort == 0) {
        qWarning() << "[MAVLink] send skipped: no peer learned";
        return false;
    }
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    if (length == 0) {
        qWarning() << "[MAVLink] send skipped: empty MAVLink packet";
        return false;
    }
    const qint64 written = m_socket->writeDatagram(
        reinterpret_cast<const char *>(buffer), length,
        m_peerAddress, m_peerPort);
    if (written != length) {
        qWarning() << "[MAVLink] send failed:" << m_socket->errorString();
        return false;
    }
    return true;
}

void MavlinkLink::setHeartbeatTimeoutMs(int timeoutMs)
{
    m_heartbeatTimeoutMs = qMax(1, timeoutMs);
}

void MavlinkLink::setHeartbeatIntervalMs(int intervalMs)
{
    if (m_heartbeatTimer) {
        m_heartbeatTimer->setInterval(qMax(1, intervalMs));
    }
}

void MavlinkLink::setLockedPeer(const QHostAddress &addr, quint16 port)
{
    if (addr.isNull()) {
        return;
    }
    m_peerAddress = addr;
    m_peerPort = port;              // 0 = 仅按 IP 锁定，端口等首包学习
    m_hasPeer = port != 0;
    m_peerLocked = true;
    m_lockPort = port;
    qInfo() << "[MAVLink] peer locked:" << addr.toString()
            << (port != 0 ? QStringLiteral("port %1").arg(port)
                          : QStringLiteral("(any source port, learned on first packet)"))
            << "-- inbound datagrams from other sources are rejected";
    emit peerChanged();
}

quint16 MavlinkLink::localPort() const
{
    return m_socket->localPort();
}

QString MavlinkLink::peerText() const
{
    if (!m_hasPeer) {
        return QStringLiteral("—");
    }
    return QStringLiteral("%1:%2").arg(m_peerAddress.toString()).arg(m_peerPort);
}

void MavlinkLink::rememberPeer(const QHostAddress &addr, quint16 port)
{
    if (port == 0) {
        return;
    }
    if (m_hasPeer && m_peerAddress == addr && m_peerPort == port) {
        return;
    }
    m_peerAddress = addr;
    m_peerPort = port;
    m_hasPeer = true;
    qInfo() << "[MAVLink] peer learned:" << peerText();
    emit peerChanged();
}

void MavlinkLink::onReadyRead()
{
    while (m_socket->hasPendingDatagrams()) {
        const QNetworkDatagram dg = m_socket->receiveDatagram();
        handleDatagram(dg.data(), dg.senderAddress(), static_cast<quint16>(dg.senderPort()));
    }
}

void MavlinkLink::handleDatagram(const QByteArray &data,
                                 const QHostAddress &sender,
                                 quint16 senderPort)
{
    // 锁定模式下只接受已配置来源的数据报：last-writer-wins 的自动学习
    // 意味着任何向本端口发包的主机都能成为指令目标，锁定是唯一的隔离手段。
    // m_lockPort==0 表示仅按 IP 锁定（源端口不限，即使后续学习到了端口
    // 也不收紧——SITL 重启换临时端口后必须仍能连上）。
    if (m_peerLocked
        && (sender != m_peerAddress
            || (m_lockPort != 0 && senderPort != m_lockPort))) {
        ++m_packetsRejected;
        emit statisticsChanged();
        return;
    }

    rememberPeer(sender, senderPort);

    // 坏包计数只能从**通道状态**里读，有三条实测依据（都在 mavlink_helpers.h）：
    //  1) mavlink_parse_char() 对坏 CRC 也返回 0（第 1026 行 return 0），
    //     所以"看返回值"发现不了坏包；
    //  2) _mav_parse_error() 累加的是 mavlink_get_channel_status() 那一份
    //     （第 1017 行），而不是我们传进去的 m_rxStatus —— 这就是任务书里
    //     "m_rxStatus.parse_error" 恒为 0、坏 CRC 用例失败的原因；
    //  3) mavlink_frame_char_buffer() 在每次调用末尾都把 status->parse_error
    //     清零（第 871 行），所以它是"本字节产生的解析错误数"而不是累计值，
    //     必须在解析完每个字节后立刻取走，不能做跨字节的差值。
    mavlink_status_t *const chanStatus = mavlink_get_channel_status(MAVLINK_COMM_0);

    for (int i = 0; i < data.size(); ++i) {
        const uint8_t byte = static_cast<uint8_t>(data.at(i));
        const uint8_t framing = mavlink_parse_char(MAVLINK_COMM_0, byte, &m_rxMsg, &m_rxStatus);

        if (framing == MAVLINK_FRAMING_OK) {
            ++m_packetsReceived;
            m_lastMessageId = m_rxMsg.msgid;
            if (m_rxMsg.msgid == MAVLINK_MSG_ID_HEARTBEAT
                && m_rxMsg.sysid != 255) {
                m_lastHeartbeat.start();
                setLinkState(Connected);
            }
            emit messageReceived(m_rxMsg);
            emit statisticsChanged();
        }

        if (chanStatus->parse_error != 0) {
            m_packetsDropped += chanStatus->parse_error;
            chanStatus->parse_error = 0; // 取走，避免同一错误被下一个字节重复计入
            emit statisticsChanged();
        }
    }
}

void MavlinkLink::sendGcsHeartbeat()
{
    mavlink_message_t heartbeat{};
    mavlink_msg_heartbeat_pack(255, 190, &heartbeat,
                               MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID,
                               0, 0, 0);
    sendMessage(heartbeat);
}

void MavlinkLink::checkHeartbeatTimeout()
{
    if (m_state != Connected || !m_lastHeartbeat.isValid()) {
        return;
    }
    if (m_lastHeartbeat.elapsed() > m_heartbeatTimeoutMs) {
        setLinkState(Lost);
    }
}

void MavlinkLink::resetParser()
{
    m_rxMsg = {};
    m_rxStatus = {};
    mavlink_reset_channel_status(MAVLINK_COMM_0);
}

void MavlinkLink::applyConfiguredPeer()
{
    const QByteArray configured = qgetenv("MAVLINK_PEER").trimmed();
    if (configured.isEmpty()) {
        return;
    }

    // 两种形态：
    //   ip:port / [v6]:port / 主机名:port —— 精确锁定 + 预配置指令目标；
    //   ip / [v6] / 主机名                —— 仅按来源锁定。SITL 与 mavproxy 的
    //      UDP 源端口是临时的（重启即变），精确端口锁定会误杀合法数据，
    //      此形态下端口从该来源首个合规数据报学习。
    //  裸 IPv6（不含方括号）不支持，与旧版一致。
    QString value = QString::fromLocal8Bit(configured);
    QString hostText;
    QString portText;
    if (value.startsWith(QLatin1Char('['))) {
        const int closing = value.indexOf(QLatin1Char(']'));
        if (closing <= 1) {
            qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
            return;
        }
        hostText = value.mid(1, closing - 1);
        if (closing + 1 < value.size()) {
            if (value.at(closing + 1) != QLatin1Char(':')
                    || closing + 2 >= value.size()) {
                qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
                return;
            }
            portText = value.mid(closing + 2);
        }
    } else {
        const int separator = value.lastIndexOf(QLatin1Char(':'));
        if (separator > 0) {
            hostText = value.left(separator);
            portText = value.mid(separator + 1);
            if (portText.isEmpty()) {
                qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
                return;
            }
        } else {
            hostText = value;
        }
    }

    quint16 port = 0;
    if (!portText.isEmpty()) {
        bool ok = false;
        port = portText.toUShort(&ok);
        if (!ok || port == 0) {
            qWarning() << "[MAVLink] invalid MAVLINK_PEER port:" << value;
            return;
        }
    }

    QHostAddress address(hostText);
    if (address.isNull()) {
        const QHostInfo info = QHostInfo::fromName(hostText);
        if (!info.addresses().isEmpty()) {
            address = info.addresses().first();
        }
    }
    if (address.isNull()) {
        qWarning() << "[MAVLink] cannot resolve MAVLINK_PEER:" << value;
        return;
    }
    // 显式配置对端 = 语义升级为"锁定"：既预配置指令目标（带端口时），
    // 又过滤入站源。不配置时保持自动学习（SITL 对接便利）。
    setLockedPeer(address, port);
}

void MavlinkLink::setLinkState(LinkState s)
{
    if (m_state == s) {
        return;
    }
    m_state = s;
    qInfo() << "[MAVLink] link state ->" << static_cast<int>(s);
    emit linkStateChanged(s);
}
