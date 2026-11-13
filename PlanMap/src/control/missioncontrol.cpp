#include "missioncontrol.h"

#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"
#include "../link/mavlinklink.h"

MissionControl::MissionControl(LinkManager *links, VehicleRegistry *registry,
                               bool enabled, QObject *parent)
    : QObject(parent)
    , m_links(links)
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

    if (m_links) {
        // 多链路聚合报文流：控制类只关心报文内容，不关心来源链路
        connect(m_links, &LinkManager::messageReceived,
                this, [this](const mavlink_message_t &msg, MavlinkLink *) {
            handleMessage(msg);
        });
        connect(m_links, &LinkManager::linkStatesChanged,
                this, &MissionControl::onLinksChanged);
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

bool MissionControl::canDownload() const
{
    return blockReason().isEmpty();
}

QString MissionControl::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用，仅限 SITL");
    }
    if (m_busy) {
        return QStringLiteral("任务传输仍在进行中");
    }
    // 双层链路判定（路线 B）：聚合级（无 sysid 依赖，恢复单链路时代的
    // 首查语义）→ 目标机绑定级（需 current 的 sysid，后置）
    if (!m_registry || m_links->linkState() != MavlinkLink::Connected) {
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
        // 统一走 finishFailure：非 busy 时 m_direction 必为 None（所有
        // 收口函数都会重置），switch 走 default → m_uploadState = Failed，
        // 与下方空航点分支的处理完全一致。
        finishFailure(reason);
        return false;
    }
    // 普通上传 = 当前机；清掉可能残留的机群分配上下文（正常流已由
    // 收口函数清空，这里再防一手，避免误发 fleetMissionUploaded）
    m_fleetUploadSysid = 0;
    m_direction = Direction::Upload;
    if (waypoints.isEmpty()) {
        finishFailure(QStringLiteral("航线为空，没有可上传的航点"));
        return false;
    }

    VehicleState *vehicle = m_registry->current();
    if (!vehicle) {
        // 与 blockReason 的门禁条件冗余，防将来门禁放宽后拿空目标解引用
        m_timeoutTimer.stop();
        m_uploadState = Failed;
        m_statusText = QStringLiteral("没有当前飞机");
        emit stateChanged();
        return false;
    }
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    // MISSION_COUNT 的 count 是 uint16，超出协议上限会在协议层错乱，
    // 入口直接拒绝（home 占 1 项）
    if (waypoints.size() > 65534) {
        m_timeoutTimer.stop();
        m_uploadState = Failed;
        m_statusText = QStringLiteral("航点数量超出协议上限（65534）");
        emit stateChanged();
        return false;
    }
    QString buildError;
    if (!buildItems(waypoints, &buildError)) {
        m_timeoutTimer.stop();
        m_uploadState = Failed;
        m_statusText = buildError;
        emit stateChanged();
        return false;
    }
    m_progressTotal = m_items.size();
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

// 多机任务分配（2026-11-12）：按指定 sysid 上传，不改变"当前选中机"。
// 门禁与 downloadMissionFor 同哲学：不走 blockReason（它按当前机判定），
// 只查 SITL 开关 + busy + 该机链路绑定 + 心跳 + 飞控类型；失败静默返回
// false（调用方以 statusText 为准展示原因），不占 busy。
bool MissionControl::uploadMissionFor(int sysid, const QVariantList &waypoints)
{
    if (sysid <= 0) return false;
    if (!m_enabled || m_busy) return false;
    if (!m_registry) return false;
    const quint8 target = static_cast<quint8>(sysid);
    MavlinkLink *link = m_registry->linkForSysid(target);
    if (!link || link->linkState() != MavlinkLink::Connected) return false;
    VehicleState *v = m_registry->vehicle(target);
    if (!v || !v->heartbeatValid()) return false;
    if (v->autopilotType() != MAV_AUTOPILOT_ARDUPILOTMEGA) return false;
    if (waypoints.isEmpty()) return false;
    // MISSION_COUNT 的 count 是 uint16（home 占 1 项）
    if (waypoints.size() > 65534) return false;

    QString buildError;
    if (!buildItems(waypoints, &buildError)) return false;

    m_targetSysid = target;
    m_targetComponent = static_cast<quint8>(
        v->componentId() > 0 ? v->componentId() : 1);
    m_fleetUploadSysid = sysid;
    m_direction = Direction::Upload;
    m_progressTotal = m_items.size();
    m_progressSent = 0;
    m_currentSeq = 0;
    m_retries = 0;
    m_busy = true;
    m_uploadState = Uploading;
    m_statusText = QStringLiteral("向飞机 %1 上传任务：%2 个航点")
                       .arg(sysid).arg(waypoints.size());
    emit stateChanged();

    sendMissionCount();
    return true;
}

