#include "missioncontrol.h"

#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"

MissionControl::MissionControl(MavlinkLink *link, VehicleRegistry *registry,
                               bool enabled, QObject *parent)
    : QObject(parent)
    , m_link(link)
    , m_registry(registry)
    , m_enabled(enabled)
{
    m_statusText = enabled
        ? QStringLiteral("等待 MAVLink 链路")
        : QStringLiteral("控制功能未启用，仅限 SITL：请设置 PLANMAP_SITL_CONTROLS=1");
    m_timeoutTimer.setSingleShot(true);
    m_timeoutTimer.setInterval(m_stepTimeoutMs);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &MissionControl::onTimeout);

    if (m_link) {
        connect(m_link, &MavlinkLink::messageReceived,
                this, &MissionControl::handleMessage);
        connect(m_link, &MavlinkLink::linkStateChanged,
                this, &MissionControl::onLinkStateChanged);
    }
    if (m_registry) {
        connect(m_registry, &VehicleRegistry::currentChanged,
                this, [this]() {
            watchCurrentVehicle();
            emit stateChanged();
        });
        watchCurrentVehicle();
    }
}

bool MissionControl::canUpload() const
{
    return blockReason().isEmpty();
}

QString MissionControl::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用，仅限 SITL");
    }
    if (m_busy) {
        return QStringLiteral("任务上传仍在进行中");
    }
    if (!m_link || m_link->linkState() != MavlinkLink::Connected) {
        return QStringLiteral("MAVLink 链路未连接");
    }
    if (!m_registry || !m_registry->current()) {
        return QStringLiteral("没有当前飞机");
    }
    if (!m_registry->current()->heartbeatValid()) {
        return QStringLiteral("当前飞机心跳无效");
    }
    if (m_registry->current()->autopilotType() != MAV_AUTOPILOT_ARDUPILOTMEGA) {
        return QStringLiteral("仅支持 ArduPilot 飞控模式");
    }
    return QString();
}

void MissionControl::setStepTimeoutMs(int timeoutMs)
{
    m_stepTimeoutMs = qMax(1, timeoutMs);
    m_timeoutTimer.setInterval(m_stepTimeoutMs);
}

void MissionControl::setMaxRetries(int retries)
{
    m_maxRetries = qMax(0, retries);
}

bool MissionControl::uploadMission(const QVariantList &waypoints)
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        finishFailure(reason);
        return false;
    }
    if (waypoints.isEmpty()) {
        finishFailure(QStringLiteral("航线为空，没有可上传的航点"));
        return false;
    }

    VehicleState *vehicle = m_registry->current();
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    buildItems(waypoints);
    m_progressTotal = m_items.size();   // N+1（含 seq 0 占位 home）
    m_progressSent = 0;
    m_currentSeq = 0;
    m_retries = 0;
    m_busy = true;
    m_uploadState = Uploading;
    m_statusText = QStringLiteral("开始上传任务：%1 个航点").arg(waypoints.size());
    emit stateChanged();

    sendMissionCount();
    return true;
}

void MissionControl::buildItems(const QVariantList &waypoints)
{
    m_items.clear();

    // seq 0：占位 home（ArduPilot 惯例，item0 坐标不校验）。
    // 本地航点 seq 1..N 由此与飞控 WP1..N 对齐。
    MissionItemRecord home{};
    home.command = MAV_CMD_NAV_WAYPOINT;
    m_items.append(home);

    for (const QVariant &entry : waypoints) {
        const QVariantMap wp = entry.toMap();
        MissionItemRecord item{};
        item.command = static_cast<uint16_t>(wp.value(QStringLiteral("cmd")).toUInt());
        // 1e7 缩放必须四舍五入：39.9042 * 1e7 在二进制浮点里是
        // 399041999.99999...，直接截断会丢 1（约 1e-6 度 ≈ 0.1 米偏差）
        item.x = static_cast<int32_t>(
            qRound64(wp.value(QStringLiteral("lat")).toDouble() * 1e7));
        item.y = static_cast<int32_t>(
            qRound64(wp.value(QStringLiteral("lon")).toDouble() * 1e7));
        item.z = static_cast<float>(wp.value(QStringLiteral("alt")).toDouble());
        // param1-4 一律 0：UI 没有编辑任务项参数，不发明值。
        // 起飞高度走 z（param7 槽位），与 FlightControl::takeoff 一致；
        // 悬停（cmd 19 = LOITER_TIME）param1=0 即 ArduPilot 的无限悬停语义。
        m_items.append(item);
    }
}

