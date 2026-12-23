#include "guidedcontrol.h"

#include "../core/startupconfig.h"
#include "../core/vehicleregistry.h"
#include "../core/vehiclestate.h"
#include "../link/mavlinklink.h"
#include "../link/mavlinkmsgutils.h"

#include <QtGlobal>
#include <QtMath>

namespace {

// 位置目标 type_mask：位置有效，速度/加速度/偏航/偏航角速度全部忽略
//（QGC 引导位置目标的同款用法；ArduCopter 只吃位置分量）
constexpr uint16_t kPositionOnlyMask =
    POSITION_TARGET_TYPEMASK_VX_IGNORE | POSITION_TARGET_TYPEMASK_VY_IGNORE
    | POSITION_TARGET_TYPEMASK_VZ_IGNORE | POSITION_TARGET_TYPEMASK_AX_IGNORE
    | POSITION_TARGET_TYPEMASK_AY_IGNORE | POSITION_TARGET_TYPEMASK_AZ_IGNORE
    | POSITION_TARGET_TYPEMASK_YAW_IGNORE
    | POSITION_TARGET_TYPEMASK_YAW_RATE_IGNORE;

// 绕点参数：固定地速沿圆周推进（与 QGC Orbit 的默认观感一致）；
// 地速由 StartupConfig::guidedOrbitSpeedMps() 读取（PLANMAP_ORBIT_SPEED_MPS）。
constexpr int kOrbitTickMs = 500;
constexpr double kMetersPerDegLat = 111320.0;

} // namespace

GuidedControl::GuidedControl(LinkManager *links, VehicleRegistry *registry,
                             bool enabled, QObject *parent)
    : QObject(parent)
    , m_links(links)
    , m_registry(registry)
    , m_enabled(enabled)
{
    m_ackTimeoutMs = StartupConfig::guidedAckTimeoutMs();
    m_statusText = enabled
        ? QStringLiteral("等待引导指令")
        : QStringLiteral("控制功能未启用");

    m_timeoutTimer.setSingleShot(true);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &GuidedControl::onTimeout);

    m_orbitTimer.setInterval(kOrbitTickMs);
    connect(&m_orbitTimer, &QTimer::timeout,
            this, &GuidedControl::onOrbitTick);

    if (m_links) {
        connect(m_links, &LinkManager::messageReceived,
                this, [this](const mavlink_message_t &msg, MavlinkLink *) {
            handleMessage(msg);
        });
        connect(m_links, &LinkManager::linkStatesChanged,
                this, &GuidedControl::onLinksChanged);
    }
    if (m_registry) {
        connect(m_registry, &VehicleRegistry::currentChanged,
                this, [this]() {
            // 切机/掉线必须收口绕点：圆心属于上一架飞机，继续推进会飞错地方
            stopOrbitIfNeeded();
            watchCurrentVehicle();
            emit stateChanged();
        });
        watchCurrentVehicle();
    }
}

bool GuidedControl::canControl() const
{
    return blockReason().isEmpty();
}

QString GuidedControl::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用");
    }
    // 视觉降落任务进行中：机上伴飞端是唯一 setpoint 源，地面站引导必须让位。
    if (m_externalControlActive) {
        return QStringLiteral("视觉降落任务进行中，禁止地面站引导控制");
    }
    if (m_busy) {
        return QStringLiteral("上一条引导指令仍在等待确认");
    }
    if (!m_registry || !m_links
            || m_links->linkState() != MavlinkLink::Connected) {
        return QStringLiteral("MAVLink 链路未连接");
    }
    if (!m_registry->current()) {
        return QStringLiteral("没有当前飞机");
    }
    MavlinkLink *l = m_registry->linkForSysid(
        static_cast<quint8>(m_registry->current()->sysid()));
    if (!l || l->linkState() != MavlinkLink::Connected) {
        return QStringLiteral("目标机链路未连接");
    }
    if (!m_registry->current()->heartbeatValid()) {
        return QStringLiteral("当前飞机心跳无效");
    }
    if (m_registry->current()->autopilotType() != MAV_AUTOPILOT_ARDUPILOTMEGA) {
        return QStringLiteral("仅支持 ArduPilot 飞控模式");
    }
    return QString();
}

