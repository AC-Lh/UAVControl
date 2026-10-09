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
