#include "parametercontrol.h"

#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"
#include "../link/mavlinklink.h"

#include <QHash>
#include <cstring>

namespace {

// param_id 定长 16 字节（含终止 0）：名称最长 15 字符
constexpr int kMaxParamNameLength = 15;

// ArduPilot 值经 float 通道（约 7 位有效数字），写后回读用相对容差判定
bool valueMatches(double actual, double expected)
{
    return qAbs(actual - expected)
        <= 1e-4 * qMax(1.0, qAbs(expected));
}

QByteArray paramIdBytes(const QString &name)
{
    QByteArray id = name.toLatin1();
    if (id.size() > kMaxParamNameLength) {
        id.truncate(kMaxParamNameLength);
    }
    return id;
}

// 生成代码内固定执行 mav_array_memcpy(packet.param_id, id, 16)：
// 直接传临时 QByteArray::constData() 时短名（如 "AHRS"，4 字节）会从
// 堆块多读最多 12 字节——堆越界读（ASan 必报）。用零初始化定长数组承载
void fillParamId(const QString &name, char (&out)[16])
{
    const QByteArray id = name.toLatin1();
    memset(out, 0, sizeof(out));
    const int n = qMin<int>(id.size(), kMaxParamNameLength);
    memcpy(out, id.constData(), static_cast<size_t>(n));
}

QString paramIdFromWire(const char *id)
{
    return QString::fromLatin1(id, static_cast<int>(qstrnlen(id, 16)))
        .trimmed();
}

} // namespace

ParameterControl::ParameterControl(LinkManager *links, VehicleRegistry *registry,
                                   bool enabled, QObject *parent)
    : QObject(parent)
    , m_links(links)
    , m_registry(registry)
    , m_enabled(enabled)
{
    m_statusText = enabled
        ? QStringLiteral("等待 MAVLink 链路")
        : QStringLiteral("控制功能未启用，仅限 SITL：请设置 PLANMAP_SITL_CONTROLS=1");
    m_quietTimer.setSingleShot(true);
    m_quietTimer.setInterval(m_quietTimeoutMs);
    connect(&m_quietTimer, &QTimer::timeout,
            this, &ParameterControl::onQuietTimeout);
    m_timeoutTimer.setSingleShot(true);
    m_timeoutTimer.setInterval(m_stepTimeoutMs);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &ParameterControl::onStepTimeout);

    if (m_links) {
        // 多链路聚合报文流：控制类只关心报文内容，不关心来源链路
        connect(m_links, &LinkManager::messageReceived,
                this, [this](const mavlink_message_t &msg, MavlinkLink *) {
            handleMessage(msg);
        });
        connect(m_links, &LinkManager::linkStatesChanged,
                this, &ParameterControl::onLinksChanged);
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

bool ParameterControl::canControl() const
{
    return blockReason().isEmpty();
}

QString ParameterControl::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用，仅限 SITL");
    }
    if (m_busy) {
        return QStringLiteral("参数传输仍在进行中");
    }
    // 双层链路判定（路线 B）：聚合级（无 sysid 依赖，恢复单链路时代的
    // 首查语义）→ 目标机绑定级（需 current 的 sysid，后置）。旧实现只有
    // 绑定级却报聚合级文案"MAVLink 链路未连接"，操作员无法区分
    // "整条链路断了"与"目标机绑定链路断了"（2026-10-27 评审 R4 同构）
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

void ParameterControl::setQuietTimeoutMs(int timeoutMs)
{
    m_quietTimeoutMs = qMax(1, timeoutMs);
    m_quietTimer.setInterval(m_quietTimeoutMs);
}

void ParameterControl::setStepTimeoutMs(int timeoutMs)
{
    m_stepTimeoutMs = qMax(1, timeoutMs);
    m_timeoutTimer.setInterval(m_stepTimeoutMs);
}

bool ParameterControl::selectTargetVehicle()
{
    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle) {
        return false;
    }
    m_targetSysid = static_cast<quint8>(vehicle->sysid());
    m_targetComponent = static_cast<quint8>(
        vehicle->componentId() > 0 ? vehicle->componentId() : 1);
    return true;
}