void GuidedControl::setExternalControlActive(bool active)
{
    if (m_externalControlActive == active) {
        return;
    }
    m_externalControlActive = active;
    if (active) {
        // 控制权被视觉任务接管：立即收口绕点，避免后台继续推进位置目标。
        stopOrbitIfNeeded();
        if (m_busy) {
            finishFailure(QStringLiteral("视觉降落任务接管控制权，引导指令已取消"));
        }
    }
    emit stateChanged();
}

void GuidedControl::setAckTimeoutMs(int timeoutMs)
{
    m_ackTimeoutMs = qMax(1, timeoutMs);
}

void GuidedControl::setMaxRetries(int retries)
{
    m_maxRetries = qMax(0, retries);
}

bool GuidedControl::ensureReady()
{
    const QString reason = blockReason();
    if (reason.isEmpty()) {
        return true;
    }
    if (m_busy) {
        // busy 冲突：只拒绝本次请求，不能清掉在途指令的定时器与待确认状态
        m_statusText = reason;
        emit stateChanged();
        return false;
    }
    finishFailure(reason);
    return false;
}

QString GuidedControl::guidedModeHint() const
{
    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle) {
        return QStringLiteral("没有当前飞机");
    }
    if (!vehicle->armed()) {
        return QStringLiteral("需要先解锁");
    }
    if (vehicle->customMode()
            != VehicleState::customModeForName(QStringLiteral("GUIDED"))) {
        return QStringLiteral("需要先切换到 引导(GUIDED) 模式");
    }
    if (!vehicle->gpsValid() || !vehicle->positionValid()) {
        return QStringLiteral("需要有效 GPS 与位置");
    }
    return QString();
}

bool GuidedControl::ensureGuidedFlight()
{
    if (!ensureReady()) {
        return false;
    }
    const QString hint = guidedModeHint();
    if (!hint.isEmpty()) {
        finishFailure(hint);
        return false;
    }
    return true;
}

bool GuidedControl::sendPositionTarget(double lat, double lon, double altRel,
                                       const QString &label)
{
    VehicleState *vehicle = m_registry->current();
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    mavlink_message_t message{};
    mavlink_msg_set_position_target_global_int_pack(
        255, 190, &message, 0,
        m_targetSysid, m_targetComponent,
        MAV_FRAME_GLOBAL_RELATIVE_ALT_INT,
        kPositionOnlyMask,
        static_cast<int32_t>(qRound64(lat * 1e7)),
        static_cast<int32_t>(qRound64(lon * 1e7)),
        static_cast<float>(altRel),
        0.0f, 0.0f, 0.0f,
        0.0f, 0.0f, 0.0f,
        0.0f, 0.0f);

    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("%1：MAVLink 报文发送失败").arg(label));
        return false;
    }
    // 位置目标没有 ACK：下发成功即状态成功，飞控是否到达由遥测体现
    const QString coords = QStringLiteral("%1, %2")
        .arg(lat, 0, 'f', 6).arg(lon, 0, 'f', 6);
    finishSuccess(QStringLiteral("%1：已下发 %2 · %3 米")
                  .arg(label, coords).arg(altRel, 0, 'f', 1));
    return true;
}

bool GuidedControl::gotoLocation(double lat, double lon, double altRel)
{
    if (!qIsFinite(lat) || !qIsFinite(lon) || !qIsFinite(altRel)
            || lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) {
        finishFailure(QStringLiteral("引导目标坐标无效"));
        return false;
    }
    if (altRel < 0.0 || altRel > 500.0) {
        finishFailure(QStringLiteral("引导目标高度必须在 0 到 500 米之间"));
        return false;
    }
    if (!ensureGuidedFlight()) {
        return false;
    }
    return sendPositionTarget(lat, lon, altRel, QStringLiteral("指点飞行"));
}

