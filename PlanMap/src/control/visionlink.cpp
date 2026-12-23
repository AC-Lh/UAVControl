#include "visionlink.h"

#include "../core/startupconfig.h"

#include <QDebug>
#include <QStringList>

VisionLink::VisionLink(QObject *parent)
    : QObject(parent)
    , m_endpoint(QStringLiteral("127.0.0.1:8765"))
    , m_phase(QStringLiteral("OFFLINE"))
    , m_alt(0.0)
    , m_err(0.0)
    , m_range(0.0)
{
    connect(&m_socket, &QTcpSocket::connected, this, &VisionLink::onConnected);
    connect(&m_socket, &QTcpSocket::disconnected, this, &VisionLink::onDisconnected);
    connect(&m_socket, &QTcpSocket::readyRead, this, &VisionLink::onReadyRead);
#if QT_VERSION >= QT_VERSION_CHECK(5, 15, 0)
    connect(&m_socket, &QTcpSocket::errorOccurred, this, &VisionLink::onSocketError);
#else
    connect(&m_socket, QOverload<QAbstractSocket::SocketError>::of(&QAbstractSocket::error),
            this, &VisionLink::onSocketError);
#endif

    m_retry.setInterval(StartupConfig::visionRetryIntervalMs());
    connect(&m_retry, &QTimer::timeout, this, &VisionLink::connectToService);
    m_retry.start();
    // 任务计时心跳：任务进行中每秒推进 taskSeconds（面板"耗时"实时走表），
    // 定格发生在 DONE（伴飞端给了最终耗时语义）；断开时停表保留最后读数。
    m_tick.setInterval(1000);
    connect(&m_tick, &QTimer::timeout, this, [this]() {
        if (!m_taskClock.isValid())
            return;
        const int sec = static_cast<int>(m_taskClock.elapsed() / 1000);
        if (sec != m_taskSeconds) {
            m_taskSeconds = sec;
            emit changed();
        }
    });
    // 保活：每 5 s 发 STATUS，服务端立即回 PHASE。TCP 半开时写入可能成功
    // 但收不到回应，15 s 无任何行就主动 abort 重连——否则任务在断线期间
    // 结束（DONE 丢失），UI 会永远停在"下降/对准"。间隔/超时可由
    // PLANMAP_VISION_KEEPALIVE_MS / _TIMEOUT_MS 覆盖（默认行为不变）。
    m_lastRx.start();
    m_keepAlive.setInterval(StartupConfig::visionKeepAliveMs());
    const int keepAliveTimeoutMs = StartupConfig::visionKeepAliveTimeoutMs();
    connect(&m_keepAlive, &QTimer::timeout, this, [this, keepAliveTimeoutMs]() {
        if (!isConnected())
            return;
        if (m_lastRx.elapsed() > keepAliveTimeoutMs) {
            qInfo() << "[VISION]" << keepAliveTimeoutMs
                    << "ms 未收到阶段，主动重连";
            m_socket.abort();
            connectToService();
            return;
        }
        sendLine(QByteArrayLiteral("STATUS"));
    });
    m_keepAlive.start();
    // COM-02：伴飞端若启用 UAV_CTRL_TOKEN，连接后第一条必须是 AUTH <token>；
    // 两侧取同一个环境变量，空值保持旧行为（首行 STATUS）。
    m_token = qEnvironmentVariable("UAV_CTRL_TOKEN").trimmed();
    // 首次连接不阻塞启动：伴飞端可能晚于地面站起来
    QTimer::singleShot(0, this, &VisionLink::connectToService);
}

bool VisionLink::isConnected() const
{
    return m_socket.state() == QAbstractSocket::ConnectedState;
}

VisionLink::~VisionLink()
{
    m_retry.stop();
    m_tick.stop();
    m_keepAlive.stop();
    m_socket.abort();
}

void VisionLink::setEndpoint(const QString &endpoint)
{
    const QString trimmed = endpoint.trimmed();
    if (trimmed.isEmpty() || trimmed == m_endpoint)
        return;
    m_endpoint = trimmed;
    emit endpointChanged();
    if (m_socket.state() != QAbstractSocket::UnconnectedState)
        m_socket.abort();
    connectToService();
}

void VisionLink::splitEndpoint(QString *host, quint16 *port) const
{
    const QStringList parts = m_endpoint.split(QLatin1Char(':'));
    *host = parts.value(0, QStringLiteral("127.0.0.1"));
    *port = static_cast<quint16>(parts.value(1, QStringLiteral("8765")).toUShort());
}

void VisionLink::connectToService()
{
    if (m_socket.state() != QAbstractSocket::UnconnectedState)
        return;
    QString host;
    quint16 port = 8765;
    splitEndpoint(&host, &port);
    m_socket.connectToHost(host, port);
}