bool ParameterControl::requestAll()
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        // busy 冲突：只拒绝本次请求，绝不能停进行中操作的定时器
        //（quietTimer/timeoutTimer 被杀会让进行中的 bulk/单条操作永远
        // 停在半途）。非 busy 时 timer 均未跑，统一收口等价且一致。
        if (m_busy) {
            m_statusText = reason;
            emit stateChanged();
            return false;
        }
        finishBulkFailure(reason);
        return false;
    }
    if (!selectTargetVehicle()) {
        // 与 blockReason 的门禁条件冗余，防将来门禁放宽后拿空目标发包
        finishBulkFailure(QStringLiteral("没有当前飞机"));
        return false;
    }

    m_progressReceived = 0;
    m_bulkTotal = 0;
    m_busy = true;
    m_direction = Direction::BulkRead;
    m_bulkState = BulkReading;
    m_statusText = QStringLiteral("开始读取全部参数");
    emit stateChanged();

    mavlink_message_t message{};
    mavlink_msg_param_request_list_pack(
        255, 190, &message, m_targetSysid, m_targetComponent);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishBulkFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishBulkFailure(QStringLiteral("参数读取：MAVLink 报文发送失败"));
        return false;
    }
    m_quietTimer.start();
    return true;
}

bool ParameterControl::requestRead(const QString &name)
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        // busy 冲突：只拒绝本次请求，不碰进行中操作的定时器/状态机
        if (m_busy) {
            m_statusText = reason;
            emit stateChanged();
            return false;
        }
        finishSingleFailure(reason);
        return false;
    }
    if (!selectTargetVehicle()) {
        finishSingleFailure(QStringLiteral("没有当前飞机"));
        return false;
    }

    // 超长名截断到线上宽度（15 字符），不整条拒绝 —— 与发送侧
    // paramIdBytes / 写入侧 setParam 同一规则。后续回包匹配、缓存
    // 查询全部用线上名，否则飞控回的截断名对不上原始名会超时。
    const QString wireName = QString::fromLatin1(paramIdBytes(name));

    m_pendingName = wireName;
    m_stepRetries = 0;
    m_busy = true;
    m_direction = Direction::ReadOne;
    m_singleState = SinglePending;
    m_statusText = QStringLiteral("正在读取参数 %1").arg(wireName);
    emit stateChanged();

    sendRequestRead(wireName);
    return true;
}

bool ParameterControl::setParam(const QString &name, double value)
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        // busy 冲突：只拒绝本次请求，不碰进行中操作的定时器/状态机
        if (m_busy) {
            m_statusText = reason;
            emit stateChanged();
            return false;
        }
        finishSingleFailure(reason);
        return false;
    }
    if (!qIsFinite(value)) {
        // QML 端 parseFloat 对非法输入回 NaN/Inf：不能把非有限数发给飞控
        finishSingleFailure(QStringLiteral("参数值无效（非有限数）"));
        return false;
    }
    if (!selectTargetVehicle()) {
        finishSingleFailure(QStringLiteral("没有当前飞机"));
        return false;
    }

    // 与 requestRead 同一规则：超长名截断到线上宽度（15 字符），
    // 不整条拒绝。缓存查询 / 回包匹配 / 发送全部用线上名。
    const QString wireName = QString::fromLatin1(paramIdBytes(name));

    // 类型：缓存里有用缓存的，否则默认 REAL32（ArduPilot 值经 float 通道）
    uint8_t type = MAV_PARAM_TYPE_REAL32;
    if (m_params.contains(wireName)) {
        type = m_params.value(wireName).type;
    }

    m_pendingName = wireName;
    m_pendingValue = value;
    m_pendingType = type;
    m_stepRetries = 0;
    m_busy = true;
    m_direction = Direction::WriteOne;
    m_singleState = SinglePending;
    m_statusText = QStringLiteral("正在写入参数 %1").arg(wireName);
    emit stateChanged();

    sendParamSet(wireName, value, type);
    return true;
}

