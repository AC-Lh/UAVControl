#include "replayplayer.h"

#include "linkchannel.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFileInfo>
#include <QHostAddress>
#include <QNetworkInterface>
#include <QTimer>
#include <QUdpSocket>
#include <QtEndian>

namespace {

// 按本地 IP 找出口网卡（与记录侧同一规则；找不到就用系统默认）
QNetworkInterface interfaceForIp(const QString &ip)
{
    if (ip.trimmed().isEmpty()) {
        return QNetworkInterface();
    }
    const QHostAddress want(ip.trimmed());
    if (want.isNull()) {
        return QNetworkInterface();
    }
    const QList<QNetworkInterface> all = QNetworkInterface::allInterfaces();
    for (const QNetworkInterface &ni : all) {
        const QList<QNetworkAddressEntry> entries = ni.addressEntries();
        for (const QNetworkAddressEntry &e : entries) {
            if (e.ip() == want) {
                return ni;
            }
        }
    }
    return QNetworkInterface();
}

} // namespace

ReplayPlayer::ReplayPlayer(const QString &recordsRoot, QObject *parent)
    : QObject(parent)
    , m_recordsRoot(recordsRoot)
{
    m_timer = new QTimer(this);
    m_timer->setSingleShot(true);
    connect(m_timer, &QTimer::timeout, this, &ReplayPlayer::step);
    m_status = QStringLiteral("未回放");
}

ReplayPlayer::~ReplayPlayer()
{
    stop();
}

int ReplayPlayer::progress() const
{
    if (m_totalBytes <= 0) {
        return 0;
    }
    return int(qBound<qint64>(0, m_sentBytes * 1000 / m_totalBytes, 1000));
}

bool ReplayPlayer::start(const QString &itemName, const QVariantList &fileNames,
                         const QString &dstGroup, int dstPort,
                         const QString &localIp, double speed)
{
    stop();

    const QHostAddress dst(dstGroup.trimmed());
    if (!dst.isMulticast()) {
        m_status = QStringLiteral("目的组播地址无效：%1").arg(dstGroup);
        emit stateChanged();
        emit message(m_status);
        return false;
    }
    if (dstPort <= 0 || dstPort > 65535) {
        m_status = QStringLiteral("目的端口无效：%1").arg(dstPort);
        emit stateChanged();
        emit message(m_status);
        return false;
    }
    if (fileNames.isEmpty()) {
        m_status = QStringLiteral("没有可回放的文件");
        emit stateChanged();
        emit message(m_status);
        return false;
    }

    // 只接受纯文件名（防目录穿越），统一拼到该项目的记录目录下
    const QString dirPath = m_recordsRoot + QLatin1Char('/')
            + LinkChannel::safeName(itemName);
    QDir dir(dirPath);
    m_queue.clear();
    m_totalBytes = 0;
    for (const QVariant &v : fileNames) {
        const QString name = QFileInfo(v.toString()).fileName();
        if (name.isEmpty() || name.contains(QStringLiteral(".."))) {
            continue;
        }
        const QString path = dir.filePath(name);
        const QFileInfo fi(path);
        if (!fi.exists() || !fi.isFile()) {
            continue;
        }
        m_queue.append(path);
        m_totalBytes += fi.size();
    }
    if (m_queue.isEmpty()) {
        m_status = QStringLiteral("记录文件不存在：%1").arg(dirPath);
        emit stateChanged();
        emit message(m_status);
        return false;
    }

    m_dstGroup = dstGroup.trimmed();
    m_dstPort = dstPort;
    m_speed = qBound(0.1, speed, 16.0);
    m_sentBytes = 0;
    m_lastTsUs = 0;
    m_hasLast = false;
    m_packets = 0;
    m_bad = 0;
    m_fileIndex = 0;

    m_sock = new QUdpSocket(this);
    // 必须先 bind 再设组播出口：QUdpSocket::setMulticastInterface() 在
    // 未绑定状态下会告警且不生效（Qt 5.12 实测）
    m_sock->bind(QHostAddress(QHostAddress::AnyIPv4), 0);
    const QNetworkInterface iface = interfaceForIp(localIp);
    if (iface.isValid()) {
        m_sock->setMulticastInterface(iface);
    }

    if (!openNextFile()) {
        m_status = QStringLiteral("打开记录文件失败");
        emit stateChanged();
        emit message(m_status);
        return false;
    }

    m_playing = true;
    m_status = QStringLiteral("回放中：%1（%2 个文件，%3×）")
                   .arg(itemName).arg(m_queue.size()).arg(m_speed);
    qInfo() << "[Replay] start" << itemName << "files=" << m_queue.size()
            << "dst=" << m_dstGroup << m_dstPort << "speed=" << m_speed
            << "iface=" << iface.name();
    emit stateChanged();
    emit progressChanged();
    m_timer->start(0);
    return true;
}

