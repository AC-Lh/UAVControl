#pragma once

#include "mavlinkchannel.h"

#include <QList>
#include <QObject>
#include <QString>
#include <QVariantList>

class MavlinkLink;

// 链路管理器（2026-11-12 恒单机化：原多端口动态增删收敛为单 UDP 常驻 +
// 串口并存）。持有 MavlinkLink（UDP 固定口 + 可选串口），聚合状态与统计
// 对 QML 暴露；遥测报文带来源链路转发（VehicleRegistry 刷新单上行），
// 指令上行经 VehicleRegistry::sendToSysid 路由。
// 链路层保持"不知道 sysid 语义"——Manager 只做通道编排，不解析内容。
//
// 聚合状态刻度与 MavlinkLink::LinkState 同值：
//   任一 Connected → Connected（3）；否则任一 Bound → Bound（1）；
//   否则任一 Lost → Lost（3 之外的告警态，数值 2 保留给 Lost？——
//   不对齐枚举：聚合只保证 Connected/Bound/Disconnected 与单链路同义，
//   Lost 聚合规则见 linkState() 实现；QML 消费面只判 2（Connected）与 3（Lost）。
class LinkManager : public QObject
{
    Q_OBJECT
    // 聚合链路状态（见 linkState() 实现；QML 消费 2=已连接 3=丢失）
    Q_PROPERTY(int linkState READ linkState NOTIFY linkStatesChanged)
    // 编译形态是否含串口支持（透传 MavlinkLink）
    Q_PROPERTY(bool serialAvailable READ serialAvailable CONSTANT)
    // 串口自动识别开关（转发给主链路的探针）
    Q_PROPERTY(bool autoConnectEnabled READ autoConnectEnabled
               WRITE setAutoConnectEnabled NOTIFY autoConnectEnabledChanged)

public:
    explicit LinkManager(QObject *parent = nullptr);
    ~LinkManager() override;

    // 确保 UDP 链路在指定端口上（幂等：已存在视为成功）；bind 失败告警
    // 并返回 false。恒单机化后 UDP 链路启动建好常驻，此接口供装配与
    // 重启用
    bool ensureUdpLink(quint16 port);

    // 设置页串口断开（Q_INVOKABLE）：仅串口链路会被显式移除，UDP 主链路
    // 常驻不可移除（QML 侧断开按钮已按 primary 隐藏）
    Q_INVOKABLE void removeLink(const QString &id);
    // 串口链路：独立一条（不替换 UDP 链路，QGC 式并存）；已存在同端口
    // 串口链路则先移除。id = "serial:COM5"
    Q_INVOKABLE bool startSerialLink(const QString &portName, int baudRate);
    // 顶栏一键重启：全部链路原地重开
    Q_INVOKABLE void restartAll();

    // UDP 来源白名单（2026-10-27 评审【中】项，MavlinkLink::setAllowedPeers
    // 的聚合入口）：对当前全部 UDP 链路即时生效，此后新建的 UDP 链路
    //（设置页加端口）自动继承。无效地址项被忽略；返回实际生效的地址
    // 串（QML 据此回显与提示，并持久化"有效集"而非原始输入）。
    Q_INVOKABLE QVariantList setUdpSourceWhitelist(const QStringList &addrs);

    int linkState() const;
    bool serialAvailable() const;
    bool autoConnectEnabled() const;
    void setAutoConnectEnabled(bool on);

    // 链路快照（设置页链路卡数据源）：
    // [{id, transport, state, primary, peerText, packetsReceived,
    //   packetsDropped, packetsRejected, lastMessageId}]
    Q_INVOKABLE QVariantList linksSnapshot() const;

    // 主链路（第一条）：探针/PEER 挂载点（C++ 侧用）
    MavlinkLink *primaryLink() const;
    MavlinkLink *linkById(const QString &id) const;
    // 串口枚举（Q_INVOKABLE 转发主链路）：QML 不可直接拿 MavlinkLink*
    //（自定义类型未注册，Unknown method return type），在 Manager 层包一层
    Q_INVOKABLE QVariantList availableSerialPorts() const;
    // 快照出裸链路指针列表（内部存储为 {id, link} 条目，不能直接返回）
    QList<MavlinkLink *> links() const
    {
        QList<MavlinkLink *> out;
        out.reserve(m_links.size());
        for (const LinkEntry &entry : m_links) {
            out.append(entry.link);
        }
        return out;
    }

signals:
    // 聚合报文流：VehicleRegistry 与各控制类 ACK 接收的统一入口
    void messageReceived(const mavlink_message_t &msg, MavlinkLink *from);
    // 任何链路状态/统计变化（QML 重读聚合属性与快照）
    void linkStatesChanged();
    void autoConnectEnabledChanged();

private:
    // 创建裸链路并接线（聚合信号转发）；不 start
    MavlinkLink *createLink(const QString &id);
    void destroyLink(const QString &id);
    QString udpId(quint16 port) const { return QStringLiteral("udp:%1").arg(port); }

    struct LinkEntry {
        QString id;
        MavlinkLink *link = nullptr;
        // 串口链路重开记忆（0 = 未知）：一键重启/MavlinkLink 内部 stop 都会
        // 清掉端口名与波特率，编排层必须自己记住，否则"重启链路"会把串口
        // 连接永久丢掉（用户只能去设置页重连或重启程序）。
        int serialBaud = 0;
    };
    QList<LinkEntry> m_links;
    bool m_autoConnect = false;
    // UDP 来源白名单原值（createLink 时套用到新链路；串口链路不适用）
    QStringList m_udpWhitelist;
};