QVariantList ParameterControl::paramList(const QString &filter) const
{
    QStringList names = m_params.keys();
    std::sort(names.begin(), names.end());
    QVariantList result;
    for (const QString &name : names) {
        if (!filter.isEmpty()
            && !name.contains(filter, Qt::CaseInsensitive)) {
            continue;
        }
        const ParamRecord &record = m_params.value(name);
        QVariantMap item;
        item.insert(QStringLiteral("name"), name);
        item.insert(QStringLiteral("value"), record.value);
        item.insert(QStringLiteral("type"), record.type);
        result.append(item);
    }
    return result;
}

double ParameterControl::paramValue(const QString &name) const
{
    return m_params.contains(name) ? m_params.value(name).value : 0.0;
}

void ParameterControl::storeParam(const QString &name, double value,
                                  uint8_t type)
{
    const bool changed = !m_params.contains(name)
        || !valueMatches(m_params.value(name).value, value);
    m_params.insert(name, ParamRecord{value, type});
    if (changed) {
        emit paramValueChanged(name);
    }
}

void ParameterControl::sendRequestRead(const QString &name)
{
    char paramId[16];
    fillParamId(name, paramId);
    mavlink_message_t message{};
    mavlink_msg_param_request_read_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, paramId, -1);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishSingleFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishSingleFailure(QStringLiteral("参数读取：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

void ParameterControl::sendParamSet(const QString &name, double value,
                                    uint8_t type)
{
    char paramId[16];
    fillParamId(name, paramId);
    mavlink_message_t message{};
    mavlink_msg_param_set_pack(
        255, 190, &message,
        m_targetSysid, m_targetComponent, paramId,
        static_cast<float>(value), type);
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishSingleFailure(QStringLiteral("目标机链路未连接"));
        return;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        finishSingleFailure(QStringLiteral("参数写入：MAVLink 报文发送失败"));
        return;
    }
    m_timeoutTimer.start();
}

// 入站：只认 PARAM_VALUE。bulk 靠静默判完成；单条读/写靠名称匹配收口。
void ParameterControl::handleMessage(const mavlink_message_t &message)
{
    if (!m_busy
        || message.msgid != MAVLINK_MSG_ID_PARAM_VALUE
        || message.sysid != m_targetSysid
        || message.compid != m_targetComponent) {
        return;
    }

    mavlink_param_value_t value{};
    mavlink_msg_param_value_decode(&message, &value);
    const QString name = paramIdFromWire(value.param_id);

    if (m_direction == Direction::BulkRead) {
        storeParam(name, value.param_value, value.param_type);
        ++m_progressReceived;
        // param_count 是飞控报告的参数总数：静默判完成无法区分
        // "全部收齐"与"流中途断"，完成时靠它与收到数对比暴露不完整
        if (value.param_count > m_bulkTotal) {
            m_bulkTotal = value.param_count;
        }
        m_statusText = QStringLiteral("读取参数 %1").arg(name);
        emit stateChanged();
        m_quietTimer.start();   // 静默判完成：每收到一值重启
        return;
    }

    if (name != m_pendingName) {
        return;   // 非等待中的参数：忽略（bulk 之外的流式噪音）
    }

    if (m_direction == Direction::ReadOne) {
        storeParam(name, value.param_value, value.param_type);
        finishSingleSuccess();
        return;
    }

    if (m_direction == Direction::WriteOne) {
        if (!valueMatches(value.param_value, m_pendingValue)) {
            finishSingleFailure(QStringLiteral(
                "参数 %1 写入失败：回读 %2 不符期望 %3")
                .arg(name)
                .arg(value.param_value, 0, 'g', 7)
                .arg(m_pendingValue, 0, 'g', 7));
            return;
        }
        storeParam(name, value.param_value, value.param_type);
        finishSingleSuccess();
    }
}

void ParameterControl::onLinksChanged()
{
    if (m_busy) {
        MavlinkLink *l = m_registry
            ? m_registry->linkForSysid(m_targetSysid) : nullptr;
        if (!l || l->linkState() != MavlinkLink::Connected) {
            if (m_direction == Direction::BulkRead) {
                finishBulkFailure(QStringLiteral(
                    "MAVLink 链路丢失，参数读取未完成"));
            } else {
                finishSingleFailure(QStringLiteral(
                    "MAVLink 链路丢失，参数操作未完成"));
            }
        } else {
            emit stateChanged();
        }
    } else {
        emit stateChanged();
    }
}

void ParameterControl::onQuietTimeout()
{
    if (!m_busy || m_direction != Direction::BulkRead) {
        return;
    }
    // 静默超时 = 飞控流式列表结束 → 全部收齐 → 成功
    finishBulkSuccess();
}

void ParameterControl::onStepTimeout()
{
    if (!m_busy
        || (m_direction != Direction::ReadOne
            && m_direction != Direction::WriteOne)) {
        return;
    }
    // M6（2026-10-26 评审）：窄带数传首包丢失概率不低——各补 2 次重发。
    // PARAM_REQUEST_READ / PARAM_SET 均幂等（读无副作用、写值固定且回读
    // 校验），重发安全；重试耗尽才收口
    if (m_stepRetries < kMaxStepRetries) {
        ++m_stepRetries;
        m_statusText = QStringLiteral("参数 %1：未确认，第 %2 次重发")
                           .arg(m_pendingName).arg(m_stepRetries);
        emit stateChanged();
        if (m_direction == Direction::ReadOne) {
            sendRequestRead(m_pendingName);   // 内部重启 timeoutTimer
        } else {
            sendParamSet(m_pendingName, m_pendingValue, m_pendingType);
        }
        return;
    }
    finishSingleFailure(QStringLiteral(
        "参数 %1：飞控未确认，等待超时").arg(m_pendingName));
}

void ParameterControl::finishBulkSuccess()
{
    m_quietTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_bulkState = BulkSucceeded;
    m_statusText = m_bulkTotal > m_progressReceived
        ? QStringLiteral("已读取 %1 项 / 飞控共 %2 项 —— 流不完整，建议重读")
              .arg(m_progressReceived).arg(m_bulkTotal)
        : QStringLiteral("已读取 %1 项参数").arg(m_progressReceived);
    emit stateChanged();
}

void ParameterControl::finishBulkFailure(const QString &message)
{
    m_quietTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_bulkState = BulkFailed;
    m_statusText = message;
    emit stateChanged();
}

void ParameterControl::finishSingleSuccess()
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_singleState = SingleSucceeded;
    m_statusText = QStringLiteral("参数 %1 已确认").arg(m_pendingName);
    emit stateChanged();
}

