#include "vehicleregistry.h"

#include "../link/mavlinklink.h"
#include "vehiclestate.h"

#include <QDebug>
#include <QMap>

VehicleRegistry::VehicleRegistry(QObject *parent)
    : QObject(parent)
{
}

VehicleRegistry::VehicleRegistry(const QList<quint8> &allowedSysIds,
                                 QObject *parent)
    : QObject(parent)
    , m_allowedSysIds(allowedSysIds)
{
}

void VehicleRegistry::setLink(MavlinkLink *link)
{
    m_link = link;
}

void VehicleRegistry::setRemovalTimeoutMs(int timeoutMs)
{
    m_removalTimeoutMs = qMax(1, timeoutMs);
}

QObject *VehicleRegistry::currentObject() const
{
    return m_current;
}

bool VehicleRegistry::setCurrentSysid(int sysid)
{
    if (sysid < 0 || sysid > 255) {
        return false;
    }
    VehicleState *state = vehicle(static_cast<quint8>(sysid));
    if (!state || state == m_current) {
        return state != nullptr;
    }
    m_current = state;
    qInfo() << "[Registry] current vehicle -> sysid" << state->sysid() << "(fleet panel)";
    emit currentChanged();
    return true;
}

QVariantList VehicleRegistry::fleetSnapshot() const
{
    // QMap 手动重建（Qt 5.12 无 QHash 构造器）：按 key 升序遍历，
    // 面板行序稳定（sysid 从小到大），不受 QHash 迭代序扰动
    QMap<quint8, VehicleState *> ordered;
    for (auto it = m_vehicles.constBegin(); it != m_vehicles.constEnd(); ++it)
        ordered.insert(it.key(), it.value());
    QVariantList list;
    for (auto it = ordered.constBegin(); it != ordered.constEnd(); ++it) {
        VehicleState *state = it.value();
        list.append(QVariantMap{
            { "sysid", state->sysid() },
            { "flightMode", state->flightMode() },
            { "armed", state->armed() },
            { "heartbeatValid", state->heartbeatValid() }
        });
    }
    return list;
}

VehicleState *VehicleRegistry::vehicle(quint8 sysid) const
{
    return m_vehicles.value(sysid, nullptr);
}

QObject *VehicleRegistry::qmlVehicle(int sysid) const
{
    if (sysid < 0 || sysid > 255) return nullptr;
    return vehicle(static_cast<quint8>(sysid));
}

// 当前机绑定链路 id（2026-11-11 链路页"多链路总览"卡）：经链路指针的
// objectName() 回报 id（LinkManager::createLink 写入）。无绑定返回空串；
// 链路销毁摘绑定后同样空串（destroyed 清理路径覆盖，宽限窗口内 UI 显示
// "未绑定"，下一帧报文自然重绑刷新）。
QString VehicleRegistry::linkIdForSysid(int sysid) const
{
    if (sysid < 0 || sysid > 255) return QString();
    MavlinkLink *link = m_vehicleLinks.value(static_cast<quint8>(sysid));
    return link ? link->objectName() : QString();
}

void VehicleRegistry::expireStaleData()
{
    for (VehicleState *state : m_vehicles) {
        state->expireStaleData();
    }
    removeSilentVehicles();
}

// 心跳静默超过宽限期的车辆视为永久断开：回收 VehicleState。
// 与 staleTimeoutMs 的分工：stale（3s）只让数据失效、UI 显示 "—"，
// 对象保留 —— 换电池/重启飞控后同一 sysid 重连时状态无缝续上；
// 静默超宽限期（默认 30s）才认定断开，回收对象防止 7×24 运行的
// 地面站对每个接入过的 sysid 无界积累。
void VehicleRegistry::removeSilentVehicles()
{
    QList<quint8> silent;
    for (auto it = m_vehicles.constBegin(); it != m_vehicles.constEnd(); ++it) {
        const qint64 silence = it.value()->heartbeatSilenceMs();
        if (silence >= 0 && silence > m_removalTimeoutMs) {
            silent.append(it.key());
        }
    }
    // 先收集再移除：避免在遍历容器时删除元素
    for (const quint8 sysid : silent) {
        removeVehicle(sysid);
    }
}

void VehicleRegistry::removeVehicle(quint8 sysid)
{
    VehicleState *state = m_vehicles.value(sysid, nullptr);
    if (!state) {
        return;
    }
    // 顺序（排查轮 D3，兼顾既有契约"信号发出时对象仍可查"）：
    // 1) 先清 current 并发 currentChanged——接收方（控制类中止进行中操作）
    //    从此刻起经 current() 拿不到将删对象（悬垂窗口关闭）；
    // 2) vehicleRemoved 在移除哈希与 delete 之前发出——接收方仍可安全
    //    访问 state 做收尾，且仍能通过 vehicle(sysid) 查到（既有测试契约）；
    // 3) 移除哈希、delete、vehiclesChanged 收尾。
    const bool wasCurrent = (state == m_current);
    if (wasCurrent) {
        m_current = nullptr;
        emit currentChanged();
    }
    emit vehicleRemoved(sysid);
    m_vehicles.remove(sysid);
    m_vehicleLinks.remove(sysid);   // 路由绑定随车回收（路线 B）
    delete state;   // parent 是 registry，QObject 自动从 children 摘除
    emit vehiclesChanged();
}