bool GuidedControl::changeAlt(double altRel)
{
    if (!qIsFinite(altRel) || altRel < 1.0 || altRel > 500.0) {
        finishFailure(QStringLiteral("目标高度必须在 1 到 500 米之间"));
        return false;
    }
    if (!ensureGuidedFlight()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    return sendPositionTarget(vehicle->lat(), vehicle->lon(), altRel,
                              QStringLiteral("改高度"));
}

bool GuidedControl::orbitStart(double radiusMeters)
{
    if (!qIsFinite(radiusMeters)
            || radiusMeters < 2.0 || radiusMeters > 200.0) {
        finishFailure(QStringLiteral("绕点半径必须在 2 到 200 米之间"));
        return false;
    }
    if (!ensureGuidedFlight()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    m_orbitAltRel = vehicle->altRel();
    m_orbitRadius = radiusMeters;
    // 以飞机当前位置为圆周起点：圆心沿当前航向反方向偏移一个半径，
    // 初始相位 = 当前航向。旧实现圆心取当前位置、相位 atan2(0,0)=0，
    // 首拍目标固定在正北一个半径外——点击瞬间会横移整整一个半径，
    // 与"避免切到绕点瞬间横移"的设计意图相反（2026-12-09 审查）。
    // 航向无效时 yaw() 为 0，首拍仍落在当前位置，行为安全。
    const double headingRad = qDegreesToRadians(vehicle->yaw());
    m_orbitCenterLat = vehicle->lat()
        - (radiusMeters * qCos(headingRad)) / kMetersPerDegLat;
    m_orbitCenterLon = vehicle->lon()
        - (radiusMeters * qSin(headingRad))
            / (kMetersPerDegLat * qCos(qDegreesToRadians(vehicle->lat())));
    m_orbitAngle = headingRad;
    m_orbitActive = true;
    m_orbitTimer.start();
    emit orbitChanged();
    finishSuccess(QStringLiteral("绕点飞行开始：半径 %1 米（以当前位置为圆心）")
                  .arg(radiusMeters, 0, 'f', 1));
    // 立即下发第一拍：500ms 定时器的首拍等不起（操作员点击后要马上看到
    // 飞控开始运动），也让"开始即到达"的语义成立
    onOrbitTick();
    return true;
}

void GuidedControl::orbitStop()
{
    stopOrbitIfNeeded();
}

void GuidedControl::stopOrbitIfNeeded()
{
    if (!m_orbitActive) {
        return;
    }
    m_orbitActive = false;
    m_orbitTimer.stop();
    emit orbitChanged();
    if (m_statusCode == Pending) {
        finishFailure(QStringLiteral("绕点飞行已停止"));
    } else {
        m_statusCode = Idle;
        m_statusText = QStringLiteral("绕点飞行已停止");
        emit stateChanged();
    }
}

void GuidedControl::onOrbitTick()
{
    if (!m_orbitActive) {
        return;
    }
    // 飞行条件被破坏（上锁/切出 GUIDED/链路丢失）立即收口，绝不盲发
    const QString hint = guidedModeHint();
    if (!hint.isEmpty() || !blockReason().isEmpty()) {
        m_orbitActive = false;
        m_orbitTimer.stop();
        emit orbitChanged();
        finishFailure(hint.isEmpty()
                      ? QStringLiteral("绕点飞行已停止：%1").arg(blockReason())
                      : QStringLiteral("绕点飞行已停止：%1").arg(hint));
        return;
    }

    const double omega = StartupConfig::guidedOrbitSpeedMps() / m_orbitRadius;   // rad/s
    m_orbitAngle += omega * (kOrbitTickMs / 1000.0);
    const double lat = m_orbitCenterLat
        + (m_orbitRadius * qCos(m_orbitAngle)) / kMetersPerDegLat;
    const double lon = m_orbitCenterLon
        + (m_orbitRadius * qSin(m_orbitAngle))
            / (kMetersPerDegLat * qCos(qDegreesToRadians(m_orbitCenterLat)));
    // 逐点下发失败（链路抖动）不停绕点：下一拍重试即可，位置目标幂等
    sendPositionTarget(lat, lon, m_orbitAltRel, QStringLiteral("绕点飞行"));
}

bool GuidedControl::changeSpeed(double mps)
{
    if (!qIsFinite(mps) || mps < 0.5 || mps > 30.0) {
        finishFailure(QStringLiteral("目标速度必须在 0.5 到 30 m/s 之间"));
        return false;
    }
    if (!ensureReady()) {
        return false;
    }
    if (!m_registry->current()->armed()) {
        finishFailure(QStringLiteral("需要先解锁"));
        return false;
    }
    // MAV_CMD_DO_CHANGE_SPEED：p1=1 地速，p2=速度 m/s，p3=-1 不改油门
    return sendCommandLong(QStringLiteral("改速度"),
                           MAV_CMD_DO_CHANGE_SPEED,
                           1.0f, static_cast<float>(mps), -1.0f);
}

bool GuidedControl::roiLocation(double lat, double lon, double altRel)
{
    if (!qIsFinite(lat) || !qIsFinite(lon) || !qIsFinite(altRel)
            || lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0) {
        finishFailure(QStringLiteral("兴趣点坐标无效"));
        return false;
    }
    if (!ensureReady()) {
        return false;
    }
    if (!m_registry->current()->armed()) {
        finishFailure(QStringLiteral("需要先解锁"));
        return false;
    }
    // MAV_CMD_DO_SET_ROI_LOCATION：p5=纬度 p6=经度 p7=相对高度
    return sendCommandLong(QStringLiteral("设置兴趣点"),
                           MAV_CMD_DO_SET_ROI_LOCATION,
                           0.0f, 0.0f, 0.0f, 0.0f,
                           static_cast<float>(lat), static_cast<float>(lon),
                           static_cast<float>(altRel));
}

bool GuidedControl::roiClear()
{
    if (!ensureReady()) {
        return false;
    }
    return sendCommandLong(QStringLiteral("清除兴趣点"),
                           MAV_CMD_DO_SET_ROI_NONE);
}

bool GuidedControl::manualControlAllowed() const
{
    return manualControlHint().isEmpty();
}

QString GuidedControl::manualControlHint() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用");
    }
    if (!m_registry || !m_links
            || m_links->linkState() != MavlinkLink::Connected) {
        return QStringLiteral("MAVLink 链路未连接");
    }
    VehicleState *vehicle = m_registry->current();
    if (!vehicle || !vehicle->heartbeatValid()) {
        return QStringLiteral("没有当前飞机");
    }
    if (!vehicle->armed()) {
        return QStringLiteral("解锁后才能使用摇杆");
    }
    // RC 覆盖只在读 RC 输入的模式生效：GUIDED/AUTO/RTL 等自主模式会直接忽略
    const QString mode = vehicle->flightMode();
    const QStringList rcModes = {
        QStringLiteral("STABILIZE"), QStringLiteral("ALT_HOLD"),
        QStringLiteral("LOITER"), QStringLiteral("POSHOLD"),
        QStringLiteral("CIRCLE"), QStringLiteral("DRIFT"),
        QStringLiteral("SPORT")
    };
    if (!rcModes.contains(mode)) {
        return QStringLiteral("当前模式（%1）不响应摇杆，请切到 定高/悬停/自稳")
            .arg(mode);
    }
    return QString();
}

