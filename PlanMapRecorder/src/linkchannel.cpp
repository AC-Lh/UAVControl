#include "linkchannel.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QHostAddress>
#include <QNetworkInterface>
#include <QTimer>
#include <QUdpSocket>
#include <QtEndian>

#include <chrono>

namespace {

// 分块大小：默认 500 MB（草稿图里每段 bin 下面都写着 500M）。
// 现场想调块大小可用 PLANMAP_RECORDER_BLOCK_MB（或 BLOCK_KB）覆盖，
// 自测也靠它用小容量验证切块逻辑，避免真的写 500MB。
qint64 blockBytes()
{
    static const qint64 value = []() {
        bool ok = false;
        const int mb = qEnvironmentVariableIntValue("PLANMAP_RECORDER_BLOCK_MB", &ok);
        if (ok && mb > 0) {
            return qint64(mb) * 1024 * 1024;
        }
        const int kb = qEnvironmentVariableIntValue("PLANMAP_RECORDER_BLOCK_KB", &ok);
        if (ok && kb > 0) {
            return qint64(kb) * 1024;
        }
        return 500LL * 1024 * 1024;
    }();
    return value;
}

// 按本地 IP 找网卡：组播加入与转发出口都要绑定到同一块网卡，
// 否则多网卡机器上会"收得到但不转发"或"收不到"。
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

// 项目名 → 可用作目录/文件名的安全串（只留字母数字与下划线，中文保留）
QString LinkChannel::safeName(const QString &name)
{
    QString out;
    out.reserve(name.size());
    for (const QChar &c : name) {
        const ushort u = c.unicode();
        if (c.isLetterOrNumber() || c == QLatin1Char('_') || c == QLatin1Char('-')
                || u > 0x7F) {
            out.append(c);
        } else {
            out.append(QLatin1Char('_'));
        }
    }
    return out.isEmpty() ? QStringLiteral("item") : out;
}

LinkChannel::LinkChannel(QObject *parent)
    : QObject(parent)
{
    m_tickTimer = new QTimer(this);
    m_tickTimer->setInterval(1000);
    connect(m_tickTimer, &QTimer::timeout, this, &LinkChannel::onTick);
}

LinkChannel::~LinkChannel()
{
    stop();
}

qint64 LinkChannel::nowUs() const
{
    // 起录墙钟锚点 + 单调增量：文件内严格单调，又能被外部按"约 Unix 微秒"解析
    return m_baseWallUs + m_mono.nsecsElapsed() / 1000;
}

QString LinkChannel::currentFilePath() const
{
    if (m_dir.isEmpty() || m_fileName.isEmpty()) {
        return QString();
    }
    return m_dir + QLatin1Char('/') + m_fileName;
}

QString LinkChannel::stateText() const
{
    if (!m_error.isEmpty()) {
        return QStringLiteral("错误：%1").arg(m_error);
    }
    return m_running ? QStringLiteral("记录中") : QStringLiteral("已停止");
}

QByteArray LinkChannel::parseHeaderBytes(const QString &text) const
{
    QString t = text.trimmed();
    if (t.isEmpty() || t == QStringLiteral("无")) {
        return QByteArray();
    }
    t.remove(QLatin1Char(' '));
    t.remove(QLatin1Char('-'));
    t.remove(QStringLiteral("0x"), Qt::CaseInsensitive);
    if (t.size() % 2 != 0) {
        return QByteArray();
    }
    return QByteArray::fromHex(t.toLatin1());
}

bool LinkChannel::prepareOutput(QString *error)
{
    m_dir = QStringLiteral("%1/%2").arg(m_rootDir, safeName(m_cfg.name));
    if (!QDir().mkpath(m_dir)) {
        *error = QStringLiteral("无法创建记录目录：%1").arg(m_dir);
        return false;
    }
    m_stamp = QDateTime::currentDateTime()
                  .toString(QStringLiteral("yyyyMMdd_hhmmss"));
    m_sequence = 0;
    return openNextBlock(error);
}

bool LinkChannel::openNextBlock(QString *error)
{
    closeOutput();
    ++m_sequence;
    m_fileName = QStringLiteral("%1_%2_%3.bin")
                     .arg(safeName(m_cfg.name), m_stamp,
                          QStringLiteral("%1").arg(m_sequence, 4, 10,
                                                   QLatin1Char('0')));
    m_file.setFileName(currentFilePath());
    if (!m_file.open(QIODevice::WriteOnly)) {
        m_fileName.clear();
        *error = QStringLiteral("无法创建记录文件：%1")
                     .arg(m_file.errorString());
        return false;
    }
    m_blockBytes = 0;
    return true;
}

void LinkChannel::closeOutput()
{
    if (m_file.isOpen()) {
        m_file.flush();
        m_file.close();
    }
}

bool LinkChannel::start(const Config &cfg, const QString &rootDir, QString *error)
{
    if (m_running) {
        return true;   // 幂等
    }
    m_cfg = cfg;
    m_error.clear();
    m_rootDir = rootDir;
    m_packets = 0;
    m_bytes = 0;
    m_headerHits = 0;
    m_badFrames = 0;
    m_tickBytes = 0;
    m_bps = 0.0;
    m_headerBytes = parseHeaderBytes(cfg.header);

    if (cfg.name.trimmed().isEmpty()) {
        m_error = QStringLiteral("项目名为空");
        *error = m_error;
        return false;
    }
    const QHostAddress group(cfg.recGroup.trimmed());
    if (cfg.recGroup.trimmed().isEmpty() || !group.isMulticast()) {
        m_error = QStringLiteral("记录组播地址无效：%1").arg(cfg.recGroup);
        *error = m_error;
        return false;
    }
    if (cfg.recPort <= 0 || cfg.recPort > 65535) {
        m_error = QStringLiteral("记录端口无效：%1").arg(cfg.recPort);
        *error = m_error;
        return false;
    }

    // 本地网卡：组播加入 + 转发出口都用它（多网卡机器必须指定）
    const QNetworkInterface iface = interfaceForIp(cfg.localIp);
    if (!cfg.localIp.trimmed().isEmpty() && !iface.isValid()) {
        m_error = QStringLiteral("本机未找到网卡 %1").arg(cfg.localIp);
        *error = m_error;
        return false;
    }

    m_sock = new QUdpSocket(this);
    const QHostAddress bindAddr = cfg.localIp.trimmed().isEmpty()
            ? QHostAddress(QHostAddress::AnyIPv4)
            : QHostAddress(cfg.localIp.trimmed());
    if (!m_sock->bind(bindAddr, quint16(cfg.recPort),
                      QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint)) {
        m_error = QStringLiteral("绑定 %1:%2 失败：%3")
                      .arg(bindAddr.toString()).arg(cfg.recPort)
                      .arg(m_sock->errorString());
        *error = m_error;
        m_sock->deleteLater();
        m_sock = nullptr;
        return false;
    }
    const bool joined = iface.isValid()
            ? m_sock->joinMulticastGroup(group, iface)
            : m_sock->joinMulticastGroup(group);
    if (!joined) {
        m_error = QStringLiteral("加入组播 %1 失败：%2")
                      .arg(group.toString(), m_sock->errorString());
        *error = m_error;
        m_sock->deleteLater();
        m_sock = nullptr;
        return false;
    }
    connect(m_sock, &QUdpSocket::readyRead, this, &LinkChannel::onReadyRead);

    // 转发出口：目的组播有效才建（只记录不转发时留空）
    const QHostAddress dst(cfg.dstGroup.trimmed());
    if (dst.isMulticast() && cfg.dstPort > 0) {
        m_fwd = new QUdpSocket(this);
        // 先 bind 才能设组播出口（未绑定状态下 setMulticastInterface 无效）
        m_fwd->bind(QHostAddress(QHostAddress::AnyIPv4), 0);
        if (iface.isValid()) {
            m_fwd->setMulticastInterface(iface);
        }
    }

    if (!prepareOutput(error)) {
        m_error = *error;
        return false;
    }
    m_baseWallUs = qint64(std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count());
    m_mono.restart();
    m_running = true;
    m_tickTimer->start();
    return true;
}

void LinkChannel::stop()
{
    if (!m_running) {
        return;
    }
    m_running = false;
    m_tickTimer->stop();
    closeOutput();
    if (m_sock) {
        disconnect(m_sock, nullptr, this, nullptr);
        m_sock->deleteLater();
        m_sock = nullptr;
    }
    if (m_fwd) {
        m_fwd->deleteLater();
        m_fwd = nullptr;
    }
}

void LinkChannel::onReadyRead()
{
    if (!m_running || !m_sock) {
        return;
    }
    while (m_sock->hasPendingDatagrams()) {
        const qint64 pending = m_sock->pendingDatagramSize();
        if (pending <= 0) {
            break;
        }
        QByteArray payload;
        payload.resize(int(pending));
        const qint64 n = m_sock->readDatagram(payload.data(), payload.size());
        if (n <= 0) {
            continue;
        }
        payload.resize(int(n));

        const qint64 tsUs = nowUs();
        // 包头：8 字节微秒时间戳 + 4 字节长度（小端），后跟原始字节
        char head[12];
        qToLittleEndian<quint64>(quint64(tsUs), head);
        qToLittleEndian<quint32>(quint32(n), head + 8);
        if (m_file.write(head, 12) != 12 || m_file.write(payload) != n) {
            m_error = QStringLiteral("写入失败：%1").arg(m_file.errorString());
            stop();
            return;
        }
        m_blockBytes += 12 + n;
        m_packets++;
        m_bytes += quint64(n);
        m_tickBytes += quint64(n);

        // 帧头只做识别与统计（不拆包、不改数据）
        if (!m_headerBytes.isEmpty()) {
            if (payload.startsWith(m_headerBytes)) {
                m_headerHits++;
            } else {
                m_badFrames++;
            }
        }

        // 转发到目的组播（回放共用同一出口语义）
        const QHostAddress dst(m_cfg.dstGroup.trimmed());
        if (m_fwd && dst.isMulticast() && m_cfg.dstPort > 0) {
            m_fwd->writeDatagram(payload, dst, quint16(m_cfg.dstPort));
        }

        if (m_blockBytes >= blockBytes()) {
            QString err;
            if (!openNextBlock(&err)) {
                m_error = err;
                stop();
                return;
            }
        }
    }
}

void LinkChannel::onTick()
{
    if (!m_running) {
        return;
    }
    m_file.flush();
    m_bps = double(m_tickBytes);
    m_tickBytes = 0;
}

