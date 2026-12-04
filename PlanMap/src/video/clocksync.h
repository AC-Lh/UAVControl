#pragma once

#include <QHostAddress>
#include <QObject>
#include <QTimer>
#include <QUdpSocket>

// 与树莓派 timesync 服务（UDP 8770）的时钟同步。
//
// 每 2s 发 PING <t0_ns>，收 PONG <t0> <t1> <t2>：
//   t0/t3 = 本机 steady_clock，t1/t2 = Pi monotonic_ns
//   RTT = (t3-t0) - (t2-t1)
//   offset(Pi - Local) = ((t1-t0) + (t2-t3)) / 2
// 只采用 RTT 最小的样本（时钟偏移估计对排队延迟极敏感），10s 无新样本失效。
class ClockSync : public QObject
{
    Q_OBJECT
public:
    explicit ClockSync(QObject *parent = nullptr);

    void setTarget(const QString &host, quint16 port = 8770);
    void start();
    void stop();

    bool valid() const { return m_valid; }
    qint64 offsetNs() const { return m_offsetNs; }
    double rttMs() const { return m_rttMs; }

    // 本机单调时钟纳秒（与 Pi monotonic_ns 同速率、不同原点）
    static qint64 monotonicNs();

signals:
    void changed();

private:
    void sendPing();
    void onReadyRead();
    void setValid(bool on);

    QUdpSocket m_sock;
    QTimer m_timer;
    QHostAddress m_host;
    quint16 m_port = 8770;
    bool m_valid = false;
    qint64 m_offsetNs = 0;
    double m_rttMs = -1.0;
    qint64 m_lastPingNs = 0;
    qint64 m_bestAtNs = 0;
    double m_bestRttMs = 1e9;
    qint64 m_bestOffsetNs = 0;
    int m_missed = 0;
};
