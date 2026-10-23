#include "compasscalibration.h"

#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"

#include <QDebug>

CompassCalibration::CompassCalibration(MavlinkLink *link,
                                       VehicleRegistry *registry,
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
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &CompassCalibration::onTimeout);

    if (m_link) {
        connect(m_link, &MavlinkLink::messageReceived,
                this, &CompassCalibration::handleMessage);
        connect(m_link, &MavlinkLink::linkStateChanged,
                this, &CompassCalibration::onLinkStateChanged);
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

bool CompassCalibration::canControl() const
{
    return m_enabled && m_link && m_link->linkState() == MavlinkLink::Connected;
}

QString CompassCalibration::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用，仅限 SITL：请设置 PLANMAP_SITL_CONTROLS=1");
    }
    if (!m_link || m_link->linkState() != MavlinkLink::Connected) {
        return QStringLiteral("MAVLink 链路未就绪");
    }
    return QString();
}

void CompassCalibration::setAckTimeoutMs(int timeoutMs)
{
    m_ackTimeoutMs = timeoutMs;
}

void CompassCalibration::setCalTimeoutMs(int timeoutMs)
{
    m_calTimeoutMs = timeoutMs;
}

bool CompassCalibration::startCalibration()
{
    // mask=0：全部罗盘；retry=1：失败自动重试；autosave=0：完成后需人工确认
    return sendCommandLong(QStringLiteral("开始罗盘校准"), MAV_CMD_DO_START_MAG_CAL,
                           0.0f, 1.0f, 0.0f);
}

bool CompassCalibration::acceptCalibration()
{
    // mask=0：全部罗盘
    return sendCommandLong(QStringLiteral("接受罗盘校准"), MAV_CMD_DO_ACCEPT_MAG_CAL,
                           0.0f);
}

bool CompassCalibration::cancelCalibration()
{
    // mask=0：全部罗盘
    return sendCommandLong(QStringLiteral("取消罗盘校准"), MAV_CMD_DO_CANCEL_MAG_CAL,
                           0.0f);
}

void CompassCalibration::clearStatus()
{
    if (m_busy) {
        return;
    }
    m_statusCode = Idle;
    m_calStatus = 0;
    m_progressPct = 0;
    m_fitness = 0.0;
    m_lastReportText.clear();
    m_statusText = canControl()
        ? QStringLiteral("就绪")
        : blockReason();
    emit stateChanged();
}

bool CompassCalibration::ensureReady()
{
    if (!m_enabled) {
        finishFailure(QStringLiteral("控制功能未启用，仅限 SITL：请设置 PLANMAP_SITL_CONTROLS=1"));
        return false;
    }
    if (!m_link || m_link->linkState() != MavlinkLink::Connected) {
        finishFailure(QStringLiteral("MAVLink 链路未就绪"));
        return false;
    }
    if (m_busy) {
        finishFailure(QStringLiteral("有命令在途，请稍候"));
        return false;
    }
    VehicleState *vehicle = m_registry ? m_registry->current() : nullptr;
    if (!vehicle || vehicle->sysid() <= 0) {
        finishFailure(QStringLiteral("未选中目标飞机"));
        return false;
    }
    return true;
}

bool CompassCalibration::sendCommandLong(const QString &label, uint16_t command,
                                         float p1, float p2, float p3,
                                         float p4, float p5, float p6,
                                         float p7)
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
    if (!m_link->sendMessage(message)) {
        m_lastCommand = label;
        finishFailure(QStringLiteral("%1：MAVLink 报文发送失败").arg(label));
        return false;
    }
    beginPending(label, command);
    return true;
}

void CompassCalibration::watchCurrentVehicle()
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
        this, &CompassCalibration::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &CompassCalibration::stateChanged));
}

void CompassCalibration::beginPending(const QString &label, uint16_t command)
{
    m_busy = true;
    m_pendingCommand = command;
    m_lastCommand = label;
    m_statusCode = Pending;
    m_statusText = QStringLiteral("已发送：%1，等待飞控确认").arg(label);
    m_timeoutTimer.setInterval(m_ackTimeoutMs);
    m_timeoutTimer.start();
    emit stateChanged();
}

