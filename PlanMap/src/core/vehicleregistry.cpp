#include "vehicleregistry.h"

#include "vehiclestate.h"

#include <QDebug>

VehicleRegistry::VehicleRegistry(QObject *parent)
    : QObject(parent)
{
}

void VehicleRegistry::setRemovalTimeoutMs(int timeoutMs)
{
    m_removalTimeoutMs = qMax(1, timeoutMs);
}

QObject *VehicleRegistry::currentObject() const
{
    return m_vehicle;
}

void VehicleRegistry::expireStaleData()
{
    if (!m_vehicle) {
        return;
    }
    m_vehicle->expireStaleData();

    // 心跳静默超过宽限期视为永久断开：回收 VehicleState。
    // 与 staleTimeoutMs 的分工：stale（3s）只让数据失效、UI 显示 "—"，
    // 对象保留 —— 换电池/重启飞控后同一 sysid 重连时状态无缝续上；
    // 静默超宽限期（默认 30s）才认定断开，释放槽位给下一架飞机。
    const qint64 silence = m_vehicle->heartbeatSilenceMs();
    if (silence >= 0 && silence > m_removalTimeoutMs) {
        removeVehicle();
    }
}

void VehicleRegistry::removeVehicle()
{
    VehicleState *state = m_vehicle;
    if (!state) {
        return;
    }
    // 顺序（沿用既有排查结论，契约不变）：
    // 1) 先清 current 并发 currentChanged——接收方（控制类中止进行中操作）
    //    从此刻起经 current() 拿不到将删对象（悬垂窗口关闭）；
    // 2) vehicleRemoved 在 delete 之前发出——接收方仍可安全访问对象做收尾；
    // 3) delete 收尾（parent 是 registry，QObject 自动从 children 摘除）。
    m_vehicle = nullptr;
    emit currentChanged();
    emit vehicleRemoved(state->sysid());
    delete state;
}

void VehicleRegistry::handleMessage(const mavlink_message_t &msg)
{
    // sysid 255 是地面站自身，不是飞机。
    if (msg.sysid == 255) {
        return;
    }

    if (!m_vehicle) {
        // 未绑定时只用心跳确认身份：先到的零散遥测（可能来自同网段的
        // 其他设备）不能把当前飞机定错。
        if (msg.msgid != MAVLINK_MSG_ID_HEARTBEAT) {
            return;
        }
        m_vehicle = new VehicleState(msg.sysid, this);
        m_vehicle->handleMessage(msg);
        qInfo() << "[Registry] current vehicle -> sysid" << m_vehicle->sysid();
        emit currentChanged();
        return;
    }

    // 单机形态：已绑定一架飞机时，其他 sysid 的数据包一律忽略，
    // 不创建第二份 VehicleState（避免状态在后台累积）。
    if (msg.sysid != m_vehicle->sysid()) {
        return;
    }

    m_vehicle->handleMessage(msg);
}
