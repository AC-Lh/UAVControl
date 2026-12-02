#include "compasscalibration.h"

#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"
#include "../link/mavlinklink.h"

#include <QDebug>

CompassCalibration::CompassCalibration(LinkManager *links,
                                       VehicleRegistry *registry,
                                       bool enabled, QObject *parent)
    : QObject(parent)
    , m_links(links)
    , m_registry(registry)
    , m_enabled(enabled)
{
    m_statusText = enabled
        ? QStringLiteral("等待 MAVLink 链路")
        : QStringLiteral("控制功能未启用");
    m_timeoutTimer.setSingleShot(true);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &CompassCalibration::onTimeout);

    if (m_links) {
        // 多链路聚合报文流：控制类只关心报文内容，不关心来源链路
        connect(m_links, &LinkManager::messageReceived,
                this, [this](const mavlink_message_t &msg, MavlinkLink *) {
            handleMessage(msg);
        });
        connect(m_links, &LinkManager::linkStatesChanged,
                this, &CompassCalibration::onLinksChanged);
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
    return blockReason().isEmpty();
}

QString CompassCalibration::blockReason() const
{
    if (!m_enabled) {
        return QStringLiteral("控制功能未启用");
    }
    // 双层链路判定（路线 B）：聚合级（无 sysid 依赖，恢复单链路时代的
    // 首查语义）→ 目标机绑定级（需 current 的 sysid，后置）。档位与文案
    // 同 FlightControl/MissionControl 四档同构（2026-10-27 评审 R4：
    // 旧实现只有绑定级且文案"MAVLink 链路未就绪"与姊妹类措辞漂移）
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

void CompassCalibration::setAcceptTimeoutMs(int timeoutMs)
{
    m_acceptTimeoutMs = timeoutMs;
}

bool CompassCalibration::startCalibration()
{
    // 待接受态守卫（R1）：上一轮结果未处理时不开新轮——旧实现此处无守卫，
    // 会叠加出一台"飞控在校准会话中"被 DENIED 的糊涂账
    if (m_statusCode == WaitingAccept && !m_busy) {
        finishFailure(QStringLiteral(
            "上一次校准结果待处理——请先「接受结果」或「取消校准」"));
        return false;
    }
    // 新一轮：清上一轮罗盘记录，聚合值与报告文本一并归零
    m_compasses.clear();
    m_fitness = 0.0;
    m_progressPct = 0;
    m_lastReportText.clear();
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
    m_compasses.clear();
    m_lastReportText.clear();
    m_statusText = canControl()
        ? QStringLiteral("就绪")
        : blockReason();
    emit stateChanged();
}

bool CompassCalibration::ensureReady()
{
    if (!m_enabled) {
        finishFailure(QStringLiteral("控制功能未启用"));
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
    // 链路判定需目标机 sysid（linkForSysid），故放在"未选中目标飞机"之后
    MavlinkLink *l = m_registry->linkForSysid(
        static_cast<quint8>(vehicle->sysid()));
    if (!l || l->linkState() != MavlinkLink::Connected) {
        finishFailure(QStringLiteral("MAVLink 链路未就绪"));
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
    // 路线 B：目标机绑定链路缺失时给明确文案（同 FlightControl）
    if (!m_registry->linkForSysid(m_targetSysid)) {
        finishFailure(QStringLiteral("目标机链路未连接"));
        return false;
    }
    if (!m_registry->sendToSysid(m_targetSysid, message)) {
        m_lastCommand = label;
        finishFailure(QStringLiteral("%1：MAVLink 报文发送失败").arg(label));
        return false;
    }
    // 保存报文供 ACK 超时重发；重发不能走 sendCommandLong（beginPending 后
    // ensureReady 会因 m_busy 拒绝），也绝不能重复触发校准动作——只在
    // 收不到任何 ACK 时补发，收到 IN_PROGRESS 后由 ACK 分支清空
    m_pendingMessage = message;
    m_hasPendingMessage = true;
    m_retries = 0;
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
    m_hasPendingMessage = false;
    m_retries = 0;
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
    m_hasPendingMessage = false;
    m_retries = 0;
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
    // 只处理来自目标飞机主组件的报文：sysid 防多机串扰；compid 防
    // 同机云台/相机等组件的 ACK/状态串扰状态机（2026-10-26 评审 R4）
    if (message.sysid != m_targetSysid
            || message.compid != m_targetComponent) {
        return;
    }

    switch (message.msgid) {
    case MAVLINK_MSG_ID_COMMAND_ACK: {
        mavlink_command_ack_t ack{};
        mavlink_msg_command_ack_decode(&message, &ack);
        if (ack.command != m_pendingCommand) {
            return;
        }
        // 收到任何 ACK 即停止重发（含 IN_PROGRESS：执行中再重发会重复触发）
        m_hasPendingMessage = false;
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
        // R2（2026-10-26 评审）：逐罗盘记录——fmuv3 多罗盘按 compass_id
        // 分发，只认 0 号会丢掉其余罗盘的失败信号
        CompassRecord &rec = m_compasses[progress.compass_id];
        rec.progressPct = progress.completion_pct;
        rec.calStatus = progress.cal_status;
        rebuildAggregates();

        if (progress.cal_status >= MAG_CAL_FAILED) {
            finishFailure(QStringLiteral("罗盘 %1 校准失败：%2")
                              .arg(progress.compass_id)
                              .arg(calStatusText(progress.cal_status)));
            break;
        }
        if (progress.cal_status == MAG_CAL_RUNNING_STEP_ONE
            || progress.cal_status == MAG_CAL_RUNNING_STEP_TWO) {
            // 待接受态又见 RUNNING（retry 重启/其余罗盘未完）：回校准态
            if (m_statusCode == WaitingAccept) {
                m_calibrating = true;
                m_statusCode = Calibrating;
            }
            if (!m_calibrating) {
                m_calibrating = true;
                m_statusCode = Calibrating;   // 防呆：START ACK 丢失但进度已来
            }
            m_statusText = QStringLiteral("%1 · %2%")
                               .arg(calStatusText(progress.cal_status))
                               .arg(m_progressPct);
            m_timeoutTimer.setInterval(m_calTimeoutMs);
            m_timeoutTimer.start();   // 收到进度即续命
        } else if (progress.cal_status == MAG_CAL_SUCCESS) {
            // 单罗盘完成：整体切换由 REPORT 或"已见罗盘全部 SUCCESS"驱动。
            // 提前全 SUCCESS 时进待接受（REPORT 随后补质量系数），后续
            // RUNNING PROGRESS 有上面的回校准态防呆
            bool allSuccess = !m_compasses.isEmpty();
            for (auto it = m_compasses.constBegin();
                 it != m_compasses.constEnd(); ++it) {
                if (it.value().calStatus != MAG_CAL_SUCCESS) {
                    allSuccess = false;
                    break;
                }
            }
            if (allSuccess && m_calibrating) {
                enterWaitingAccept();
            }
        }
        emit stateChanged();
        break;
    }

    case MAVLINK_MSG_ID_MAG_CAL_REPORT: {
        mavlink_mag_cal_report_t report{};
        mavlink_msg_mag_cal_report_decode(&message, &report);
        // R2：逐罗盘记录质量系数——单看 0 号会静默丢掉其余罗盘的失败报告
        CompassRecord &rec = m_compasses[report.compass_id];
        rec.fitness = report.fitness;
        rec.ofsX = report.ofs_x;
        rec.ofsY = report.ofs_y;
        rec.ofsZ = report.ofs_z;
        rec.calStatus = report.cal_status;
        rec.autosaved = report.autosaved;
        rec.reportReceived = true;
        rebuildAggregates();

        if (report.cal_status >= MAG_CAL_FAILED) {
            finishFailure(QStringLiteral("罗盘 %1 校准失败：%2（质量 %3）")
                              .arg(report.compass_id)
                              .arg(calStatusText(report.cal_status))
                              .arg(report.fitness, 0, 'f', 2));
            break;
        }
        if (report.cal_status == MAG_CAL_SUCCESS) {
            if (report.autosaved
                    && (m_calibrating || m_statusCode == WaitingAccept)) {
                // autosave 模式（个别固件配置）：飞控直接落盘，无需人工接受
                finishSuccess(QStringLiteral("校准完成：%1").arg(m_lastReportText));
            } else if (m_calibrating) {
                // 手动模式：校准成功 → 待接受。REPORT 在校准完成时即发
                //（旧注释"通常在 ACCEPT 后到"与 ArduPilot 实测行为不符，
                // 这是 R1 状态机卡死的根因之一）
                enterWaitingAccept();
            }
            // WaitingAccept 态的后续罗盘 REPORT：只刷新聚合展示（fitness
            // 实时变最差值）——旧实现在此分支静默，fitness 上不了屏
        }
        // 状态无关：REPORT 永远驱动展示刷新（R1：旧实现校准态不发
        // stateChanged，操作员看不到质量系数）
        emit stateChanged();
        break;
    }

    default:
        break;
    }
}

void CompassCalibration::enterWaitingAccept()
{
    // Calibrating → WaitingAccept（R1）：校准旋转阶段结束，解除校准窗、
    // 起接受窗——旧实现不清 calibrating 不停 timer，60s 校准窗把人工
    // 确认判成"校准超时"，操作员旋转飞机白做
    m_calibrating = false;
    m_statusCode = WaitingAccept;
    m_statusText = QStringLiteral(
        "校准成功，质量系数见下——点「接受结果」写入飞控");
    m_timeoutTimer.setInterval(m_acceptTimeoutMs);
    m_timeoutTimer.start();
    emit stateChanged();
}

void CompassCalibration::rebuildAggregates()
{
    // 聚合规则（R2）：任一罗盘失败取失败码（最慢态的最小值规则会掩盖
    // 失败）；否则取最慢非失败态；进度取最小；fitness 取最差；文本逐罗盘
    int failStatus = 0;
    int slowest = -1;
    int minPct = 100;
    double worstFitness = 0.0;
    QStringList parts;
    for (auto it = m_compasses.constBegin(); it != m_compasses.constEnd(); ++it) {
        const CompassRecord &rec = it.value();
        if (rec.calStatus >= MAG_CAL_FAILED) {
            if (failStatus == 0) {
                failStatus = rec.calStatus;
            }
        } else if (slowest < rec.calStatus) {
            slowest = rec.calStatus;
        }
        minPct = qMin(minPct, rec.progressPct);
        if (rec.reportReceived) {
            worstFitness = qMax(worstFitness, rec.fitness);
            parts.append(QStringLiteral("罗盘%1：质量 %2，偏移(%3, %4, %5)，%6")
                             .arg(it.key())
                             .arg(rec.fitness, 0, 'f', 2)
                             .arg(rec.ofsX, 0, 'f', 1)
                             .arg(rec.ofsY, 0, 'f', 1)
                             .arg(rec.ofsZ, 0, 'f', 1)
                             .arg(rec.autosaved
                                      ? QStringLiteral("已自动保存")
                                      : QStringLiteral("待人工接受")));
        }
    }
    m_calStatus = failStatus != 0
        ? failStatus
        : (slowest >= 0 ? slowest : 0);
    m_progressPct = m_compasses.isEmpty() ? 0 : minPct;
    m_fitness = worstFitness;
    m_lastReportText = parts.join(QStringLiteral("；"));
}

void CompassCalibration::onLinksChanged()
{
    // 多链路聚合信号：按"目标机绑定链路"判定——其他链路抖动不误伤校准会话
    MavlinkLink *l = (m_registry && m_registry->current())
        ? m_registry->linkForSysid(
              static_cast<quint8>(m_registry->current()->sysid()))
        : nullptr;
    const bool connected = l && l->linkState() == MavlinkLink::Connected;
    if (!connected) {
        // WaitingAccept 也属于在途会话（R1）：链路断了校准结果同样收不了
        // 口，一并按失败处理，不悬空
        if (m_busy || m_calibrating || m_statusCode == WaitingAccept) {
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
    // 三段超时按 statusCode 分派（R1）：待接受窗（从容查看质量系数）/
    // 校准窗（无进度续命失败）/ 命令窗（ACK 未回）——旧实现一刀切，
    // 校准窗会追杀人工确认阶段
    if (m_statusCode == WaitingAccept) {
        finishFailure(QStringLiteral(
            "校准结果长时间未接受已丢弃——请重新校准"));
        return;
    }
    if (m_busy || m_statusCode == Pending) {
        // ACK 超时：先按硬约束重发（最多 2 次），仍无响应才判失败
        if (m_hasPendingMessage && m_retries < kMaxRetries) {
            ++m_retries;
            m_statusText = QStringLiteral("%1：飞控未确认，重发 %2/%3")
                               .arg(m_lastCommand)
                               .arg(m_retries)
                               .arg(kMaxRetries);
            emit stateChanged();
            if (m_registry
                    && m_registry->sendToSysid(m_targetSysid, m_pendingMessage)) {
                m_timeoutTimer.setInterval(m_ackTimeoutMs);
                m_timeoutTimer.start();
                return;
            }
        }
        finishFailure(QStringLiteral("%1：飞控未确认（超时）").arg(m_lastCommand));
        return;
    }
    if (m_calibrating) {
        finishFailure(QStringLiteral("校准超时（%1秒无进度更新）")
                          .arg(m_calTimeoutMs / 1000));
    }
}
