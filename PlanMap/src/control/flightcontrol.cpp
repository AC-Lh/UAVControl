#include "flightcontrol.h"

#include "../core/startupconfig.h"
#include "../core/vehicleregistry.h"
#include "../core/vehiclestate.h"
#include "../link/mavlinklink.h"
#include "../link/mavlinkmsgutils.h"

#include <QtGlobal>

namespace {

// 允许地面站切换的模式白名单（业务策略，与模式数值映射分离）。
// 数值一律取自 VehicleState 的单一权威表（S-15），这里只决定"允许哪些"。
// LAND 保留给应急：COMMAND_LONG 可能被拒或丢包，操作员仍需可手动切 LAND。
const QStringList &approvedModeNames()
{
    static const QStringList names = {
        QStringLiteral("STABILIZE"),
        QStringLiteral("ALT_HOLD"),
        QStringLiteral("LOITER"),
        QStringLiteral("GUIDED"),
        QStringLiteral("AUTO"),
        QStringLiteral("RTL"),
        QStringLiteral("POSHOLD"),
        QStringLiteral("BRAKE"),
        QStringLiteral("LAND")
    };
    return names;
}

// U1（2026-12-15）：启动态与空闲态文案。启动态"等待 MAVLink 链路"在链路/
// 心跳恢复后必须归零——原实现只在构造与命令结束时写 statusText，链路恢复
// 没有任何清除路径，控制区红字会与顶栏"已连接"长期同屏矛盾。
const QString &initialStatusText()
{
    static const QString text = QStringLiteral("等待 MAVLink 链路");
    return text;
}

const QString &idleStatusText()
{
    static const QString text = QStringLiteral("暂无控制命令");
    return text;
}

} // namespace

FlightControl::FlightControl(LinkManager *links, VehicleRegistry *registry,
                             bool enabled, QObject *parent)
    : QObject(parent)
    , m_links(links)
    , m_registry(registry)
    , m_enabled(enabled)
{
    // 超时/重发参数外化到环境变量（PLANMAP_FC_*），未配置保持原默认值。
    m_ackTimeoutMs = StartupConfig::flightAckTimeoutMs();
    m_modeTimeoutMs = StartupConfig::flightModeTimeoutMs();
    m_executingTimeoutMs = StartupConfig::flightExecutingTimeoutMs();
    m_maxRetries = StartupConfig::flightMaxRetries();
    m_statusText = enabled
        ? initialStatusText()
        : QStringLiteral("控制功能未启用");
    m_timeoutTimer.setSingleShot(true);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &FlightControl::onTimeout);

    if (m_links) {
        // 多链路聚合报文流：控制类只关心报文内容，不关心来源链路
        connect(m_links, &LinkManager::messageReceived,
                this, [this](const mavlink_message_t &msg, MavlinkLink *) {
            handleMessage(msg);
        });
        connect(m_links, &LinkManager::linkStatesChanged,
                this, &FlightControl::onLinksChanged);
    }
    if (m_registry) {
        connect(m_registry, &VehicleRegistry::currentChanged,
                this, [this]() {
            watchCurrentVehicle();
            // U1：首帧心跳在 registry 建立 current 之前就发了心跳信号，
            // 那次刷新只能看到"没有当前飞机"；current 落定后必须重算一次。
            refreshIdleStatusText();
            emit stateChanged();
        });
        watchCurrentVehicle();
    }
}

bool FlightControl::canControl() const
{
    return blockReason().isEmpty();
}

