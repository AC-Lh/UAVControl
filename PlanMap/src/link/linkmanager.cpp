#include "linkmanager.h"

#include "mavlinklink.h"

#include <QDebug>

LinkManager::LinkManager(QObject *parent)
    : QObject(parent)
{
}

LinkManager::~LinkManager()
{
    for (const LinkEntry &entry : m_links) {
        entry.link->stop();
        delete entry.link;
    }
    m_links.clear();
}

void LinkManager::setupUdpLinks(const QList<quint16> &ports)
{
    for (const quint16 port : ports) {
        if (!addUdpLink(port)) {
            qWarning() << "[Links] bind failed on udp port" << port
                       << "-- telemetry on this port unavailable";
        }
    }
}

MavlinkLink *LinkManager::createLink(const QString &id)
{
    auto *link = new MavlinkLink(this);
    // objectName = 链路 id：VehicleRegistry::linkIdForSysid 经 objectName()
    // 回报"当前机绑定链路 id"（Registry 只持链路指针，id 由 Manager 唯一
    // 分配——写进 objectName 让绑定查询不需要 Registry 反向依赖 Manager）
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

bool LinkManager::addUdpLink(quint16 port)
{
    const QString requestedId = udpId(port);
    if (linkById(requestedId)) {
        qWarning() << "[Links] link already exists:" << requestedId;
        return true;   // 幂等：重复添加视为成功
    }
    MavlinkLink *link = createLink(requestedId);
    if (!link->start(port)) {
        destroyLink(requestedId);
        return false;
    }
    if (port == 0) {
        // 系统分配端口：id 按实际端口重建——连续两次 addUdpLink(0) 的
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
    return m_links.isEmpty() ? false : m_links.first().link->serialAvailable();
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
    // 串口枚举走主链路（MavlinkLink::availableSerialPorts）；多链路串口
    // 枚举待后续。无链路时返回空表
    MavlinkLink *primary = primaryLink();
    return primary ? primary->availableSerialPorts() : QVariantList();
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
