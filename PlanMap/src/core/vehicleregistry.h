#pragma once

#include "../link/mavlinkchannel.h"

#include <QHash>
#include <QList>
#include <QMap>
#include <QObject>
#include <QSet>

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

    // 单参形态：无来源链路（测试/兼容路径），路由绑定不更新，AUTOPILOT_
    // VERSION 请求走 setLink 注入的默认链路。多链路形态用双参重载。
    void handleMessage(const mavlink_message_t &msg);
    // 多链路形态（2026-10-26 路线 B）：报文带来源链路——首次见到该 sysid
    // 时建立 sysid→链路绑定，后续指令按绑定路由（sendToSysid）
    void handleMessage(const mavlink_message_t &msg, MavlinkLink *from);
    void expireStaleData();

    // 注入默认链路（可选）：单参 handleMessage 的注册沿索取链路回退。
    // 多链路形态下由 LinkManager 装配，此接口保留给测试探针。
    void setLink(MavlinkLink *link);

    // ---- 指令路由（路线 B 核心）----
    // 目标机的绑定链路；无绑定返回 nullptr
    MavlinkLink *linkForSysid(quint8 sysid) const;
    // 按目标机绑定链路发送报文；无绑定/发送失败返回 false
    bool sendToSysid(quint8 sysid, const mavlink_message_t &msg);

    // 断开车辆的移除宽限期（心跳静默超过它 → 回收 VehicleState）。
    // 默认 30000ms：远大于 staleTimeoutMs（3s，仅标数据失效），
    // 避免把"换电池/重启飞控"的短暂静默当成永久断开。
    void setRemovalTimeoutMs(int timeoutMs);

    VehicleState *current() const { return m_current; }
    QObject *currentObject() const;
    int vehicleCount() const { return m_vehicles.size(); }
    VehicleState *vehicle(quint8 sysid) const;
    VehicleState *vehicleForSysid(quint8 sysid) const { return vehicle(sysid); }
    // QML 多机标记数据链（2026-10-27）：按 sysid 取每机 VehicleState。
    // 返回基类指针——QML 引擎只认 QObject* 元类型，Q_INVOKABLE 返回
    // 前置声明的派生指针会报 "Unknown method return type"（冒烟实测）。
    // 越界/未注册返回 nullptr，QML 侧以 _posOk 的 Boolean 归一守卫。
    // 实现在 cpp：向上转型需要完整类型，前置声明下头文件内联编译不过。
    Q_INVOKABLE QObject *qmlVehicle(int sysid) const;

    // 当前机绑定链路 id（2026-11-11 链路页"多链路总览"卡）：返回该机
    // 绑定链路的 id（"udp:14550"/"serial:COM5"）；无绑定/链路未命名
    // 返回空串。Q_INVOKABLE 不建绑定依赖——QML 用节流 Timer 命令式刷新
    //（与 linksSnapshot 同一套惯例）。实现在 cpp：objectName() 经链路
    // 指针调用，需完整类型。
    Q_INVOKABLE QString linkIdForSysid(int sysid) const;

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
    // 路由绑定 + 链路生命周期守卫（2026-10-27 评审高危修复）：链路被
    // LinkManager 销毁时摘除指向它的全部绑定，防 linkForSysid/sendToSysid
    // UAF。幂等；实现见 cpp 注释。
    void ensureLinkBinding(quint8 sysid, MavlinkLink *link);
    void removeSilentVehicles();
    void removeVehicle(quint8 sysid);
    void requestAutopilotVersion(MavlinkLink *via, quint8 sysid, quint8 compid);

    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    // sysid → 来源链路绑定（路线 B）：首次注册建立，换链路来包即更新
    QMap<quint8, MavlinkLink *> m_vehicleLinks;
    // 已挂 destroyed 生命周期守卫的链路（防同一链路漂移重绑时重复 connect）
    QSet<MavlinkLink *> m_linkLifeGuarded;
    VehicleState *m_current = nullptr;
    int m_removalTimeoutMs = 30000;
    MavlinkLink *m_link = nullptr;   // 默认链路（单参形态回退用）
};