void VisionLink::onConnected()
{
    qInfo() << "[VISION] 伴飞服务已连接" << m_endpoint;
    m_phase = QStringLiteral("IDLE");
    m_lastRx.restart();
    // COM-02：鉴权必须排在所有业务行之前；未配置 token 时保持旧行为。
    if (!m_token.isEmpty()) {
        if (!sendLine(QStringLiteral("AUTH %1").arg(m_token).toUtf8())) {
            qWarning() << "[VISION] AUTH 发送失败";
        }
    }
    // 断线期间积压的 ABORT 优先补发（逃生动作不能因为一次断线丢失）
    if (m_abortPending) {
        m_abortPending = false;
        if (sendLine(QByteArrayLiteral("ABORT"))) {
            m_last = QStringLiteral("已补发：中止");
        }
    }
    // 重连后主动同步一次当前阶段：任务可能在断线期间已 DONE，不主动问
    // 会一直停在最后一次 PHASE（"对准"），看起来像卡在校准阶段。
    sendLine(QByteArrayLiteral("STATUS"));
    emit changed();
}

void VisionLink::onDisconnected()
{
    qInfo() << "[VISION] 伴飞服务断开";
    m_tick.stop();
    m_phase = QStringLiteral("OFFLINE");
    emit changed();
    // 断线后立即重连，不等 3s 定时器：服务重启/网络抖动时，用户下一次
    // 点返航入槽不应落在重建连接的窗口里。abort 先拉回 Unconnected，
    // connectToService 才会真正发起连接（推迟到下一事件循环避免重入）。
    QTimer::singleShot(0, this, [this]() {
        if (m_socket.state() != QAbstractSocket::UnconnectedState)
            m_socket.abort();
        connectToService();
    });
}

void VisionLink::onSocketError()
{
    // 连接失败属正常情况（伴飞端未起），保持 OFFLINE 并等重连定时器
    if (m_phase != QStringLiteral("OFFLINE")) {
        m_phase = QStringLiteral("OFFLINE");
        emit changed();
    }
}

bool VisionLink::sendLine(const QByteArray &line)
{
    if (m_socket.state() != QAbstractSocket::ConnectedState) {
        connectToService();
        return false;
    }
    if (m_socket.write(line + '\n') < 0) {
        return false;
    }
    m_socket.flush();
    return true;
}

void VisionLink::startVisionLanding()
{
    if (!sendLine(QByteArrayLiteral("START"))) {
        m_last = QStringLiteral("未连接：开始指令未发送");
        emit changed();
        return;
    }
    m_last = QStringLiteral("已下发：开始视觉降落");
    m_taskActive = true;
    m_taskSeconds = 0;
    m_taskClock.start();
    m_tick.start();
    emit changed();
}

bool VisionLink::startReturnDocking()
{
    if (!sendLine(QByteArrayLiteral("RETURN"))) {
        m_last = QStringLiteral("未连接：返航入槽指令未发送");
        emit changed();
        return false;
    }
    m_last = QStringLiteral("已下发：返航入槽");
    m_taskActive = true;
    m_taskSeconds = 0;
    m_taskClock.start();
    m_tick.start();
    emit changed();
    return true;
}

void VisionLink::abortVision()
{
    if (sendLine(QByteArrayLiteral("ABORT"))) {
        m_last = QStringLiteral("已下发：中止");
    } else {
        m_abortPending = true;
        m_last = QStringLiteral("未连接：中止指令未发送，重连后补发");
    }
    emit changed();
}

void VisionLink::onReadyRead()
{
    while (m_socket.canReadLine()) {
        const QString line = QString::fromUtf8(m_socket.readLine()).trimmed();
        if (!line.isEmpty())
            handleLine(line);
    }
}

void VisionLink::handleLine(const QString &line)
{
    // 任何服务端下行都算链路存活（保活定时器据此判断半开连接）
    m_lastRx.restart();
    // PHASE <阶段> ALT <m> ERR <m> RANGE <m>   或   DONE <说明>
    const QStringList tok = line.split(QLatin1Char(' '), QString::SkipEmptyParts);
    if (tok.isEmpty())
        return;

    if (tok.first() == QLatin1String("DONE")) {
        m_phase = QStringLiteral("DONE");
        m_taskActive = false;
        m_last = line.mid(5).trimmed();
        m_tick.stop();
        if (m_taskClock.isValid())
            m_taskSeconds = static_cast<int>(m_taskClock.elapsed() / 1000);
        emit changed();
        return;
    }
    if (tok.first() != QLatin1String("PHASE"))
        return;

    if (tok.size() >= 2) {
        m_phase = tok.at(1);
        // 任务态以伴飞端 PHASE 为准：IDLE/DONE/OFFLINE 之外都算进行中。
        // 断线时不清 m_taskActive（机上任务可能仍在跑），恢复后收到
        // IDLE/DONE 自然会收口。
        m_taskActive = (m_phase != QStringLiteral("IDLE")
                        && m_phase != QStringLiteral("DONE")
                        && m_phase != QStringLiteral("OFFLINE"));
        if (!m_taskActive)
            m_tick.stop();
    }
    for (int i = 2; i + 1 < tok.size(); i += 2) {
        const QString key = tok.at(i);
        if (key == QLatin1String("TAG")) {
            // 双尺度热切换：big / small（旧版伴飞端不发该键，保持空串）
            m_tag = tok.at(i + 1);
            continue;
        }
        bool ok = false;
        const double v = tok.at(i + 1).toDouble(&ok);
        if (!ok)
            continue;
        if (key == QLatin1String("ALT"))
            m_alt = v;
        else if (key == QLatin1String("ERR"))
            m_err = v;
        else if (key == QLatin1String("RANGE"))
            m_range = v;
    }
    emit changed();
}