bool VehicleRegistry::accepts(quint8 sysid) const
{
    if (sysid == 255) {
        return false;
    }
    return m_allowedSysIds.isEmpty() || m_allowedSysIds.contains(sysid);
}

void VehicleRegistry::requestAutopilotVersion(MavlinkLink *via, quint8 sysid,
                                              quint8 compid)
{
    if (!via) {
        return;   // 测试探针/未注入链路：静默跳过
    }
    // 发送方 255/190 与控制类同约定；COMMAND_LONG 只用 param1（1=请求
    // AUTOPILOT_VERSION），其余保留参数补 0。
    mavlink_message_t message{};
    mavlink_msg_command_long_pack(
        255, 190, &message, sysid, compid,
        MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES,
        0 /*confirmation*/,
        1.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f);
    if (!via->sendMessage(message)) {
        qWarning() << "[Registry] autopilot version request send failed for sysid"
                   << sysid;
    }
}

void VehicleRegistry::handleMessage(const mavlink_message_t &msg)
{
    // 单参形态（测试/兼容）：无来源链路，绑定不更新，注册沿请求走默认链路
    handleMessage(msg, nullptr);
}

void VehicleRegistry::handleMessage(const mavlink_message_t &msg,
                                    MavlinkLink *from)
{
    if (!accepts(msg.sysid)) {
        return;
    }

    VehicleState *state = vehicle(msg.sysid);
    bool newlyRegistered = false;
    if (!state) {
        state = new VehicleState(msg.sysid, this);
        m_vehicles.insert(msg.sysid, state);
        newlyRegistered = true;
        emit vehicleAdded(state);
        emit vehiclesChanged();
    }

    // 路由绑定（路线 B）：优先记来源链路；单参形态保留既有绑定不覆盖。
    // 绑定建立统一走 ensureLinkBinding（含链路销毁守卫）
    MavlinkLink *requestVia = from;
    if (from) {
        ensureLinkBinding(msg.sysid, from);
    } else if (!m_vehicleLinks.contains(msg.sysid) && m_link) {
        ensureLinkBinding(msg.sysid, m_link);
    }

    // 注册沿索取 AUTOPILOT_VERSION（仅新注册一次）：该消息飞控不自发，
    // 须显式请求。目标用首个包的 sysid/compid（心跳通常来自飞控主组件），
    // 与消息本身来源精确对上；发送链路 = 来源链路，缺省回退默认链路
    if (newlyRegistered) {
        requestVia = from ? from : m_vehicleLinks.value(msg.sysid, m_link);
        requestAutopilotVersion(requestVia, msg.sysid, msg.compid);
    }

    state->handleMessage(msg);

    if (!m_current && msg.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
        m_current = state;
        qInfo() << "[Registry] current vehicle -> sysid" << state->sysid();
        emit currentChanged();
    }
}

MavlinkLink *VehicleRegistry::linkForSysid(quint8 sysid) const
{
    return m_vehicleLinks.value(sysid, nullptr);
}

// 路由绑定 + 链路生命周期守卫（2026-10-27 评审高危修复）。
// LinkManager 销毁链路（设置页删除 / restartAll 回滚 / ~LinkManager）
// 后，m_vehicleLinks 里指向它的绑定若不摘除，宽限窗口内
// linkForSysid()/sendToSysid() 会解引用已释放对象（UAF）。
// 自连 destroyed：信号发出时对象已不可再解引用，只能按值匹配移除；
// 摘除后该机下一帧报文经 handleMessage 自然重建到新链路，QML 门禁
// 降级为"目标机链路未连接"（真实状态优先）。连接随链路析构自动断开。
void VehicleRegistry::ensureLinkBinding(quint8 sysid, MavlinkLink *link)
{
    if (m_vehicleLinks.value(sysid) == link) {
        return;   // 幂等：同绑定不重插不重连
    }
    m_vehicleLinks.insert(sysid, link);
    if (!m_linkLifeGuarded.contains(link)) {
        m_linkLifeGuarded.insert(link);
        connect(link, &QObject::destroyed, this, [this, link]() {
            m_linkLifeGuarded.remove(link);
            for (auto it = m_vehicleLinks.begin(); it != m_vehicleLinks.end();) {
                if (it.value() == link) {
                    it = m_vehicleLinks.erase(it);
                } else {
                    ++it;
                }
            }
        });
    }
}

bool VehicleRegistry::sendToSysid(quint8 sysid, const mavlink_message_t &msg)
{
    MavlinkLink *link = m_vehicleLinks.value(sysid, nullptr);
    if (!link) {
        return false;   // 目标机未注册/无绑定链路：调用方给出明确失败文案
    }
    return link->sendMessage(msg);
}
