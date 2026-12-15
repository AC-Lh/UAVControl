#ifdef _WIN32
// winsock2 必须先于 windows.h（Qt 头可能间接包含），否则 winsock 冲突
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <icmpapi.h>
#endif

#include "linkmanager.h"

#include "mavlinklink.h"

#include <QDebug>
#include <QtConcurrent>

LinkManager::LinkManager(QObject *parent)
    : QObject(parent)
{
    // 网络 RTT：2s 一次 ICMP echo，只作用于已连接的主链路。
    // P-1（2026-12-04）：IcmpSendEcho 会阻塞，必须放到工作线程；
    // GUI 线程只负责取 host、发起 future、收结果。
    m_rttWatcher = new QFutureWatcher<int>(this);
    connect(m_rttWatcher, &QFutureWatcher<int>::finished,
            this, &LinkManager::onRttProbeFinished);
    m_rttTimer.setInterval(2000);
    connect(&m_rttTimer, &QTimer::timeout, this, &LinkManager::startRttProbe);
    m_rttTimer.start();
    startRttProbe();

    // UX-ER-05：断链透明重连（1s 倒计时，3s 一次重启，最多 10 次）
    m_reconnectTimer.setInterval(1000);
    connect(&m_reconnectTimer, &QTimer::timeout,
            this, &LinkManager::onReconnectTick);
    m_recoveredTimer.setSingleShot(true);
    m_recoveredTimer.setInterval(3000);
    connect(&m_recoveredTimer, &QTimer::timeout, this, [this]() {
        m_reconnectRecovered = false;
        emit linkStatesChanged();
    });
    connect(this, &LinkManager::linkStatesChanged,
            this, &LinkManager::updateReconnectState);
}

int LinkManager::pingOnce(const QString &host, int timeoutMs)
{
#ifdef _WIN32
    HANDLE h = IcmpCreateFile();
    if (h == INVALID_HANDLE_VALUE)
        return -1;
    // 只接受 IPv4 字面量；主机名/IPv6 直接返回 -1（不阻塞）。
    // MinGW 7.3 + 默认 _WIN32_WINNT 下 InetPtonA 未声明，这里继续用
    // inet_addr：它只做字面量解析，不会触发 DNS。
    IPAddr addr = inet_addr(host.toLatin1().constData());
    if (addr == INADDR_NONE) {
        IcmpCloseHandle(h);
        return -1;
    }
    char payload[32] = {0};
    char reply[sizeof(ICMP_ECHO_REPLY) + sizeof(payload) + 8] = {0};
    const DWORD n = IcmpSendEcho(h, addr, payload, sizeof(payload), nullptr,
                                 reply, sizeof(reply), DWORD(timeoutMs));
    int rtt = -1;
    if (n > 0) {
        auto *echo = reinterpret_cast<ICMP_ECHO_REPLY *>(reply);
        if (echo->Status == IP_SUCCESS)
            rtt = int(echo->RoundTripTime);
    }
    IcmpCloseHandle(h);
    return rtt;
#else
    Q_UNUSED(host)
    Q_UNUSED(timeoutMs)
    return -1;
#endif
}

void LinkManager::startRttProbe()
{
    if (m_rttInFlight)
        return;

    QString host;
    MavlinkLink *link = primaryLink();
    if (link && link->linkState() == MavlinkLink::Connected) {
        const QString peer = link->peerText();
        const int sep = peer.lastIndexOf(QLatin1Char(':'));
        host = sep > 0 ? peer.left(sep) : peer;
        if (host == QStringLiteral("—"))
            host.clear();
    }

    if (host.isEmpty()) {
        if (m_rttMs != -1) {
            m_rttMs = -1;
            emit rttChanged();
        }
        return;
    }

    m_rttInFlight = true;
    // 超时压到 200ms：即使对端不响应，也不会在退出/重连时拖太久。
    // host 按值捕获，工作线程不碰 MavlinkLink 生命周期。
    m_rttWatcher->setFuture(QtConcurrent::run([host]() {
        return pingOnce(host, 200);
    }));
}

void LinkManager::onRttProbeFinished()
{
    m_rttInFlight = false;
    const int rtt = m_rttWatcher->result();
    if (rtt != m_rttMs) {
        m_rttMs = rtt;
        emit rttChanged();
    }
}

