#include "clocksync.h"

#include <QElapsedTimer>
#include <QNetworkDatagram>

#include <chrono>

namespace {
constexpr int kIntervalMs = 2000;   // 探测周期
constexpr qint64 kStaleNs = 10000000000LL;  // 10s 无新样本失效
}

ClockSync::ClockSync(QObject *parent)
    : QObject(parent)
{
    m_timer.setInterval(kIntervalMs);
    connect(&m_timer, &QTimer::timeout, this, &ClockSync::sendPing);
    connect(&m_sock, &QUdpSocket::readyRead, this, &ClockSync::onReadyRead);
}

qint64 ClockSync::monotonicNs()
{
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

void ClockSync::setTarget(const QString &host, quint16 port)
{
    const QHostAddress addr(host.trimmed());
    if (addr.isNull() || port == 0) {
        stop();
        return;
    }
    m_host = addr;
    m_port = port;
    m_bestRttMs = 1e9;
    m_bestOffsetNs = 0;
    m_missed = 0;
    setValid(false);
}

void ClockSync::start()
{
    if (m_host.isNull() || m_port == 0)
        return;
    if (m_sock.state() != QAbstractSocket::BoundState) {
        if (!m_sock.bind(QHostAddress(QHostAddress::AnyIPv4), quint16(0)))
            return;
    }
    m_timer.start();
    sendPing();
}

void ClockSync::stop()
{
    m_timer.stop();
    m_sock.close();
    m_bestRttMs = 1e9;
    m_missed = 0;
    setValid(false);
}

void ClockSync::setValid(bool on)
{
    if (m_valid == on)
        return;
    m_valid = on;
    if (!on) {
        m_rttMs = -1.0;
        m_offsetNs = 0;
    }
    emit changed();
}

void ClockSync::sendPing()
{
    if (m_host.isNull() || m_port == 0)
        return;
    const qint64 now = monotonicNs();
    if (m_valid && m_bestAtNs > 0 && now - m_bestAtNs > kStaleNs)
        setValid(false);
    m_lastPingNs = now;
    const QByteArray msg = "PING " + QByteArray::number(now) + "\n";
    m_sock.writeDatagram(msg, m_host, m_port);
}

void ClockSync::onReadyRead()
{
    while (m_sock.hasPendingDatagrams()) {
        const QNetworkDatagram dg = m_sock.receiveDatagram();
        const qint64 t3 = monotonicNs();
        const QList<QByteArray> tok = dg.data().trimmed().split(' ');
        if (tok.size() != 4 || tok.at(0) != QByteArrayLiteral("PONG"))
            continue;
        bool ok0 = false, ok1 = false, ok2 = false;
        const qint64 t0 = tok.at(1).toLongLong(&ok0);
        const qint64 t1 = tok.at(2).toLongLong(&ok1);
        const qint64 t2 = tok.at(3).toLongLong(&ok2);
        if (!ok0 || !ok1 || !ok2 || t0 != m_lastPingNs)
            continue;
        const qint64 rttNs = (t3 - t0) - (t2 - t1);
        if (rttNs < 0)
            continue;
        const double rttMs = double(rttNs) / 1e6;
        // 30s 重新基线：避免长期运行后本机/Pi 单调时钟频差让偏移变陈旧
        if (m_bestAtNs > 0 && t3 - m_bestAtNs > 30000000000LL)
            m_bestRttMs = 1e9;
        if (rttMs < m_bestRttMs) {
            m_bestRttMs = rttMs;
            m_bestOffsetNs = ((t1 - t0) + (t2 - t3)) / 2;
            m_bestAtNs = t3;
            m_offsetNs = m_bestOffsetNs;
            m_rttMs = rttMs;
            m_missed = 0;
            setValid(true);
            emit changed();
        }
    }
}
