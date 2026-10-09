#pragma once

#include "../link/mavlinkchannel.h"

#include <QHash>
#include <QList>
#include <QObject>

class VehicleState;

class VehicleRegistry : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QObject *current READ currentObject NOTIFY currentChanged)
    Q_PROPERTY(int vehicleCount READ vehicleCount NOTIFY vehiclesChanged)

public:
    explicit VehicleRegistry(QObject *parent = nullptr);
    explicit VehicleRegistry(const QList<quint8> &allowedSysIds,
                             QObject *parent = nullptr);

    void handleMessage(const mavlink_message_t &msg);
    void expireStaleData();

    // 断开车辆的移除宽限期（心跳静默超过它 → 回收 VehicleState）。
    // 默认 30000ms：远大于 staleTimeoutMs（3s，仅标数据失效），
    // 避免把"换电池/重启飞控"的短暂静默当成永久断开。
    void setRemovalTimeoutMs(int timeoutMs);

    VehicleState *current() const { return m_current; }
    QObject *currentObject() const;
    int vehicleCount() const { return m_vehicles.size(); }
    VehicleState *vehicle(quint8 sysid) const;
    VehicleState *vehicleForSysid(quint8 sysid) const { return vehicle(sysid); }

signals:
    void vehicleAdded(VehicleState *vehicle);
    void vehicleRemoved(quint8 sysid);
    void vehiclesChanged();
    void currentChanged();

private:
    bool accepts(quint8 sysid) const;
    void removeSilentVehicles();
    void removeVehicle(quint8 sysid);

    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    VehicleState *m_current = nullptr;
    int m_removalTimeoutMs = 30000;
};