void CompassCalibration::finishSuccess(const QString &message)
{
    m_busy = false;
    m_calibrating = false;
    m_pendingCommand = 0;
    m_statusCode = Succeeded;
    m_statusText = message;
    m_timeoutTimer.stop();
    emit stateChanged();
}

void CompassCalibration::finishFailure(const QString &message)
{
    m_busy = false;
    m_calibrating = false;
    m_pendingCommand = 0;
    m_statusCode = Failed;
    m_statusText = message;
    m_timeoutTimer.stop();
    emit stateChanged();
}

QString CompassCalibration::calStatusText(uint8_t status) const
{
    switch (status) {
    case MAG_CAL_NOT_STARTED:           return QStringLiteral("未开始");
    case MAG_CAL_WAITING_TO_START:      return QStringLiteral("等待开始");
    case MAG_CAL_RUNNING_STEP_ONE:      return QStringLiteral("步骤一进行中");
    case MAG_CAL_RUNNING_STEP_TWO:      return QStringLiteral("步骤二进行中");
    case MAG_CAL_SUCCESS:               return QStringLiteral("成功");
    case MAG_CAL_FAILED:                return QStringLiteral("失败");
    case MAG_CAL_FAILED_ORIENTATION:    return QStringLiteral("失败：姿态超差");
    case MAG_CAL_FAILED_RADIUS:         return QStringLiteral("失败：半径异常");
    case MAG_CAL_FAILED_OFFSETS:        return QStringLiteral("失败：偏移过大");
    case MAG_CAL_FAILED_DIAG_SCALING:   return QStringLiteral("失败：缩放越界");
    case MAG_CAL_FAILED_RESIDUALS_HIGH: return QStringLiteral("失败：残差过高");
    default:                            return QStringLiteral("未知状态(%1)").arg(status);
    }
}

QString CompassCalibration::commandResultText(uint8_t result) const
{
    switch (result) {
    case MAV_RESULT_ACCEPTED:           return QStringLiteral("已接受");
    case MAV_RESULT_TEMPORARILY_REJECTED: return QStringLiteral("暂时拒绝");
    case MAV_RESULT_DENIED:             return QStringLiteral("被拒绝");
    case MAV_RESULT_UNSUPPORTED:        return QStringLiteral("不支持");
    case MAV_RESULT_FAILED:             return QStringLiteral("执行失败");
    case MAV_RESULT_IN_PROGRESS:        return QStringLiteral("执行中");
    default:                            return QStringLiteral("未知结果(%1)").arg(result);
    }
}