QString FlightControl::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用");
    }
    if (m_busy) {
        return QStringLiteral("上一条控制指令仍在等待确认");
    }
    // 双层链路判定（路线 B）：聚合级（无 sysid 依赖，恢复单链路时代的
    // 首查语义）→ 目标机绑定级（需 current 的 sysid，后置）
    if (!m_registry || !m_links || m_links->linkState() != MavlinkLink::Connected) {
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

QStringList FlightControl::availableModes() const
{
    return approvedModeNames();
}

void FlightControl::setAckTimeoutMs(int timeoutMs)
{
    m_ackTimeoutMs = qMax(1, timeoutMs);
}

void FlightControl::setModeTimeoutMs(int timeoutMs)
{
    m_modeTimeoutMs = qMax(1, timeoutMs);
}

void FlightControl::setExecutingTimeoutMs(int timeoutMs)
{
    m_executingTimeoutMs = qMax(1, timeoutMs);
}

void FlightControl::setMaxRetries(int retries)
{
    m_maxRetries = qMax(0, retries);
}

bool FlightControl::ensureReady()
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

bool FlightControl::ensureArmed()
{
    if (!ensureReady()) {
        return false;
    }
    if (!m_registry->current()->armed()) {
        finishFailure(QStringLiteral("当前飞机未解锁"));
        return false;
    }
    return true;
}

bool FlightControl::arm()
{
    if (!ensureReady()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    if (vehicle->armed()) {
        finishFailure(QStringLiteral("飞机已经解锁"));
        return false;
    }
    // 空中解锁：飞机不在 OnGround 时，ArduPilot 会以"正在飞行"拒绝普通
    // 解锁，必须带 param2=21196（force）才放行。这是误上锁后恢复动力的
    // 唯一入口；地面仍走普通解锁，不改变原有行为。
    const bool airborne =
        (vehicle->landedStateValid()
         && vehicle->landedState() != MAV_LANDED_STATE_ON_GROUND)
        || (!vehicle->landedStateValid() && vehicle->altRel() > 0.5);
    if (airborne) {
        return sendCommandLong(QStringLiteral("空中解锁（强制）"),
                               MAV_CMD_COMPONENT_ARM_DISARM,
                               1.0f, 21196.0f);
    }
    return sendCommandLong(QStringLiteral("解锁"),
                           MAV_CMD_COMPONENT_ARM_DISARM, 1.0f);
}

bool FlightControl::disarm()
{
    if (!ensureReady()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    if (!vehicle->armed()) {
        finishFailure(QStringLiteral("飞机已经上锁"));
        return false;
    }
    if (!vehicle->landedStateValid()) {
        // 数据缺失 ≠ 操作违规：EXTENDED_SYS_STATE 不是所有链路都流式发送，
        // 拿不到落地状态时明确说"无法确认"，而不是让操作员以为点错了
        finishFailure(QStringLiteral(
            "无法确认落地状态（未收到 EXTENDED_SYS_STATE），已禁止上锁"));
        return false;
    }
    if (vehicle->landedState() != MAV_LANDED_STATE_ON_GROUND) {
        finishFailure(QStringLiteral("仅允许飞机在地面时上锁"));
        return false;
    }
    return sendCommandLong(QStringLiteral("上锁"),
                           MAV_CMD_COMPONENT_ARM_DISARM, 0.0f);
}

bool FlightControl::takeoff(double altitudeMeters)
{
    if (!ensureArmed()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    // NaN 对 < > 比较恒为 false，会绕过范围检查直达飞控（QML parseFloat
    // 对非法输入返回 NaN 是常见链路），必须先做有限性拒绝
    if (!qIsFinite(altitudeMeters)
            || altitudeMeters < 1.0 || altitudeMeters > 100.0) {
        finishFailure(QStringLiteral("起飞高度必须在 1 到 100 米之间"));
        return false;
    }
    // 按数值 custom_mode 判定而非 UI 展示串：flightMode() 由 flightModeName()
    // 派生（含 "MODE %1" 兜底分支），展示词一改这里就静默失效
    if (vehicle->customMode()
            != VehicleState::customModeForName(QStringLiteral("GUIDED"))) {
        finishFailure(QStringLiteral("起飞前必须切换到 引导(GUIDED) 模式"));
        return false;
    }
    if (!vehicle->gpsValid() || !vehicle->positionValid()) {
        finishFailure(QStringLiteral("起飞前需要有效 GPS 和位置"));
        return false;
    }
    return sendCommandLong(QStringLiteral("起飞"),
                           MAV_CMD_NAV_TAKEOFF, 0.0f, 0.0f, 0.0f,
                           0.0f, 0.0f, 0.0f,
                           static_cast<float>(altitudeMeters));
}

bool FlightControl::setMode(const QString &mode)
{
    if (!ensureReady()) {
        return false;
    }
    quint32 customMode = 0;
    const QString normalized = normalizedMode(mode);
    if (!modeValue(normalized, &customMode)) {
        finishFailure(QStringLiteral("不支持的飞行模式：%1").arg(mode));
        return false;
    }
    m_pendingMode = customMode;
    m_pendingModeName = normalized;
    m_waitingForMode = false;
    return sendCommandLong(QStringLiteral("切换到 %1").arg(normalized),
                           MAV_CMD_DO_SET_MODE,
                           static_cast<float>(MAV_MODE_FLAG_CUSTOM_MODE_ENABLED),
                           static_cast<float>(customMode));
}

bool FlightControl::rtl()
{
    if (!ensureArmed()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    if (!vehicle->gpsValid()) {
        finishFailure(QStringLiteral("返航前需要有效 GPS"));
        return false;
    }
    if (!vehicle->homeValid()) {
        finishFailure(QStringLiteral("返航前需要有效 Home 点"));
        return false;
    }
    return sendCommandLong(QStringLiteral("返航"),
                           MAV_CMD_NAV_RETURN_TO_LAUNCH);
}

bool FlightControl::land()
{
    if (!ensureArmed()) {
        return false;
    }
    return sendCommandLong(QStringLiteral("降落"), MAV_CMD_NAV_LAND);
}

// 重设 Home（UX-EF-05 地图右键）：MAV_CMD_DO_SET_HOME，p1=0 使用指定
// 坐标（p2/p3 十进制度、p4 海拔米）。三条约束与界面门禁同源：
//   · 仅未解锁（地面规划语义；空中改 Home 会让 RTL 目标突然跳变）；
//   · 需要有效 GPS（飞控侧 set_home 依赖定位参考）；
//   · 坐标必须有限且在合法经纬度范围内（防 NaN/坏点击直达飞控）。
bool FlightControl::setHome(double lat, double lon, double altMsl)
{
    if (!ensureReady()) {
        return false;
    }
    VehicleState *vehicle = m_registry->current();
    if (vehicle->armed()) {
        finishFailure(QStringLiteral("重设 Home 仅允许未解锁时"));
        return false;
    }
    if (!vehicle->gpsValid()) {
        finishFailure(QStringLiteral("重设 Home 需要有效 GPS"));
        return false;
    }
    if (!qIsFinite(lat) || !qIsFinite(lon)
            || qAbs(lat) > 90.0 || qAbs(lon) > 180.0
            || (qFuzzyIsNull(lat) && qFuzzyIsNull(lon))) {
        finishFailure(QStringLiteral("重设 Home 的坐标无效"));
        return false;
    }
    // 高度缺失不猜 0（0 m 海拔会把 Home 拉到海平面）：用当前 AMSL 兜底，
    // 飞控侧只把它当作 Home 的高度基准，不改变相对高度语义。
    if (!qIsFinite(altMsl)) {
        altMsl = vehicle->altMsl();
    }
    return sendCommandLong(QStringLiteral("重设 Home"), MAV_CMD_DO_SET_HOME,
                           0.0f,
                           static_cast<float>(lat),
                           static_cast<float>(lon),
                           static_cast<float>(altMsl));
}

void FlightControl::clearStatus()
{
    if (m_busy) {
        return;
    }
    m_statusCode = Idle;
    m_statusText = m_enabled
        ? idleStatusText()
        : QStringLiteral("控制功能未启用");
    m_lastCommand.clear();
    emit stateChanged();
}

// 空闲态文案随链路/心跳重算：能控制时回到"暂无控制命令"，不能控制时显示
// 当前原因（链路断/心跳无效等）。命令结果（Pending/Succeeded/Failed）一律
// 不覆盖——那是操作员要读的回执，只能由下一条命令或"清除状态"翻页。
void FlightControl::refreshIdleStatusText()
{
    if (m_busy || m_statusCode != Idle) {
        return;
    }
    const QString next = canControl() ? idleStatusText() : blockReason();
    if (!next.isEmpty() && next != m_statusText) {
        m_statusText = next;
    }
}

bool FlightControl::sendCommandLong(const QString &label, uint16_t command,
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
    // 路线 B：目标机绑定链路缺失时给明确文案，不落"报文发送失败"的
    // 笼统失败（无绑定 = 该机从未在本站任何链路上注册过）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        m_lastCommand = label;
        finishFailure(QStringLiteral("%1：MAVLink 报文发送失败").arg(label));
        return false;
    }
    // 保存最后一条报文供超时重发（重发不能复用 sendCommandLong：它会因
    // m_busy 再走 ensureReady 被门禁拒绝）
    m_pendingMessage = message;
    m_hasPendingMessage = true;
    beginPending(label, command);
    return true;
}

bool FlightControl::modeValue(const QString &mode, quint32 *customMode) const
{
    // 白名单是第一道门：ACRO/LAND 等虽在权威表里有数值，也不允许地面站
    // 切入（业务策略）。白名单之外直接拒绝，数值再查权威表。
    if (!approvedModeNames().contains(mode, Qt::CaseInsensitive)) {
        return false;
    }
    const quint32 value = VehicleState::customModeForName(mode);
    if (value == 0xFFFFFFFFu) {
        return false;
    }
    *customMode = value;
    return true;
}

void FlightControl::watchCurrentVehicle()
{
    for (const QMetaObject::Connection &connection : m_vehicleConnections) {
        disconnect(connection);
    }
    m_vehicleConnections.clear();

    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle) {
        return;
    }
    // U1：心跳/GPS/位置等有效性变化时一并重算空闲态文案——链路先连、
    // 心跳后到是常态，只在 onLinksChanged 清会漏掉后者。
    const auto refreshState = [this]() {
        refreshIdleStatusText();
        emit stateChanged();
    };
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatChanged, this, refreshState));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged, this, refreshState));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::positionValidChanged, this, refreshState));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::gpsValidChanged, this, refreshState));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::homeChanged, this, refreshState));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::landedStateChanged, this, refreshState));
}