bool MissionControl::downloadMission()
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        m_timeoutTimer.stop();
        m_downloadState = DownloadFailed;
        m_statusText = reason;
        emit stateChanged();
        return false;
    }

    VehicleState *vehicle = m_registry->current();
    if (!vehicle) {
        m_timeoutTimer.stop();
        m_downloadState = DownloadFailed;
        m_statusText = QStringLiteral("没有当前飞机");
        emit stateChanged();
        return false;
    }
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    m_downloaded.clear();
    m_progressReceived = 0;
    m_downloadTotal = 0;
    m_downloadSeq = 0;
    m_retries = 0;
    m_busy = true;
    m_direction = Direction::Download;
    m_downloadState = Downloading;
    m_statusText = QStringLiteral("开始下载任务");
    emit stateChanged();

    sendRequestList();
    return true;
}

// 机群任务轮询：按指定 sysid 读取，与 downloadMission 共用状态机。
// 与 downloadMission 的两点差异：
//   ① 目标来自入参而非 registry->current()（不改变"当前选中机"语义）；
//   ② 门禁不走 blockReason —— blockReason 按当前机判定（含"目标机链路
//      未连接"），用它会把"扫他机"误拒。这里只查 SITL 开关 + busy + 该机
//      链路绑定，失败静默返回 false（机群扫描是后台动作，不写主状态行）。
bool MissionControl::downloadMissionFor(int sysid)
{
    if (sysid <= 0) return false;
    if (!m_enabled || m_busy) return false;
    const quint8 target = static_cast<quint8>(sysid);
    if (!m_registry || !m_registry->linkForSysid(target)) return false;
    VehicleState *v = m_registry->vehicle(target);
    if (!v) return false;

    m_targetSysid = target;
    m_targetComponent = static_cast<quint8>(
        v->componentId() > 0 ? v->componentId() : 1);
    m_fleetScanSysid = sysid;

    m_downloaded.clear();
    m_progressReceived = 0;
    m_downloadTotal = 0;
    m_downloadSeq = 0;
    m_retries = 0;
    m_busy = true;
    m_direction = Direction::Download;
    m_downloadState = Downloading;
    m_statusText = QStringLiteral("读取飞机 %1 的任务").arg(sysid);
    emit stateChanged();

    sendRequestList();
    return true;
}

// 清除：MISSION_CLEAR_ALL 消息 + 等 MISSION_ACK(ACCEPTED)。只清飞控侧。
bool MissionControl::clearMission()
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        m_timeoutTimer.stop();
        m_commandState = CommandFailed;
        m_statusText = reason;
        emit stateChanged();
        return false;
    }

    VehicleState *vehicle = m_registry->current();
    if (!vehicle) {
        m_timeoutTimer.stop();
        m_commandState = CommandFailed;
        m_statusText = QStringLiteral("没有当前飞机");
        emit stateChanged();
        return false;
    }
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    m_busy = true;
    m_direction = Direction::Clear;
    m_commandState = CommandPending;
    m_commandSuccessText = QStringLiteral("飞控任务已清除（本地草稿未动）");
    m_statusText = QStringLiteral("正在清除飞控任务");
    emit stateChanged();

    sendClearAll();
    return true;
}

void MissionControl::sendClearAll()
{
    mavlink_message_t message{};
    mavlink_msg_mission_clear_all_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, MAV_MISSION_TYPE_MISSION);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务清除：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