LinkManager::~LinkManager()
{
    if (m_rttWatcher)
        m_rttWatcher->waitForFinished();
    for (const LinkEntry &entry : m_links) {
        entry.link->stop();
        delete entry.link;
    }
    m_links.clear();
}

MavlinkLink *LinkManager::createLink(const QString &id)
{
    auto *link = new MavlinkLink(this);
    // objectName = 链路 id：链路 id 由 Manager 唯一分配——写进 objectName
    // 让上层按对象查 id 不需要反向依赖 Manager
    link->setObjectName(id);
    LinkEntry entry{id, link};
    m_links.append(entry);
    // UDP 白名单继承（setUdpSourceWhitelist 之后的建链也套同一信任集）
    if (id.startsWith(QStringLiteral("udp:")) && !m_udpWhitelist.isEmpty()) {
        link->setAllowedPeers(m_udpWhitelist);
    }
    // 聚合转发：报文带来源链路（Registry 做 sysid→链路绑定）
    connect(link, &MavlinkLink::messageReceived, this,
            [this, link](const mavlink_message_t &msg) {
        emit messageReceived(msg, link);
    });
    connect(link, &MavlinkLink::messageSent, this,
            [this, link](const mavlink_message_t &msg) {
        emit messageSent(msg, link);
    });
    // 状态/统计变化统一收敛到一个 NOTIFY：QML 重读聚合属性与快照
    connect(link, &MavlinkLink::linkStateChanged,
            this, &LinkManager::linkStatesChanged);
    connect(link, &MavlinkLink::peerChanged,
            this, &LinkManager::linkStatesChanged);
    connect(link, &MavlinkLink::transportChanged,
            this, &LinkManager::linkStatesChanged);
    return link;
}

void LinkManager::destroyLink(const QString &id)
{
    for (int i = 0; i < m_links.size(); ++i) {
        if (m_links.at(i).id == id) {
            MavlinkLink *link = m_links.at(i).link;
            m_links.removeAt(i);
            link->stop();
            link->deleteLater();
            emit linkStatesChanged();
            return;
        }
    }
}

bool LinkManager::ensureUdpLink(quint16 port)
{
    const QString requestedId = udpId(port);
    if (linkById(requestedId)) {
        return true;   // 幂等：已存在视为成功
    }
    MavlinkLink *link = createLink(requestedId);
    if (!link->start(port)) {
        destroyLink(requestedId);
        qWarning() << "[Links] bind failed on udp port" << port
                   << "-- telemetry on this port unavailable";
        return false;
    }
    if (port == 0) {
        // 系统分配端口：id 按实际端口重建——连续两次 ensureUdpLink(0) 的
        // 请求 id 都是 "udp:0"，不重建会互相冲突（测试实证）
        const QString actual = udpId(link->listenPort());
        if (linkById(actual)) {
            destroyLink(requestedId);
            return true;
        }
        m_links.last().id = actual;
    }
    // 新链路继承自动识别开关（探针只挂主链路——MavlinkLink 内部门禁
    // 本来就限定"主链路 UDP 未连上"才探，语义不变）
    link->setAutoConnectEnabled(m_autoConnect);
    emit linkStatesChanged();
    return true;
}

void LinkManager::removeLink(const QString &id)
{
    destroyLink(id);
}

bool LinkManager::startSerialLink(const QString &portName, int baudRate)
{
    if (portName.isEmpty() || baudRate <= 0) {
        return false;
    }
    // 同串口重开 = 先移除旧条目（换波特率场景）
    const QString id = QStringLiteral("serial:%1").arg(portName);
    destroyLink(id);

    MavlinkLink *link = createLink(id);
    if (!link->startSerial(portName, baudRate)) {
        destroyLink(id);
        return false;
    }
    // 记住波特率供 restartAll 原地重开（MavlinkLink::stop 会清掉自身记录）
    for (LinkEntry &entry : m_links) {
        if (entry.id == id) {
            entry.serialBaud = baudRate;
        }
    }
    link->setAutoConnectEnabled(m_autoConnect);
    emit linkStatesChanged();
    return true;
}