void ParameterControl::finishSingleFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_singleState = SingleFailed;
    m_statusText = message;
    emit stateChanged();
}

void ParameterControl::watchCurrentVehicle()
{
    for (const QMetaObject::Connection &connection : m_vehicleConnections) {
        disconnect(connection);
    }
    m_vehicleConnections.clear();

    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle) {
        // current 被清空（如飞机失联被回收）不立即丢缓存：短暂静默后
        // 同一架飞机回来是常见场景（换电池/重启飞控）。真正切机由
        // 下一次占用 current 时的 sysid 变化判定。
        // 但进行中的传输必须中止（排查轮 C1）：目标机已从 registry 消失，
        // bulk 的静默判完成会误报"读取成功"（回包永远不会来），单条则
        // 空等超时还报出误导性文案。缓存保留——同机回来仍可续用。
        if (m_busy) {
            if (m_direction == Direction::BulkRead) {
                finishBulkFailure(QStringLiteral("当前飞机已离线，参数读取中止"));
            } else {
                finishSingleFailure(QStringLiteral("当前飞机已离线，参数操作中止"));
            }
        }
        return;
    }
    const int sysid = vehicle->sysid();
    if (m_watchedSysid != -1 && sysid != m_watchedSysid) {
        // 切机：参数缓存按飞机隔离（名称/类型/值都可能不同），
        // 旧缓存留着会显示并写入错误的飞机；进行中的传输目标已
        // 不是这架飞机，同样必须中止。
        if (m_busy) {
            if (m_direction == Direction::BulkRead) {
                finishBulkFailure(QStringLiteral("已切换飞机，参数读取中止"));
            } else {
                finishSingleFailure(QStringLiteral("已切换飞机，参数操作中止"));
            }
        }
        m_params.clear();
        m_statusText = QStringLiteral("已切换飞机，参数缓存已清空，请重新读取");
        emit stateChanged();
    }
    m_watchedSysid = sysid;
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatChanged,
        this, &ParameterControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &ParameterControl::stateChanged));
}