void ReplayPlayer::stop()
{
    if (m_timer) {
        m_timer->stop();
    }
    if (m_file.isOpen()) {
        m_file.close();
    }
    if (m_sock) {
        m_sock->deleteLater();
        m_sock = nullptr;
    }
    if (m_playing) {
        m_playing = false;
        m_status = QStringLiteral("已停止回放");
        emit stateChanged();
    }
}

bool ReplayPlayer::openNextFile()
{
    if (m_file.isOpen()) {
        m_file.close();
    }
    if (m_fileIndex >= m_queue.size()) {
        return false;
    }
    const QString path = m_queue.at(m_fileIndex++);
    m_file.setFileName(path);
    if (!m_file.open(QIODevice::ReadOnly)) {
        m_bad++;
        return openNextFile();   // 跳过打不开的文件
    }
    m_currentFile = QFileInfo(path).fileName();
    m_hasLast = false;           // 跨文件时间戳可能不连续，按新基线走
    emit stateChanged();
    return true;
}

void ReplayPlayer::finish(const QString &status)
{
    m_playing = false;
    if (m_timer) {
        m_timer->stop();
    }
    if (m_file.isOpen()) {
        m_file.close();
    }
    if (m_sock) {
        m_sock->deleteLater();
        m_sock = nullptr;
    }
    m_status = status;
    emit stateChanged();
    emit progressChanged();
}

void ReplayPlayer::step()
{
    if (!m_playing) {
        return;
    }
    // 当前文件读完 → 切下一个；全读完 → 结束
    while (m_file.isOpen() && m_file.atEnd()) {
        if (!openNextFile()) {
            finish(QStringLiteral("回放完成：%1 包%2")
                       .arg(m_packets)
                       .arg(m_bad > 0 ? QStringLiteral("，跳过 %1 个文件").arg(m_bad)
                                      : QString()));
            return;
        }
    }
    if (!m_file.isOpen()) {
        if (!openNextFile()) {
            finish(QStringLiteral("回放完成：%1 包").arg(m_packets));
            return;
        }
    }

    char head[12];
    if (m_file.read(head, 12) != 12) {
        if (!openNextFile()) {
            finish(QStringLiteral("回放完成：%1 包").arg(m_packets));
        } else {
            m_timer->start(0);
        }
        return;
    }
    const quint64 tsUs = qFromLittleEndian<quint64>(reinterpret_cast<const uchar *>(head));
    const quint32 len = qFromLittleEndian<quint32>(reinterpret_cast<const uchar *>(head + 8));
    if (len == 0 || len > 65535) {
        // 包头损坏：当前文件剩下的部分不再可信，直接切下一个
        ++m_bad;
        if (!openNextFile()) {
            finish(QStringLiteral("回放结束：%1 包（含损坏块）").arg(m_packets));
        } else {
            m_timer->start(0);
        }
        return;
    }
    QByteArray payload;
    payload.resize(int(len));
    if (m_file.read(payload.data(), len) != qint64(len)) {
        ++m_bad;
        if (!openNextFile()) {
            finish(QStringLiteral("回放结束：%1 包（含截断块）").arg(m_packets));
        } else {
            m_timer->start(0);
        }
        return;
    }

    const QHostAddress dst(m_dstGroup);
    if (m_sock && dst.isMulticast()) {
        m_sock->writeDatagram(payload, dst, quint16(m_dstPort));
    }
    ++m_packets;
    m_sentBytes += 12 + qint64(len);
    if (m_packets % 10 == 1) {
        qInfo() << "[Replay] sent" << m_packets << "of" << int(m_totalBytes) << "bytes";
    }

    // 到下一包的真实间隔（按倍速缩放）
    qint64 delayUs = 0;
    if (m_hasLast && tsUs > m_lastTsUs) {
        delayUs = qint64(tsUs - m_lastTsUs);
    }
    m_lastTsUs = tsUs;
    m_hasLast = true;
    int delayMs = int(qBound<qint64>(0, delayUs / 1000 / m_speed, 600000));

    emit progressChanged();
    m_timer->start(delayMs);
}