void MissionControl::sendMissionCount()
{
    mavlink_message_t message{};
    mavlink_msg_mission_count_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent,
        static_cast<uint16_t>(m_items.size()),
        MAV_MISSION_TYPE_MISSION);
    if (!m_link->sendMessage(message)) {
        finishFailure(QStringLiteral("任务上传：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

void MissionControl::sendItem(uint16_t seq)
{
    const MissionItemRecord &item = m_items.at(seq);
    mavlink_message_t message{};
    mavlink_msg_mission_item_int_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent,
        seq, MAV_FRAME_GLOBAL_RELATIVE_ALT,
        item.command, 0, 1,
        item.param1, item.param2, item.param3, item.param4,
        item.x, item.y, item.z,
        MAV_MISSION_TYPE_MISSION);
    if (!m_link->sendMessage(message)) {
        finishFailure(QStringLiteral("任务上传：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

void MissionControl::handleMessage(const mavlink_message_t &message)
{
    if (!m_busy
        || message.sysid != m_targetSysid
        || message.compid != m_targetComponent) {
        return;
    }

    // MISSION_REQUEST(40) 与 MISSION_REQUEST_INT(51) 载荷前缀一致
    // （target_system, target_component, seq[, mission_type]），
    // 用 INT 版 decode 读两者：len 截断时扩展字段保持 0，不影响 seq。
    if (message.msgid == MAVLINK_MSG_ID_MISSION_REQUEST
        || message.msgid == MAVLINK_MSG_ID_MISSION_REQUEST_INT) {
        mavlink_mission_request_int_t request{};
        mavlink_msg_mission_request_int_decode(&message, &request);
        const uint16_t seq = request.seq;
        if (seq >= static_cast<uint16_t>(m_items.size())) {
            return;   // 越界请求：对端状态异常，忽略
        }
        sendItem(seq);
        if (seq == m_currentSeq) {
            // 正常推进；对端重发旧 seq（< m_currentSeq）说明它丢了包，
            // 重发该 item 但不推进本地游标
            m_currentSeq = seq + 1;
            m_retries = 0;
            m_progressSent = m_currentSeq;
        }
        emit stateChanged();
        return;
    }

    if (message.msgid == MAVLINK_MSG_ID_MISSION_ACK) {
        mavlink_mission_ack_t ack{};
        mavlink_msg_mission_ack_decode(&message, &ack);
        if (ack.type == MAV_MISSION_ACCEPTED) {
            finishSuccess(QStringLiteral("任务已上传 %1 个航点")
                              .arg(m_items.size() - 1));
        } else {
            finishFailure(QStringLiteral("任务上传被飞控拒绝：%1")
                              .arg(missionAckText(ack.type)));
        }
    }
}

void MissionControl::onLinkStateChanged(MavlinkLink::LinkState state)
{
    if (state != MavlinkLink::Connected && m_busy) {
        finishFailure(QStringLiteral("MAVLink 链路丢失，任务上传未完成"));
    } else {
        emit stateChanged();
    }
}

void MissionControl::onTimeout()
{
    if (!m_busy) {
        return;
    }
    ++m_retries;
    if (m_retries > m_maxRetries) {
        finishFailure(QStringLiteral("任务上传：飞控未确认，已重试 %1 次")
                          .arg(m_maxRetries));
        return;
    }
    if (m_currentSeq == 0) {
        // 飞控没对 COUNT 做出反应：重发 COUNT
        sendMissionCount();
    } else {
        // 飞控没确认上一个 item（大概率它没收到，丢包）：重发同一 item
        sendItem(static_cast<uint16_t>(m_currentSeq - 1));
    }
}

void MissionControl::watchCurrentVehicle()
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
        this, &MissionControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &MissionControl::stateChanged));
}

void MissionControl::finishSuccess(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_uploadState = Succeeded;
    m_progressSent = m_progressTotal;
    m_statusText = message;
    emit stateChanged();
}

void MissionControl::finishFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_uploadState = Failed;
    m_statusText = message;
    emit stateChanged();
}

QString MissionControl::missionAckText(uint8_t type) const
{
    switch (type) {
    case MAV_MISSION_ERROR:
        return QStringLiteral("通用错误");
    case MAV_MISSION_UNSUPPORTED_FRAME:
        return QStringLiteral("坐标系不受支持");
    case MAV_MISSION_UNSUPPORTED:
        return QStringLiteral("命令不受支持");
    case MAV_MISSION_NO_SPACE:
        return QStringLiteral("飞控存储空间不足");
    case MAV_MISSION_INVALID:
        return QStringLiteral("任务项内容无效");
    default:
        return QStringLiteral("错误码 %1").arg(type);
    }
}