void LinkManager::restartAll()
{
    // 手动/自动重启都视为新一轮恢复周期的起点：清掉"10 次已耗尽"标记，
    // 失败后仍可重新进入自动重连（否则手动重试一次就永久停摆）。
    m_reconnectExhausted = false;
    for (const LinkEntry &entry : m_links) {
        entry.link->stop();
    }
    // 原地重开：UDP 链路回到各自端口；串口链路按记忆的波特率重开。
    // 串口重开失败也不能移除条目——那是用户配置的链路，静默消失会让
    // "点击重启"变成"断开连接"；保留卡片（Disconnected）由用户显式重连。
    QList<LinkEntry> reopened;
    for (const LinkEntry &entry : m_links) {
        bool ok = false;
        if (entry.id.startsWith(QStringLiteral("udp:"))) {
            const quint16 port = entry.id.mid(4).toUShort();
            ok = entry.link->start(port);
        } else if (entry.id.startsWith(QStringLiteral("serial:"))) {
            const QString portName = entry.id.mid(7);
            if (entry.serialBaud > 0) {
                ok = entry.link->startSerial(portName, entry.serialBaud);
            }
            if (!ok) {
                qWarning() << "[Links] serial restart failed (kept disconnected):"
                           << entry.id << "-- reconnect explicitly in settings";
            }
            reopened.append(entry);   // 串口条目永不因重启失败而删除
            continue;
        }
        if (ok) {
            reopened.append(entry);
        } else {
            qWarning() << "[Links] restart failed:" << entry.id
                       << "-- link removed";
            entry.link->deleteLater();
        }
    }
    m_links = reopened;
    emit linkStatesChanged();
}

// UX-ER-05：Lost（3）时进入透明重连；Connected（2）时收口并显示 3s 恢复提示。
// 只在 Lost 触发，Bound（1）不触发——正常监听不是故障。
void LinkManager::updateReconnectState()
{
    if (m_inReconnectUpdate)
        return;
    m_inReconnectUpdate = true;
    const int s = linkState();
    if (s == 2) {
        if (m_reconnectAttempt > 0 || m_reconnectTimer.isActive()
                || m_reconnectExhausted) {
            m_reconnectAttempt = 0;
            m_reconnectCountdown = 0;
            m_reconnectTimer.stop();
            m_reconnectExhausted = false;   // 恢复成功：允许下一轮从零计数
            m_reconnectRecovered = true;
            m_recoveredTimer.start();
            emit linkStatesChanged();
        }
    } else if (s == 3 && m_reconnectAttempt == 0 && !m_reconnectExhausted) {
        m_reconnectAttempt = 1;
        m_reconnectCountdown = 3;
        m_reconnectTimer.start();
        emit linkStatesChanged();
    }
    m_inReconnectUpdate = false;
}

void LinkManager::onReconnectTick()
{
    if (linkState() == 2) {
        updateReconnectState();
        return;
    }
    if (m_reconnectAttempt >= 10) {
        // 标记耗尽后再发通知：updateReconnectState 不能把本轮重新武装，
        // 否则"最多 10 次"会退化成无限重连（2026-12-09 功能审查）。
        m_reconnectTimer.stop();
        m_reconnectAttempt = 0;
        m_reconnectCountdown = 0;
        m_reconnectExhausted = true;
        emit linkStatesChanged();
        return;
    }
    if (m_reconnectCountdown > 0) {
        --m_reconnectCountdown;
        if (m_reconnectCountdown > 0) {
            emit linkStatesChanged();
            return;
        }
    }
    restartAll();
    ++m_reconnectAttempt;
    m_reconnectCountdown = 3;
    emit linkStatesChanged();
}

QVariantList LinkManager::setUdpSourceWhitelist(const QStringList &addrs)
{
    // 归一去重（保持输入顺序）：MavlinkLink 侧还会忽略无效项，但无效项
    // 不应进入持久化与回显——这里先按 QHostAddress 过滤
    QStringList normalized;
    for (const QString &text : addrs) {
        const QHostAddress addr(text.trimmed());
        if (addr.isNull() || normalized.contains(addr.toString())) {
            continue;
        }
        normalized.append(addr.toString());
    }
    m_udpWhitelist = normalized;
    for (const LinkEntry &entry : m_links) {
        if (entry.id.startsWith(QStringLiteral("udp:"))) {
            entry.link->setAllowedPeers(m_udpWhitelist);
        }
    }
    QVariantList out;
    out.reserve(normalized.size());
    for (const QString &addr : normalized) {
        out.append(addr);
    }
    return out;
}

