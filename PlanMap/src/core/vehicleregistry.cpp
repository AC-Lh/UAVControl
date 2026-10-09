#include "vehicleregistry.h"

#include "vehiclestate.h"

#include <QDebug>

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
    // 信号在移除哈希与 delete 之前发出：接收方（UI/控制器）需要在
    // 对象仍可访问时断开引用、保存必要状态
    emit vehicleRemoved(sysid);
    m_vehicles.remove(sysid);
    const bool wasCurrent = (state == m_current);
    if (wasCurrent) {
        m_current = nullptr;
    }
    delete state;   // parent 是 registry，QObject 自动从 children 摘除
    if (wasCurrent) {
        emit currentChanged();
    }
    emit vehiclesChanged();
}

bool VehicleRegistry::accepts(quint8 sysid) const
{
    if (sysid == 255) {
        return false;
    }
    return m_allowedSysIds.isEmpty() || m_allowedSysIds.contains(sysid);
}

void VehicleRegistry::handleMessage(const mavlink_message_t &msg)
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

    state->handleMessage(msg);

    if (!m_current && msg.msgid == MAVLINK_MSG_ID_HEARTBEAT) {
        m_current = state;
        qInfo() << "[Registry] current vehicle -> sysid" << state->sysid();
        emit currentChanged();
    }
}