void CompassCalibration::handleMessage(const mavlink_message_t &message)
{
    // 只处理来自目标飞机的报文（多机场景防串扰）
    if (message.sysid != m_targetSysid) {
        return;
    }

    switch (message.msgid) {
    case MAVLINK_MSG_ID_COMMAND_ACK: {
        mavlink_command_ack_t ack{};
        mavlink_msg_command_ack_decode(&message, &ack);
        if (ack.command != m_pendingCommand) {
            return;
        }
        if (ack.result == MAV_RESULT_ACCEPTED) {
            // 命令被接受；如果是 START，进入校准中状态，等 PROGRESS 驱动
            if (m_pendingCommand == MAV_CMD_DO_START_MAG_CAL) {
                m_busy = false;
                m_calibrating = true;
                m_statusCode = Calibrating;
                m_statusText = QStringLiteral("校准进行中，请旋转飞机各轴");
                m_timeoutTimer.setInterval(m_calTimeoutMs);
                m_timeoutTimer.start();
            } else if (m_pendingCommand == MAV_CMD_DO_ACCEPT_MAG_CAL) {
                finishSuccess(QStringLiteral("校准结果已接受并保存"));
            } else if (m_pendingCommand == MAV_CMD_DO_CANCEL_MAG_CAL) {
                finishSuccess(QStringLiteral("校准已取消"));
            }
        } else if (ack.result == MAV_RESULT_IN_PROGRESS) {
            // 仍在执行，延长超时
            m_timeoutTimer.start();
        } else {
            finishFailure(QStringLiteral("%1：%2")
                              .arg(m_lastCommand, commandResultText(ack.result)));
        }
        emit stateChanged();
        break;
    }

    case MAVLINK_MSG_ID_MAG_CAL_PROGRESS: {
        mavlink_mag_cal_progress_t progress{};
        mavlink_msg_mag_cal_progress_decode(&message, &progress);
        // 只关心第一个罗盘的状态（mask 通常全选，进度按 compass_id=0 展示）
        if (progress.compass_id != 0) {
            return;
        }
        m_calStatus = progress.cal_status;
        m_progressPct = progress.completion_pct;

        if (progress.cal_status == MAG_CAL_RUNNING_STEP_ONE
            || progress.cal_status == MAG_CAL_RUNNING_STEP_TWO) {
            m_calibrating = true;
            m_statusCode = Calibrating;
            m_statusText = QStringLiteral("%1 · %2%")
                               .arg(calStatusText(progress.cal_status))
                               .arg(progress.completion_pct);
            m_timeoutTimer.start(); // 收到进度即续命
        } else if (progress.cal_status == MAG_CAL_SUCCESS) {
            // 校准成功，等待用户接受（REPORT 通常在 ACCEPT 后到）
            m_statusText = QStringLiteral("校准成功，质量系数待接受后显示");
        } else if (progress.cal_status >= MAG_CAL_FAILED) {
            finishFailure(QStringLiteral("校准失败：%1")
                              .arg(calStatusText(progress.cal_status)));
        }
        emit stateChanged();
        break;
    }

    case MAVLINK_MSG_ID_MAG_CAL_REPORT: {
        mavlink_mag_cal_report_t report{};
        mavlink_msg_mag_cal_report_decode(&message, &report);
        if (report.compass_id != 0) {
            return;
        }
        m_fitness = report.fitness;
        m_lastReportText = QStringLiteral(
            "质量 %1 · 偏移(%2, %3, %4) · %5")
            .arg(report.fitness, 0, 'f', 2)
            .arg(report.ofs_x, 0, 'f', 1)
            .arg(report.ofs_y, 0, 'f', 1)
            .arg(report.ofs_z, 0, 'f', 1)
            .arg(report.autosaved ? QStringLiteral("已自动保存")
                                  : QStringLiteral("待人工接受"));

        // 如果 REPORT 到达且我们处于 Calibrating，说明飞控已自动完成
        if (m_calibrating && report.autosaved) {
            finishSuccess(QStringLiteral("校准完成：%1").arg(m_lastReportText));
        } else if (m_calibrating && report.cal_status == MAG_CAL_FAILED) {
            finishFailure(QStringLiteral("校准失败：%1").arg(m_lastReportText));
        } else if (!m_calibrating && !m_busy) {
            // 非校准态收到 REPORT（例如飞控重启后主动上报），只更新显示
            emit stateChanged();
        }
        break;
    }

    default:
        break;
    }
}

void CompassCalibration::onLinkStateChanged(MavlinkLink::LinkState state)
{
    if (state != MavlinkLink::Connected) {
        if (m_busy || m_calibrating) {
            finishFailure(QStringLiteral("链路断开，校准中止"));
        }
        m_calibrating = false;
        m_calStatus = 0;
        m_progressPct = 0;
        m_fitness = 0.0;
        m_lastReportText.clear();
        if (!m_busy) {
            m_statusText = blockReason();
        }
        emit stateChanged();
    } else if (m_statusCode == Idle && m_statusText.isEmpty()) {
        m_statusText = QStringLiteral("就绪");
        emit stateChanged();
    }
}

void CompassCalibration::onTimeout()
{
    if (m_calibrating) {
        finishFailure(QStringLiteral("校准超时（%1秒无进度更新）")
                          .arg(m_calTimeoutMs / 1000));
    } else {
        finishFailure(QStringLiteral("%1：飞控未确认（超时）").arg(m_lastCommand));
    }
}