void FlightControl::beginPending(const QString &label, uint16_t command)
{
    m_busy = true;
    m_retries = 0;
    m_acknowledgedInProgress = false;
    m_waitingForMode = command == MAV_CMD_DO_SET_MODE;
    m_pendingCommand = command;
    m_lastCommand = label;
    m_statusCode = Pending;
    m_statusText = m_waitingForMode
        ? QStringLiteral("已发送：%1，等待模式心跳确认").arg(label)
        : QStringLiteral("已发送：%1，等待飞控确认").arg(label);
    m_timeoutTimer.setInterval(m_waitingForMode ? m_modeTimeoutMs : m_ackTimeoutMs);
    m_timeoutTimer.start();
    emit stateChanged();
}

void FlightControl::finishSuccess(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_hasPendingMessage = false;
    m_acknowledgedInProgress = false;
    m_waitingForMode = false;
    m_statusCode = Succeeded;
    m_statusText = message;
    emit stateChanged();
}

void FlightControl::finishFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_hasPendingMessage = false;
    m_acknowledgedInProgress = false;
    m_waitingForMode = false;
    m_statusCode = Failed;
    m_statusText = message;
    emit stateChanged();
}

QString FlightControl::normalizedMode(const QString &mode) const
{
    return mode.trimmed().toUpper();
}