// 设置当前航点：COMMAND_LONG + 等 COMMAND_ACK。命令语义不重试。
bool MissionControl::setCurrentItem(int seq)
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        m_timeoutTimer.stop();
        m_commandState = CommandFailed;
        m_statusText = reason;
        emit stateChanged();
        return false;
    }
    if (seq < 0) {
        m_timeoutTimer.stop();
        m_commandState = CommandFailed;
        m_statusText = QStringLiteral("航点序号无效：%1").arg(seq);
        emit stateChanged();
        return false;
    }

    VehicleState *vehicle = m_registry->current();
    if (!vehicle) {
        m_timeoutTimer.stop();
        m_commandState = CommandFailed;
        m_statusText = QStringLiteral("没有当前飞机");
        emit stateChanged();
        return false;
    }
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);

    m_commandSuccessText = QStringLiteral("已请求从第 %1 项继续").arg(seq);
    m_pendingAckCommand = MAV_CMD_DO_SET_MISSION_CURRENT;
    m_retries = 0;
    m_busy = true;
    m_direction = Direction::Command;
    m_commandState = CommandPending;
    m_statusText = QStringLiteral("正在发送任务命令");
    emit stateChanged();

    mavlink_message_t message{};
    mavlink_msg_command_long_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent,
        MAV_CMD_DO_SET_MISSION_CURRENT, 0,
        static_cast<float>(seq), 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务命令：MAVLink 报文发送失败"));
        return false;
    }
    qInfo() << "[Mission] SET_CURRENT sent: seq =" << seq
            << "target sysid =" << m_targetSysid;
    m_timeoutTimer.start();
    return true;
}

bool MissionControl::buildItems(const QVariantList &waypoints, QString *error)
{
    m_items.clear();

    MissionItemRecord home{};
    home.command = MAV_CMD_NAV_WAYPOINT;
    m_items.append(home);

    for (const QVariant &entry : waypoints) {
        const QVariantMap wp = entry.toMap();
        const double lat = wp.value(QStringLiteral("lat")).toDouble();
        const double lon = wp.value(QStringLiteral("lon")).toDouble();
        const double alt = wp.value(QStringLiteral("alt")).toDouble();
        // NaN 经 qRound64 是未定义转换，越界 lat/lon 产生越界定点值——
        // 这些垃圾会直接打包发给飞控执行，必须在此拒绝
        if (!qIsFinite(lat) || !qIsFinite(lon) || !qIsFinite(alt)
                || lat < -90.0 || lat > 90.0
                || lon < -180.0 || lon > 180.0) {
            if (error) {
                *error = QStringLiteral("航点坐标无效（lat=%1, lon=%2, alt=%3）")
                             .arg(lat).arg(lon).arg(alt);
            }
            m_items.clear();
            return false;
        }
        MissionItemRecord item{};
        item.command = static_cast<uint16_t>(wp.value(QStringLiteral("cmd")).toUInt());
        item.x = static_cast<int32_t>(qRound64(lat * 1e7));
        item.y = static_cast<int32_t>(qRound64(lon * 1e7));
        item.z = static_cast<float>(alt);
        m_items.append(item);
    }
    return true;
}

void MissionControl::sendMissionCount()
{
    mavlink_message_t message{};
    mavlink_msg_mission_count_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent,
        static_cast<uint16_t>(m_items.size()),
        MAV_MISSION_TYPE_MISSION);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务上传：MAVLink 报文发送失败"));
        return;
    }
    qInfo() << "[Mission] COUNT sent: items =" << m_items.size()
            << "target sysid =" << m_targetSysid;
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
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务上传：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

void MissionControl::sendRequestList()
{
    mavlink_message_t message{};
    mavlink_msg_mission_request_list_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, MAV_MISSION_TYPE_MISSION);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务下载：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