int LinkManager::linkState() const
{
    // 聚合刻度（QML 消费：2=已连接 3=丢失，与单链路枚举同值）：
    //   任一 Connected → Connected（有活的就报已连接）
    //   否则任一 Bound → Bound（监听中尚无心跳——有"活链路"就不报丢失）
    //   否则任一 Lost → Lost（曾连上的链路全丢 → 丢失告警）
    //   其余 → Disconnected
    bool anyBound = false;
    bool anyLost = false;
    for (const LinkEntry &entry : m_links) {
        const int s = static_cast<int>(entry.link->linkState());
        if (s == 2) {
            return 2;
        }
        if (s == 1) {
            anyBound = true;
        }
        if (s == 3) {
            anyLost = true;
        }
    }
    return anyBound ? 1 : (anyLost ? 3 : 0);
}

bool LinkManager::serialAvailable() const
{
    // 只回答编译形态能力，与当前是否已建链路无关：原实现在 m_links 为空时
    // 返回 false，UDP bind 失败销毁链路后会把设置页串口入口永久隐藏
    //（恰是最需要串口的场景，2026-12-02 审查 S-13）
#ifdef HAVE_SERIALPORT
    return true;
#else
    return false;
#endif
}

bool LinkManager::autoConnectEnabled() const
{
    return m_autoConnect;
}

void LinkManager::setAutoConnectEnabled(bool on)
{
    if (m_autoConnect == on) {
        return;
    }
    m_autoConnect = on;
    // 探针挂主链路（第一条）：MavlinkLink 内部门禁本就限定本链路
    // "UDP 未连上"才探——语义与单链路时代一致
    for (const LinkEntry &entry : m_links) {
        entry.link->setAutoConnectEnabled(on);
        break;   // 只主链路
    }
    emit autoConnectEnabledChanged();
}

QVariantList LinkManager::linksSnapshot() const
{
    QVariantList list;
    for (int i = 0; i < m_links.size(); ++i) {
        const LinkEntry &entry = m_links.at(i);
        const MavlinkLink *link = entry.link;
        QVariantMap m;
        m.insert(QStringLiteral("id"), entry.id);
        m.insert(QStringLiteral("transport"),
                 link->transport() == MavlinkLink::Serial
                     ? QStringLiteral("serial") : QStringLiteral("udp"));
        m.insert(QStringLiteral("state"), static_cast<int>(link->linkState()));
        m.insert(QStringLiteral("primary"), i == 0);
        m.insert(QStringLiteral("peerText"), link->peerText());
        m.insert(QStringLiteral("packetsReceived"),
                 QVariant::fromValue(link->packetsReceived()));
        m.insert(QStringLiteral("packetsDropped"),
                 QVariant::fromValue(link->packetsDropped()));
        m.insert(QStringLiteral("packetsRejected"),
                 QVariant::fromValue(link->packetsRejected()));
        m.insert(QStringLiteral("lastMessageId"),
                 QVariant::fromValue(link->lastMessageId()));
        list.append(m);
    }
    return list;
}

MavlinkLink *LinkManager::primaryLink() const
{
    return m_links.isEmpty() ? nullptr : m_links.first().link;
}

QVariantList LinkManager::availableSerialPorts() const
{
    // 串口枚举不依赖链路对象：UDP 建链失败/纯串口首配时也必须能列出端口。
    // 旧实现经 primaryLink() 转发，无链路即回空表；"多链路串口枚举待后续"
    // 的注释在恒单机化（2026-11-12）后也已失效。
    return MavlinkLink::enumerateSerialPorts();
}

MavlinkLink *LinkManager::linkById(const QString &id) const
{
    for (const LinkEntry &entry : m_links) {
        if (entry.id == id) {
            return entry.link;
        }
    }
    return nullptr;
}
