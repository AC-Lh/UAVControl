#pragma once

#include "../link/mavlinkchannel.h"

#include <QHash>
#include <QList>
#include <QObject>

class MavlinkLink;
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

    // 注入链路（可选）：设置后，新车辆注册沿自动发 AUTOPILOT_VERSION
    // 索取命令（MAV_CMD_REQUEST_AUTOPILOT_CAPABILITIES）。测试探针不注入
    // 时安全空转。
    void setLink(MavlinkLink *link);

    // 断开车辆的移除宽限期（心跳静默超过它 → 回收 VehicleState）。
    // 默认 30000ms：远大于 staleTimeoutMs（3s，仅标数据失效），
    // 避免把"换电池/重启飞控"的短暂静默当成永久断开。
    void setRemovalTimeoutMs(int timeoutMs);

    VehicleState *current() const { return m_current; }
    QObject *currentObject() const;
    int vehicleCount() const { return m_vehicles.size(); }
    VehicleState *vehicle(quint8 sysid) const;
    VehicleState *vehicleForSysid(quint8 sysid) const { return vehicle(sysid); }

    // ---- 机群面板（QML FleetDrawer）----
    // 手动切换"当前飞机"：机群面板点行即切监控对象。未知 sysid 返回 false
    // 不动 current；切换成功发 currentChanged（下游 root.vehicle/控制类
    // 全链路随动，与首心跳自动选定同一通知路径）。
    Q_INVOKABLE bool setCurrentSysid(int sysid);
    // 机队快照：按 sysid 升序输出全部在册车辆 [{sysid, flightMode, armed,
    // heartbeatValid}, ...]。QML 侧 get(i) 不建立绑定依赖（ListMode 同款
    // 教训），快照 + 显式刷新（vehiclesChanged / 抽屉打开 / 1Hz 心跳档）
    // 是同一套"单一事实 + 手动刷新"惯例。
    Q_INVOKABLE QVariantList fleetSnapshot() const;

signals:
    void vehicleAdded(VehicleState *vehicle);
    void vehicleRemoved(quint8 sysid);
    void vehiclesChanged();
    void currentChanged();

private:
    bool accepts(quint8 sysid) const;
    void removeSilentVehicles();
    void removeVehicle(quint8 sysid);
    void requestAutopilotVersion(quint8 sysid, quint8 compid);

    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    VehicleState *m_current = nullptr;
    int m_removalTimeoutMs = 30000;
    MavlinkLink *m_link = nullptr;
};