void FlightControl::handleMessage(const mavlink_message_t &message)
{
    if (!MavlinkMsgUtils::fromTarget(message, m_targetSysid, m_targetComponent)) {
        return;
    }

    if (message.msgid == MAVLINK_MSG_ID_COMMAND_ACK && m_busy) {
        mavlink_command_ack_t ack{};
        mavlink_msg_command_ack_decode(&message, &ack);
        if (ack.command != m_pendingCommand) {
            return;
        }
        if (ack.result == MAV_RESULT_IN_PROGRESS) {
            m_statusText = QStringLiteral("%1 执行中").arg(m_lastCommand);
            // 飞控已受理、正在执行：确认窗口切换到更长的执行超时，
            // 并禁止后续重发（重复的 arm/takeoff 会造成重复动作）。
            m_acknowledgedInProgress = true;
            m_timeoutTimer.setInterval(m_executingTimeoutMs);
            m_timeoutTimer.start();
            emit stateChanged();
            return;
        }
        if (ack.result != MAV_RESULT_ACCEPTED) {
            finishFailure(QStringLiteral("%1：%2")
                          .arg(m_lastCommand,
                               MavlinkMsgUtils::flightAckText(ack.result)));
            return;
        }
        if (m_pendingCommand == MAV_CMD_DO_SET_MODE) {
            m_statusText = QStringLiteral("模式指令已接受，等待心跳确认");
            emit stateChanged();
        } else {
            finishSuccess(QStringLiteral("%1 已接受").arg(m_lastCommand));
        }
        return;
    }

    if (message.msgid == MAVLINK_MSG_ID_HEARTBEAT
        && m_busy && m_waitingForMode) {
        mavlink_heartbeat_t heartbeat{};
        mavlink_msg_heartbeat_decode(&message, &heartbeat);
        if (heartbeat.custom_mode == m_pendingMode) {
            finishSuccess(QStringLiteral("%1 已生效").arg(m_lastCommand));
        }
    }
}

void FlightControl::onLinksChanged()
{
    if (m_busy) {
        MavlinkLink *l = m_registry
            ? m_registry->linkForSysid(m_targetSysid) : nullptr;
        if (!l || l->linkState() != MavlinkLink::Connected) {
            finishFailure(QStringLiteral("MAVLink 链路丢失，控制指令未确认"));
        } else {
            emit stateChanged();
        }
    } else {
        refreshIdleStatusText();
        emit stateChanged();
    }
}

void FlightControl::onTimeout()
{
    if (!m_busy) {
        return;
    }
    // 真机链路丢包自愈（与 MissionControl 同一惯例）：只有在"一个 ACK 都
    // 没收到"时才重发最后一条报文；飞控回过 IN_PROGRESS 说明已在执行，
    // 重发会触发重复动作（arm/takeoff/land），必须直接判超时。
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
    if (m_waitingForMode) {
        // 用 setMode 时保存的待确认模式名：从 label 反解会与文案格式耦合，
        // 文案一改就悄悄输出错误的超时消息
        finishFailure(QStringLiteral("模式 %1 未在 %2 秒内生效")
                      .arg(m_pendingModeName)
                      .arg(m_modeTimeoutMs / 1000.0, 0, 'f', 1));
    } else {
        finishFailure(QStringLiteral("%1：等待飞控确认超时").arg(m_lastCommand));
    }
}