bool GuidedControl::manualControl(int pitch, int roll, int throttle, int yaw)
{
    const QString hint = manualControlHint();
    if (!hint.isEmpty()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    const quint8 sysid = static_cast<quint8>(vehicle->sysid());
    // 油门只接受 0..1000（负值会被 ArduCopter 直接丢弃）；其余轴夹到
    // 规范的 -1000..1000
    const int16_t x = static_cast<int16_t>(qBound(-1000, pitch, 1000));
    const int16_t y = static_cast<int16_t>(qBound(-1000, roll, 1000));
    const int16_t z = static_cast<int16_t>(qBound(0, throttle, 1000));
    const int16_t r = static_cast<int16_t>(qBound(-1000, yaw, 1000));

    mavlink_message_t message{};
    mavlink_msg_manual_control_pack(255, 190, &message, sysid,
                                    x, y, z, r,
                                    0, 0, 0,
                                    0, 0,
                                    0, 0, 0, 0, 0, 0);
    return m_registry->sendToSysid(sysid, message);
}

void GuidedControl::clearStatus()
{
    if (m_busy) {
        return;
    }
    m_statusCode = Idle;
    m_statusText = m_enabled
        ? QStringLiteral("等待引导指令")
        : QStringLiteral("控制功能未启用");
    m_lastCommand.clear();
    emit stateChanged();
}

bool GuidedControl::sendCommandLong(const QString &label, uint16_t command,
                                    float p1, float p2, float p3, float p4,
                                    float p5, float p6, float p7)
{
    if (!ensureReady()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    mavlink_message_t message{};
    mavlink_msg_command_long_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, command, 0,
        p1, p2, p3, p4, p5, p6, p7);
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        m_lastCommand = label;
        finishFailure(QStringLiteral("%1：MAVLink 报文发送失败").arg(label));
        return false;
    }
    m_pendingMessage = message;
    m_hasPendingMessage = true;
    beginPending(label, command);
    return true;
}

