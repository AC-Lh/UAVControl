#pragma once

#include "../link/mavlinkchannel.h"

#include <QObject>

class VehicleState;

// 单机地面站的飞机状态槽位。
//
// 只维护一架飞机：首个通过链路过滤的 sysid 绑定为当前飞机，绑定期间
// 其他 sysid 的数据包一律忽略（单机站不应在后台悄悄换成另一架飞机）。
// 当前飞机心跳静默超过移除宽限期后回收，槽位释放，下一架接入的飞控
// 重新绑定——换电池/重启飞控后同一 sysid 重连仍走这条路径，状态无缝续上。
class VehicleRegistry : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QObject *current READ currentObject NOTIFY currentChanged)

public:
    explicit VehicleRegistry(QObject *parent = nullptr);

    void handleMessage(const mavlink_message_t &msg);
    void expireStaleData();

    // 断开飞机的移除宽限期（心跳静默超过它 → 回收 VehicleState）。
    // 默认 30000ms：远大于 staleTimeoutMs（3s，仅标数据失效），
    // 避免把"换电池/重启飞控"的短暂静默当成永久断开。
    void setRemovalTimeoutMs(int timeoutMs);

    VehicleState *current() const { return m_vehicle; }
    QObject *currentObject() const;

signals:
    // 在删除 VehicleState 之前发出：接收方仍可安全访问对象做收尾。
    void vehicleRemoved(quint8 sysid);
    void currentChanged();

private:
    void removeVehicle();

    VehicleState *m_vehicle = nullptr;
    int m_removalTimeoutMs = 30000;
};
