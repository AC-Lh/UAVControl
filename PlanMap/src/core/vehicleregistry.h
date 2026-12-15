#pragma once

#include "../link/mavlinkchannel.h"

#include <QHash>
#include <QList>
#include <QObject>
#include <QSet>

class MavlinkLink;
class VehicleState;

// 当前机注册表（2026-11-12 恒单机化：原 sysid→链路绑定 QMap 收敛为单上行
// 成员）。职责 = "当前机 VehicleState 容器 + 报文分发 + 上行发送"。
// linkForSysid/sendToSysid 签名保留——四个控制类 33 处调用点零改动；
// 内部仅当 sysid 与当前机一致时返回单上行（保留目标机校验语义）。
class VehicleRegistry : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QObject *current READ currentObject NOTIFY currentChanged)
    Q_PROPERTY(int vehicleCount READ vehicleCount NOTIFY vehiclesChanged)

public:
    explicit VehicleRegistry(QObject *parent = nullptr);
    explicit VehicleRegistry(const QList<quint8> &allowedSysIds,
                             QObject *parent = nullptr);

    // 单参形态：无来源链路（测试/兼容路径），上行不更新，AUTOPILOT_
    // VERSION 请求走 setLink 注入的默认链路。装配形态用双参重载。
    void handleMessage(const mavlink_message_t &msg);
    // 装配形态：报文带来源链路——单上行随最新来包刷新
    void handleMessage(const mavlink_message_t &msg, MavlinkLink *from);
    // 回放路径：与 handleMessage 同解算，但不更新单上行、不索取
    // AUTOPILOT_VERSION、不触碰实时链路语义（回放期间不能向正在连的
    // 飞控发指令）。
    void handleReplayMessage(const mavlink_message_t &msg);
    // 清空全部车辆对象与 current：raw 流回放跳转/首播前由装配层调用，
    // 从零重建状态，避免实时残留数据与重放数据混合。
    void reset();
    void expireStaleData();

    // 注入默认链路（可选）：单参 handleMessage 的注册沿索取链路回退。
    // 此接口保留给测试探针。
    void setLink(MavlinkLink *link);

    // ---- 指令路由 ----
    // 目标机的上行链路；sysid 与当前机不一致/无上行返回 nullptr
    MavlinkLink *linkForSysid(quint8 sysid) const;
    // 按目标机上行发送报文；校验失败/发送失败返回 false
    bool sendToSysid(quint8 sysid, const mavlink_message_t &msg);

    // 断开车辆的移除宽限期（心跳静默超过它 → 回收 VehicleState）。
    // 默认 30000ms：远大于 staleTimeoutMs（3s，仅标数据失效），
    // 避免把"换电池/重启飞控"的短暂静默当成永久断开。
    void setRemovalTimeoutMs(int timeoutMs);

    VehicleState *current() const { return m_current; }
    QObject *currentObject() const;
    int vehicleCount() const { return m_vehicles.size(); }
    VehicleState *vehicle(quint8 sysid) const;

signals:
    void vehicleAdded(VehicleState *vehicle);
    void vehicleRemoved(quint8 sysid);
    void vehiclesChanged();
    void currentChanged();

private:
    bool accepts(quint8 sysid) const;
    // 单上行刷新 + 链路生命周期守卫（2026-10-27 评审高危修复的延续）：
    // 链路被销毁时清掉指向它的上行，防 linkForSysid/sendToSysid UAF。
    // 幂等；实现见 cpp 注释。
    void setUplink(MavlinkLink *link);
    void removeSilentVehicles();
    void removeVehicle(quint8 sysid);
    void requestAutopilotVersion(MavlinkLink *via, quint8 sysid, quint8 compid);

    QList<quint8> m_allowedSysIds;
    QHash<quint8, VehicleState *> m_vehicles;
    // 各 sysid 首次注册的 epoch 毫秒：从未收到心跳的车辆
    // heartbeatSilenceMs() 恒为 -1，需靠注册年龄回退判定回收，
    // 否则只发非心跳报文的组件会让 7×24 地面站无界积累对象。
    QHash<quint8, qint64> m_registeredAtMs;
    // 单上行（2026-11-12 恒单机化）= 当前机来源链路：handleMessage 随
    // 最新来包刷新。QHash 容器保留（飞控重启换 sysid 的协议现实 +
    // accepts 过滤），容器内同时只有当前一架机
    MavlinkLink *m_uplink = nullptr;
    // 已挂 destroyed 生命周期守卫的链路（防同一链路漂移重绑时重复 connect）
    QSet<MavlinkLink *> m_linkLifeGuarded;
    VehicleState *m_current = nullptr;
    int m_removalTimeoutMs = 30000;
    MavlinkLink *m_link = nullptr;   // 默认链路（单参形态回退用）
};