void MissionControl::sendRequestInt(uint16_t seq)
{
    mavlink_message_t message{};
    mavlink_msg_mission_request_int_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, seq, MAV_MISSION_TYPE_MISSION);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishFailure(QStringLiteral("任务下载：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

// 入站分发：方向互斥，else-if 链保证每个方向都可达自己的分支。
void MissionControl::handleMessage(const mavlink_message_t &message)
{
    if (!m_busy
        || message.sysid != m_targetSysid
        || message.compid != m_targetComponent) {
        return;
    }

    if (m_direction == Direction::Download) {
        handleDownloadMessage(message);
    } else if (m_direction == Direction::Clear) {
        if (message.msgid == MAVLINK_MSG_ID_MISSION_ACK) {
            mavlink_mission_ack_t ack{};
            mavlink_msg_mission_ack_decode(&message, &ack);
            if (ack.type == MAV_MISSION_ACCEPTED) {
                finishCommandSuccess();
            } else {
                finishFailure(QStringLiteral("任务清除被飞控拒绝：%1")
                                  .arg(missionAckText(ack.type)));
            }
        }
    } else if (m_direction == Direction::Command) {
        if (message.msgid == MAVLINK_MSG_ID_COMMAND_ACK) {
            mavlink_command_ack_t ack{};
            mavlink_msg_command_ack_decode(&message, &ack);
            // 迟到 ACK 防线：上一条命令超时收口后紧接新命令时，旧命令的
            // ACK 会被误当新命令成功（同仓 FlightControl 做了同款过滤）
            if (ack.command != m_pendingAckCommand) {
                qInfo() << "[Mission] 忽略无关命令 ACK: command =" << ack.command;
                return;
            }
            qInfo() << "[Mission] command ACK: command =" << ack.command
                    << "result =" << ack.result << "(0 = ACCEPTED)";
            if (ack.result == MAV_RESULT_ACCEPTED) {
                finishCommandSuccess();
            } else if (ack.result == MAV_RESULT_IN_PROGRESS) {
                m_timeoutTimer.start();
            } else {
                finishFailure(QStringLiteral(
                    "任务命令被飞控拒绝（结果码 %1）").arg(ack.result));
            }
        }
    } else {
        if (message.msgid == MAVLINK_MSG_ID_MISSION_REQUEST
            || message.msgid == MAVLINK_MSG_ID_MISSION_REQUEST_INT) {
            mavlink_mission_request_int_t request{};
            mavlink_msg_mission_request_int_decode(&message, &request);
            const uint16_t seq = request.seq;
            if (seq >= static_cast<uint16_t>(m_items.size())) {
                return;
            }
            qInfo() << "[Mission] REQUEST seq =" << seq << "-> sending item";
            sendItem(seq);
            if (seq == m_currentSeq) {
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
            qInfo() << "[Mission] upload ACK type =" << ack.type
                    << "(0 = ACCEPTED)";
            if (ack.type == MAV_MISSION_ACCEPTED) {
                finishSuccess(QStringLiteral("任务已上传 %1 个航点")
                                  .arg(m_items.size() - 1));
            } else {
                finishFailure(QStringLiteral("任务上传被飞控拒绝：%1")
                                  .arg(missionAckText(ack.type)));
            }
        }
    }
}

void MissionControl::handleDownloadMessage(const mavlink_message_t &message)
{
    if (message.msgid == MAVLINK_MSG_ID_MISSION_COUNT) {
        mavlink_mission_count_t count{};
        mavlink_msg_mission_count_decode(&message, &count);
        m_downloadTotal = count.count;
        m_downloadSeq = 0;
        m_downloaded.clear();
        m_retries = 0;
        if (m_downloadTotal == 0) {
            finishDownloadSuccess(QStringLiteral("飞控任务为空"),
                                  QVariantList());
            return;
        }
        m_statusText = QStringLiteral("开始下载任务：飞控共 %1 项")
                           .arg(m_downloadTotal);
        sendRequestInt(0);
        emit stateChanged();
        return;
    }

    if (message.msgid == MAVLINK_MSG_ID_MISSION_ITEM_INT
        || message.msgid == MAVLINK_MSG_ID_MISSION_ITEM) {
        MissionItemRecord item{};
        if (message.msgid == MAVLINK_MSG_ID_MISSION_ITEM_INT) {
            mavlink_mission_item_int_t raw{};
            mavlink_msg_mission_item_int_decode(&message, &raw);
            if (raw.seq != m_downloadSeq) {
                return;
            }
            item.command = raw.command;
            item.param1 = raw.param1;
            item.param2 = raw.param2;
            item.param3 = raw.param3;
            item.param4 = raw.param4;
            item.x = raw.x;
            item.y = raw.y;
            item.z = raw.z;
        } else {
            mavlink_mission_item_t raw{};
            mavlink_msg_mission_item_decode(&message, &raw);
            if (raw.seq != m_downloadSeq) {
                return;
            }
            item.command = raw.command;
            item.param1 = raw.param1;
            item.param2 = raw.param2;
            item.param3 = raw.param3;
            item.param4 = raw.param4;
            item.x = static_cast<int32_t>(qRound64(raw.x * 1e7));
            item.y = static_cast<int32_t>(qRound64(raw.y * 1e7));
            item.z = raw.z;
        }
        m_downloaded.append(item);
        ++m_downloadSeq;
        m_progressReceived = m_downloadSeq;
        m_retries = 0;
        if (m_downloadSeq >= m_downloadTotal) {
            // 收齐：下载方向的 MISSION_ACK 由 GCS 发出（MAVLink 协议方向），
            // ArduPilot 在最后一项后不会主动补发 ACK——旧实现等它，必然
            // 2 秒超时把一次完整下载判成失败（2026-11-13 机群实测）。
            // 回 ACK 结束飞控侧会话，随即以实收内容收口。
            sendDownloadAck();
            finishDownloadAccepted();
        } else {
            sendRequestInt(static_cast<uint16_t>(m_downloadSeq));
        }
        emit stateChanged();
        return;
    }

    if (message.msgid == MAVLINK_MSG_ID_MISSION_ACK) {
        mavlink_mission_ack_t ack{};
        mavlink_msg_mission_ack_decode(&message, &ack);
        if (ack.type == MAV_MISSION_ACCEPTED) {
            // 兼容分支：少数固件（/部分版本）会在最后一项后主动补发 ACK，
            // 可能早于 COUNT 声明数量。以实际收到的为准收口，语义同协议
            // 允许的"飞控侧提前结束"。
            finishDownloadAccepted();
        } else {
            finishFailure(QStringLiteral("任务下载被飞控拒绝：%1")
                              .arg(missionAckText(ack.type)));
        }
    }
}

// 收齐后回 MISSION_ACK：结束飞控侧的下载会话（不做为失败判据——数据
// 已在本地，发送失败只影响飞控侧清理，下一次下载会重建会话）。
void MissionControl::sendDownloadAck()
{
    mavlink_message_t message{};
    mavlink_msg_mission_ack_pack(255, 190, &message, m_targetSysid,
                                 m_targetComponent, MAV_MISSION_ACCEPTED,
                                 MAV_MISSION_TYPE_MISSION);
    if (m_registry && m_registry->linkForSysid(m_targetSysid))
        m_registry->sendToSysid(m_targetSysid, message);
}

// 以已收到的任务项收口：剥 home 后组装载荷；实际数量少于 COUNT 声明时
// 在状态文本明示差异（不静默冒充完整，也不武断判失败）。
void MissionControl::finishDownloadAccepted()
{
    QVariantList waypoints;
    for (int i = 1; i < m_downloaded.size(); ++i) {
        const MissionItemRecord &item = m_downloaded.at(i);
        QVariantMap wp;
        wp.insert(QStringLiteral("cmd"), item.command);
        wp.insert(QStringLiteral("lat"), item.x / 1e7);
        wp.insert(QStringLiteral("lon"), item.y / 1e7);
        wp.insert(QStringLiteral("alt"), static_cast<double>(item.z));
        waypoints.append(wp);
    }
    QString message = QStringLiteral("任务已下载 %1 个航点")
                          .arg(waypoints.size());
    if (m_downloadSeq < m_downloadTotal) {
        message += QStringLiteral(
            "（飞控报告 %1 项，实际接收 %2 项，数据可能不完整）")
            .arg(m_downloadTotal).arg(m_downloadSeq);
    }
    finishDownloadSuccess(message, waypoints);
}

void MissionControl::cancelTransfer()
{
    if (!m_busy) {
        return;
    }
    QString text;
    switch (m_direction) {
    case Direction::Download:
        text = QStringLiteral("任务下载已取消（已收 %1/%2 项）")
                   .arg(m_downloadSeq).arg(m_downloadTotal);
        break;
    case Direction::Clear:
        text = QStringLiteral("任务清除已取消");
        break;
    case Direction::Command:
        text = QStringLiteral("任务命令已取消");
        break;
    default:
        text = QStringLiteral("任务上传已取消（已发送 %1/%2 项）")
                   .arg(m_progressSent).arg(m_progressTotal);
        break;
    }
    finishFailure(text);
}

void MissionControl::onLinksChanged()
{
    if (m_busy) {
        MavlinkLink *l = m_registry
            ? m_registry->linkForSysid(m_targetSysid) : nullptr;
        if (!l || l->linkState() != MavlinkLink::Connected) {
            QString message;
            switch (m_direction) {
            case Direction::Download:
                message = QStringLiteral("MAVLink 链路丢失，任务下载未完成");
                break;
            case Direction::Clear:
                message = QStringLiteral("MAVLink 链路丢失，任务清除未完成");
                break;
            case Direction::Command:
                message = QStringLiteral("MAVLink 链路丢失，任务命令未完成");
                break;
            default:
                message = QStringLiteral("MAVLink 链路丢失，任务上传未完成");
                break;
            }
            finishFailure(message);
        } else {
            emit stateChanged();
        }
    } else {
        emit stateChanged();
    }
}

void MissionControl::onTimeout()
{
    if (!m_busy) {
        return;
    }
    if (m_direction == Direction::Download) {
        onDownloadTimeout();
        return;
    }
    if (m_direction == Direction::Clear || m_direction == Direction::Command) {
        finishFailure(QStringLiteral("任务命令：飞控未确认，等待超时"));
        return;
    }
    ++m_retries;
    if (m_retries > m_maxRetries) {
        finishFailure(QStringLiteral("任务上传：飞控未确认，已重试 %1 次")
                          .arg(m_maxRetries));
        return;
    }
    if (m_currentSeq == 0) {
        sendMissionCount();
    } else {
        sendItem(static_cast<uint16_t>(m_currentSeq - 1));
    }
}

void MissionControl::onDownloadTimeout()
{
    ++m_retries;
    if (m_retries > m_maxRetries) {
        finishFailure(QStringLiteral("任务下载：飞控未响应，已重试 %1 次")
                          .arg(m_maxRetries));
        return;
    }
    if (m_downloadTotal == 0) {
        sendRequestList();
    } else {
        sendRequestInt(static_cast<uint16_t>(m_downloadSeq));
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
    m_direction = Direction::None;
    m_progressSent = m_progressTotal;
    m_statusText = message;
    // 多机任务分配：无论成败都要发信号，QML 串行队列靠它推进下一架
    const int fleetSysid = m_fleetUploadSysid;
    m_fleetUploadSysid = 0;
    emit stateChanged();
    if (fleetSysid > 0)
        emit fleetMissionUploaded(fleetSysid, true, message);
}

void MissionControl::finishFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    switch (m_direction) {
    case Direction::Download:
        m_downloadState = DownloadFailed;
        break;
    case Direction::Clear:
    case Direction::Command:
        m_commandState = CommandFailed;
        break;
    default:
        m_uploadState = Failed;
        break;
    }
    m_direction = Direction::None;
    m_statusText = message;
    // 失败/取消一律清机群扫描上下文：否则下一次"从飞控下载"成功后
    // 仍会错走 fleetMissionReceived 分支（本地航线不会被刷新）
    m_fleetScanSysid = 0;
    const int fleetSysid = m_fleetUploadSysid;
    m_fleetUploadSysid = 0;
    emit stateChanged();
    if (fleetSysid > 0)
        emit fleetMissionUploaded(fleetSysid, false, message);
}

void MissionControl::finishCommandSuccess()
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_commandState = CommandSucceeded;
    m_direction = Direction::None;
    m_statusText = m_commandSuccessText;
    emit stateChanged();
}

void MissionControl::finishDownloadSuccess(const QString &message,
                                           const QVariantList &waypoints)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_downloadState = DownloadSucceeded;
    m_direction = Direction::None;
    m_statusText = message;
    const int fleetSysid = m_fleetScanSysid;
    m_fleetScanSysid = 0;
    emit stateChanged();
    // 机群扫描分流：走独立信号，绝不触发"覆盖本地航线"的主流程
    if (fleetSysid > 0)
        emit fleetMissionReceived(fleetSysid, waypoints);
    else
        emit missionDownloaded(waypoints);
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
