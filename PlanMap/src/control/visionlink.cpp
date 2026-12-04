#include "visionlink.h"

#include <QDebug>
#include <QStringList>

namespace {
constexpr int kRetryMs = 3000;      // 断线重连间隔
constexpr int kKeepAliveMs = 20000; // 未使用，保留语义位
}

VisionLink::VisionLink(QObject *parent)
    : QObject(parent)
    , m_endpoint(QStringLiteral("127.0.0.1:8765"))
    , m_phase(QStringLiteral("OFFLINE"))
    , m_alt(0.0)
    , m_err(0.0)
    , m_range(0.0)
{
    Q_UNUSED(kKeepAliveMs)

    connect(&m_socket, &QTcpSocket::connected, this, &VisionLink::onConnected);
    connect(&m_socket, &QTcpSocket::disconnected, this, &VisionLink::onDisconnected);
    connect(&m_socket, &QTcpSocket::readyRead, this, &VisionLink::onReadyRead);
#if QT_VERSION >= QT_VERSION_CHECK(5, 15, 0)
    connect(&m_socket, &QTcpSocket::errorOccurred, this, &VisionLink::onSocketError);
#else
    connect(&m_socket, QOverload<QAbstractSocket::SocketError>::of(&QAbstractSocket::error),
            this, &VisionLink::onSocketError);
#endif

    m_retry.setInterval(kRetryMs);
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
    // 断线期间积压的 ABORT 优先补发（逃生动作不能因为一次断线丢失）
    if (m_abortPending) {
        m_abortPending = false;
        if (sendLine(QByteArrayLiteral("ABORT"))) {
            m_last = QStringLiteral("已补发：中止");
        }
    }
    emit changed();
}

void VisionLink::onDisconnected()
{
    qInfo() << "[VISION] 伴飞服务断开";
    m_tick.stop();
    m_phase = QStringLiteral("OFFLINE");
    emit changed();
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

void VisionLink::startReturnDocking()
{
    if (!sendLine(QByteArrayLiteral("RETURN"))) {
        m_last = QStringLiteral("未连接：返航入槽指令未发送");
        emit changed();
        return;
    }
    m_last = QStringLiteral("已下发：返航入槽");
    m_taskActive = true;
    m_taskSeconds = 0;
    m_taskClock.start();
    m_tick.start();
    emit changed();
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
