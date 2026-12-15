#include "vehicleregistry.h"

#include "../link/mavlinklink.h"
#include "vehiclestate.h"

#include <QDateTime>
#include <QDebug>

namespace {

// 当前机只认"飞控心跳"：伴飞端/机载计算机/地面站也会发心跳，若按先到
// 先得抢占 current，界面会指向一个空状态机且因其心跳不停永不回收
//（2026-12-02 审查 S-07）。
bool heartbeatLooksLikeAutopilot(const mavlink_message_t &msg)
{
    if (msg.msgid != MAVLINK_MSG_ID_HEARTBEAT) {
        return false;
    }
    const uint8_t type = mavlink_msg_heartbeat_get_type(&msg);
    const uint8_t autopilot = mavlink_msg_heartbeat_get_autopilot(&msg);
    if (autopilot == MAV_AUTOPILOT_INVALID) {
        return false;
    }
    return type != MAV_TYPE_GCS && type != MAV_TYPE_ONBOARD_CONTROLLER;
}

} // namespace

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

VehicleState *VehicleRegistry::vehicle(quint8 sysid) const
{
    return m_vehicles.value(sysid, nullptr);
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
    // 非心跳回退阈值：取心跳宽限期的 2 倍。一个首包非心跳、但很快会发
    // 心跳的飞控在单倍宽限期内通常已发出心跳；2 倍给慢启动组件留足
    // 余地，又能保证最终回收，杜绝无界积累。
    const qint64 noHeartbeatTimeoutMs = 2LL * m_removalTimeoutMs;
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    QList<quint8> silent;
    for (auto it = m_vehicles.constBegin(); it != m_vehicles.constEnd(); ++it) {
        const qint64 silence = it.value()->heartbeatSilenceMs();
        bool stale = false;
        if (silence >= 0) {
            stale = (silence > m_removalTimeoutMs);
        } else {
            // 从未收到心跳：靠注册年龄判定（收到首帧心跳后此分支不再命中）
            const qint64 registeredAt = m_registeredAtMs.value(it.key(), 0);
            if (registeredAt > 0
                    && now - registeredAt > noHeartbeatTimeoutMs) {
                stale = true;
            }
        }
        if (stale) {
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
    m_registeredAtMs.remove(sysid);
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
    // 单参形态（测试/兼容）：无来源链路，上行不更新，注册沿请求走默认链路
    handleMessage(msg, nullptr);
}

void VehicleRegistry::handleReplayMessage(const mavlink_message_t &msg)
{
    if (!accepts(msg.sysid)) {
        return;
    }

    VehicleState *state = vehicle(msg.sysid);
    if (!state) {
        state = new VehicleState(msg.sysid, this);
        m_vehicles.insert(msg.sysid, state);
        emit vehicleAdded(state);
        emit vehiclesChanged();
    }

    // 回放路径：只驱动解算与状态，不更新单上行、不索取 AUTOPILOT_VERSION
    //（避免回放时经实时链路向飞控发指令）。
    state->handleMessage(msg);

    if (!m_current && heartbeatLooksLikeAutopilot(msg)) {
        m_current = state;
        qInfo() << "[Registry] current vehicle (replay) -> sysid" << state->sysid();
        emit currentChanged();
    }
}

void VehicleRegistry::reset()
{
    // 回放跳转/首播前调用：raw 流无增量快照，必须从零重建状态。
    const bool hadCurrent = (m_current != nullptr);
    m_current = nullptr;
    qDeleteAll(m_vehicles);
    m_vehicles.clear();
    if (hadCurrent) {
        emit currentChanged();
    }
    emit vehiclesChanged();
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
        m_registeredAtMs.insert(msg.sysid,
                                QDateTime::currentMSecsSinceEpoch());
        newlyRegistered = true;
        emit vehicleAdded(state);
        emit vehiclesChanged();
    }

    // 单上行刷新（恒单机化）：优先记来源链路；单参形态保留既有上行不
    // 覆盖。刷新统一走 setUplink（含链路销毁守卫）
    MavlinkLink *requestVia = from;
    if (from) {
        setUplink(from);
    } else if (!m_uplink && m_link) {
        setUplink(m_link);
    }

    // 注册沿索取 AUTOPILOT_VERSION（仅新注册一次）：该消息飞控不自发，
    // 须显式请求。目标优先用心跳来源的 compid；若首包来自云台/相机等
    // 非飞控组件，退回标准 AUTOPILOT1，否则请求发给错误组件、固件信息
    // 永远为空（与 updateIdentity 的 compid 漂移同族，2026-12-09 审查）。
    if (newlyRegistered) {
        requestVia = from ? from : (m_uplink ? m_uplink : m_link);
        const quint8 targetCompid = (msg.msgid == MAVLINK_MSG_ID_HEARTBEAT)
            ? msg.compid : static_cast<quint8>(MAV_COMP_ID_AUTOPILOT1);
        requestAutopilotVersion(requestVia, msg.sysid, targetCompid);
    }

    state->handleMessage(msg);

    if (!m_current && heartbeatLooksLikeAutopilot(msg)) {
        m_current = state;
        qInfo() << "[Registry] current vehicle -> sysid" << state->sysid();
        emit currentChanged();
    }
}

MavlinkLink *VehicleRegistry::linkForSysid(quint8 sysid) const
{
    // 保留目标机校验：只有当前机的 sysid 才返回单上行（恒单机化——
    // 签名不变，控制类零改动）
    if (!m_uplink || !m_current || sysid != m_current->sysid()) {
        return nullptr;
    }
    return m_uplink;
}

// 单上行刷新 + 链路生命周期守卫（2026-10-27 评审高危修复的延续）。
// LinkManager 销毁链路（restartAll 回滚 / ~LinkManager）后，m_uplink 若
// 仍指向它，宽限窗口内 linkForSysid()/sendToSysid() 会解引用已释放对象
//（UAF）。自连 destroyed：信号发出时对象已不可再解引用，只能按值匹配
// 清空；清空后该机下一帧报文经 handleMessage 自然刷新到新链路，QML 门禁
// 降级为"目标机链路未连接"（真实状态优先）。连接随链路析构自动断开。
void VehicleRegistry::setUplink(MavlinkLink *link)
{
    if (m_uplink == link) {
        return;   // 幂等：同上行不重设不重连
    }
    m_uplink = link;
    if (!m_linkLifeGuarded.contains(link)) {
        m_linkLifeGuarded.insert(link);
        connect(link, &QObject::destroyed, this, [this, link]() {
            m_linkLifeGuarded.remove(link);
            if (m_uplink == link) {
                m_uplink = nullptr;
            }
        });
    }
}

bool VehicleRegistry::sendToSysid(quint8 sysid, const mavlink_message_t &msg)
{
    MavlinkLink *link = linkForSysid(sysid);
    if (!link) {
        return false;   // 目标机非当前机/无上行：调用方给出明确失败文案
    }
    return link->sendMessage(msg);
}