void GuidedControl::watchCurrentVehicle()
{
    for (const QMetaObject::Connection &connection : m_vehicleConnections) {
        disconnect(connection);
    }
    m_vehicleConnections.clear();

    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle) {
        return;
    }
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatChanged,
        this, &GuidedControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &GuidedControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::positionValidChanged,
        this, &GuidedControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::gpsValidChanged,
        this, &GuidedControl::stateChanged));
}

void GuidedControl::beginPending(const QString &label, uint16_t command)
{
    m_busy = true;
    m_retries = 0;
    m_acknowledgedInProgress = false;
    m_pendingCommand = command;
    m_lastCommand = label;
    m_statusCode = Pending;
    m_statusText = QStringLiteral("已发送：%1，等待飞控确认").arg(label);
    m_timeoutTimer.setInterval(m_ackTimeoutMs);
    m_timeoutTimer.start();
    emit stateChanged();
}

void GuidedControl::finishSuccess(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_hasPendingMessage = false;
    m_acknowledgedInProgress = false;
    m_statusCode = Succeeded;
    m_statusText = message;
    emit stateChanged();
}

void GuidedControl::finishFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_hasPendingMessage = false;
    m_acknowledgedInProgress = false;
    m_statusCode = Failed;
    m_statusText = message;
    emit stateChanged();
}

void GuidedControl::handleMessage(const mavlink_message_t &message)
{
    if (!MavlinkMsgUtils::fromTarget(message, m_targetSysid, m_targetComponent)) {
        return;
    }
    if (message.msgid != MAVLINK_MSG_ID_COMMAND_ACK || !m_busy) {
        return;
    }
    mavlink_command_ack_t ack{};
    mavlink_msg_command_ack_decode(&message, &ack);
    if (ack.command != m_pendingCommand) {
        return;
    }
    if (ack.result == MAV_RESULT_IN_PROGRESS) {
        m_statusText = QStringLiteral("%1 执行中").arg(m_lastCommand);
        m_acknowledgedInProgress = true;
        emit stateChanged();
        return;
    }
    if (ack.result != MAV_RESULT_ACCEPTED) {
        finishFailure(QStringLiteral("%1：%2")
                      .arg(m_lastCommand,
                           MavlinkMsgUtils::flightAckText(ack.result)));
        return;
    }
    finishSuccess(QStringLiteral("%1 已接受").arg(m_lastCommand));
}

void GuidedControl::onLinksChanged()
{
    if (m_busy) {
        MavlinkLink *l = m_registry
            ? m_registry->linkForSysid(m_targetSysid) : nullptr;
        if (!l || l->linkState() != MavlinkLink::Connected) {
            finishFailure(QStringLiteral("MAVLink 链路丢失，引导指令未确认"));
        }
    }
    if (m_orbitActive && !blockReason().isEmpty()) {
        stopOrbitIfNeeded();
    }
    emit stateChanged();
}

void GuidedControl::onTimeout()
{
    if (!m_busy) {
        return;
    }
    // 与 FlightControl 同一惯例：只有"一个 ACK 都没收到"才重发；
    // IN_PROGRESS 说明飞控已在执行，重发会造成重复动作
    if (!m_acknowledgedInProgress && m_hasPendingMessage
            && m_retries < m_maxRetries) {
        ++m_retries;
        if (m_registry
                && m_registry->sendToSysid(m_targetSysid, m_pendingMessage)) {
            m_statusText = QStringLiteral("%1：等待确认超时，重发第 %2 次")
                               .arg(m_lastCommand).arg(m_retries);
            m_timeoutTimer.start();
            emit stateChanged();
            return;
        }
    }
    finishFailure(QStringLiteral("%1：等待飞控确认超时").arg(m_lastCommand));
}
