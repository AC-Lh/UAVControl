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

    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    VehicleState *m_current = nullptr;
};
