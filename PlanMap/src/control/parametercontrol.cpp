#include "parametercontrol.h"

#include "../core/apppaths.h"
#include "../core/vehiclestate.h"
#include "../core/vehicleregistry.h"
#include "../link/mavlinklink.h"
#include "../link/mavlinkmsgutils.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QRegExp>
#include <QTextStream>
#include <algorithm>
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

// 参数备份文件名净化：拒绝路径分隔符/非法字符（同 MissionFile 纪律），
// 自动补 .param 后缀；空名回默认名，避免把文件写到目录之外。
QString safeParamFileName(const QString &fileName)
{
    QString base = fileName.trimmed();
    if (base.endsWith(QStringLiteral(".param"), Qt::CaseInsensitive)) {
        base.chop(6);
    }
    base.replace(QRegExp(QStringLiteral("[\\\\/:*?\"<>|\\s]")),
                 QStringLiteral("_"));
    if (base.size() > 64) {
        base = base.left(64);
    }
    if (base.isEmpty()) {
        base = QStringLiteral("params");
    }
    return base + QStringLiteral(".param");
}

// 文件大小给人读的短文案
QString sizeTextFor(qint64 bytes)
{
    if (bytes >= 1024LL * 1024 * 1024) {
        return QStringLiteral("%1 GB").arg(bytes / (1024.0 * 1024 * 1024), 0, 'f', 1);
    }
    if (bytes >= 1024 * 1024) {
        return QStringLiteral("%1 MB").arg(bytes / (1024.0 * 1024), 0, 'f', 1);
    }
    return QStringLiteral("%1 KB").arg(bytes / 1024.0, 0, 'f', 0);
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
        : QStringLiteral("控制功能未启用");
    m_quietTimer.setSingleShot(true);
    m_quietTimer.setInterval(m_quietTimeoutMs);
    connect(&m_quietTimer, &QTimer::timeout,
            this, &ParameterControl::onQuietTimeout);
    m_timeoutTimer.setSingleShot(true);
    m_timeoutTimer.setInterval(m_stepTimeoutMs);
    connect(&m_timeoutTimer, &QTimer::timeout,
            this, &ParameterControl::onStepTimeout);

    // 连接后自动读取的延迟窗（2026-11-27）：等心跳/遥测流稳定再发
    // PARAM_REQUEST_LIST，避免开机瞬间与遥测流请求叠在一帧里
    m_autoReadTimer.setSingleShot(true);
    m_autoReadTimer.setInterval(m_autoReadDelayMs);
    connect(&m_autoReadTimer, &QTimer::timeout, this, [this]() {
        // 延迟窗内可能已手动读取/链路掉了：只在仍满足条件时发请求
        if (!m_busy && m_params.isEmpty() && canControl()) {
            requestAll();
        }
    });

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
            maybeAutoRead();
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
        return QStringLiteral("控制功能未启用");
    }
    if (m_busy) {
        return QStringLiteral("参数传输仍在进行中");
    }
    // 双层链路判定（路线 B）：聚合级（无 sysid 依赖，恢复单链路时代的
    // 首查语义）→ 目标机绑定级（需 current 的 sysid，后置）。旧实现只有
    // 绑定级却报聚合级文案"MAVLink 链路未连接"，操作员无法区分
    // "整条链路断了"与"目标机绑定链路断了"（2026-10-27 评审 R4 同构）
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

void ParameterControl::setAutoReadOnConnect(bool on)
{
    m_autoReadOnConnect = on;
    m_autoReadArmed = on;
    if (!on) {
        m_autoReadTimer.stop();
    }
    maybeAutoRead();
}

void ParameterControl::setAutoReadDelayMs(int delayMs)
{
    m_autoReadDelayMs = qMax(1, delayMs);
    m_autoReadTimer.setInterval(m_autoReadDelayMs);
}

void ParameterControl::maybeAutoRead()
{
    // 只在"本连接会话 + 本机缓存空 + 门禁就绪"时自动读一次：
    // 失败不重试（窄带链路不能被参数流反复占满），手动按钮兜底
    if (!m_autoReadOnConnect || !m_autoReadArmed || m_busy
        || m_autoReadTimer.isActive() || !m_params.isEmpty()) {
        return;
    }
    // GCS-01：解锁/上电后立即全量拉参数会与飞控启动、EKF 初始化抢带宽，
    // 也可能在已解锁飞行中触发一次大流量传输。自动读取只在地面解锁前做，
    // 飞行中保持沉默；解锁态由操作员手动读取。
    if (m_registry && m_registry->current()
        && m_registry->current()->armed()) {
        return;
    }
    if (!canControl()) {
        return;
    }
    m_autoReadArmed = false;
    m_autoReadTimer.start();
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
        // 与"读取全部"时的基线对比：判断是否被人为改动过
        //（设置页"仅显示已修改"；未读取过基线时一律 false）
        item.insert(QStringLiteral("modified"),
                    m_baseline.contains(name)
                    && !valueMatches(record.value, m_baseline.value(name)));
        result.append(item);
    }
    return result;
}

double ParameterControl::paramValue(const QString &name) const
{
    return m_params.contains(name) ? m_params.value(name).value : 0.0;
}

// ---- 参数文件备份/恢复（2026-11-06）----

QString ParameterControl::paramsRoot() const
{
    // 与任务目录同一惯例：放"文档"下（给人拷贝/传同事），不藏 AppData。
    // 目录拼接收敛到 AppPaths（2026-12-03 R14）。
    return AppPaths::paramsDir();
}

QVariantList ParameterControl::listParamFiles() const
{
    QDir dir(paramsRoot());
    const QFileInfoList files = dir.entryInfoList(
        QStringList() << QStringLiteral("*.param"), QDir::Files, QDir::Time);
    QVariantList list;
    list.reserve(files.size());
    for (const QFileInfo &fi : files) {
        QVariantMap item;
        item.insert(QStringLiteral("name"), fi.fileName());
        item.insert(QStringLiteral("sizeBytes"),
                    QVariant::fromValue(fi.size()));
        item.insert(QStringLiteral("sizeText"), sizeTextFor(fi.size()));
        item.insert(QStringLiteral("modifiedText"),
                    fi.lastModified().toString(
                        QStringLiteral("yyyy-MM-dd HH:mm")));
        list.append(item);
    }
    return list;
}

bool ParameterControl::exportParams(const QString &fileName)
{
    if (m_params.isEmpty()) {
        m_statusText = QStringLiteral("尚未读取参数，无可导出内容");
        emit stateChanged();
        return false;
    }
    const QString path = paramsRoot() + QLatin1Char('/')
        + safeParamFileName(fileName);
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Text
                   | QIODevice::Truncate)) {
        m_statusText = QStringLiteral("无法写入参数文件：%1")
                           .arg(QFileInfo(path).fileName());
        emit stateChanged();
        return false;
    }
    QTextStream out(&file);
    out.setCodec("UTF-8");
    out << "# PlanMap 参数备份\n";
    out << QStringLiteral("# 时间：%1  共 %2 项\n")
               .arg(QDateTime::currentDateTime().toString(
                   QStringLiteral("yyyy-MM-dd HH:mm:ss")))
               .arg(m_params.size());
    QStringList names = m_params.keys();
    std::sort(names.begin(), names.end());
    for (const QString &name : names) {
        // %.9g 等价：float 通道精度足够，又不输出科学计数法的长尾
        out << name << ',' << QString::number(m_params.value(name).value, 'g', 9)
            << '\n';
    }
    out.flush();
    // 写后校验（S-19）：磁盘满/权限丢失时 QTextStream 会静默失败，
    // 不检查就会把截断文件当成功备份，航前恢复只写回一部分参数
    const bool writeOk = out.status() == QTextStream::Ok;
    file.close();
    if (!writeOk || file.error() != QFileDevice::NoError) {
        m_statusText = QStringLiteral("参数导出写入失败：%1")
                           .arg(QFileInfo(path).fileName());
        emit stateChanged();
        return false;
    }
    m_statusText = QStringLiteral("已导出 %1 项参数到 %2")
                       .arg(m_params.size())
                       .arg(QFileInfo(path).fileName());
    emit stateChanged();
    return true;
}

bool ParameterControl::startRestore(const QString &fileName)
{
    const QString reason = blockReason();
    if (!reason.isEmpty()) {
        // 与 setParam 同一约定：busy 冲突只拒绝本次，不打断在途操作
        if (m_busy) {
            m_statusText = reason;
            emit stateChanged();
            return false;
        }
        finishRestoreFailure(reason);
        return false;
    }
    if (!selectTargetVehicle()) {
        finishRestoreFailure(QStringLiteral("没有当前飞机"));
        return false;
    }
    if (m_params.isEmpty()) {
        // 恢复要用飞控现有参数的类型（PARAM_SET 需带 MAV_PARAM_TYPE），
        // 空缓存强行恢复会按 REAL32 盲写——要求先读全部
        finishRestoreFailure(
            QStringLiteral("请先读取全部参数——恢复需要飞控现有参数的类型"));
        return false;
    }

    const QString path = paramsRoot() + QLatin1Char('/')
        + safeParamFileName(fileName);
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        finishRestoreFailure(QStringLiteral("无法打开参数文件：%1")
                                 .arg(QFileInfo(path).fileName()));
        return false;
    }
    // 恢复文件是文本参数表，正常量级 ~100 KB；上限 10 MB 足以拦截误传的
    // 大文件/被替换的二进制，避免逐行 readLine 把超大文件读进内存。
    constexpr qint64 kMaxRestoreBytes = 10LL * 1024 * 1024;
    if (file.size() > kMaxRestoreBytes) {
        finishRestoreFailure(QStringLiteral(
            "参数文件过大（%1 MB），已拒绝——请确认文件未损坏或被误替换")
            .arg(file.size() / (1024 * 1024)));
        return false;
    }
    QTextStream in(&file);
    in.setCodec("UTF-8");

    QList<RestoreItem> queue;
    int skippedSame = 0;
    int skippedUnknown = 0;
    int unparsed = 0;
    while (!in.atEnd()) {
        const QString raw = in.readLine().trimmed();
        if (raw.isEmpty() || raw.startsWith(QLatin1Char('#'))) {
            continue;
        }
        // 兼容 NAME,VALUE / NAME=VALUE / NAME VALUE（QGC 与 ArduPilot 两种）
        int sep = -1;
        for (int i = 0; i < raw.size(); ++i) {
            const QChar ch = raw.at(i);
            if (ch == QLatin1Char(',') || ch == QLatin1Char('=')
                || ch == QLatin1Char('\t') || ch == QLatin1Char(' ')) {
                sep = i;
                break;
            }
        }
        if (sep <= 0) {
            ++unparsed;
            continue;
        }
        const QString name = raw.left(sep).trimmed();
        QString valueText = raw.mid(sep + 1).trimmed();
        // 去掉可能的第三列（类型/注释）：只取第一段
        const int cut = valueText.indexOf(QRegExp(QStringLiteral("[,;\\s]")));
        if (cut >= 0) {
            valueText = valueText.left(cut);
        }
        bool ok = false;
        const double value = valueText.toDouble(&ok);
        if (!ok || !qIsFinite(value)) {
            ++unparsed;
            continue;
        }
        if (!m_params.contains(name)) {
            ++skippedUnknown;
            continue;
        }
        if (valueMatches(m_params.value(name).value, value)) {
            ++skippedSame;
            continue;
        }
        queue.append(RestoreItem{name, value});
    }
    file.close();

    if (queue.isEmpty()) {
        m_restoreQueue.clear();
        m_restoreDone = 0;
        m_restoreTotal = 0;
        m_restoreState = RestoreSucceeded;
        m_statusText = QStringLiteral("无需写入：%1 项与飞控一致，%2 项不在飞控参数表")
                           .arg(skippedSame).arg(skippedUnknown);
        if (unparsed > 0) {
            m_statusText += QStringLiteral("，%1 行无法解析").arg(unparsed);
        }
        emit stateChanged();
        return true;
    }

    m_restoreQueue = queue;
    m_restoreDone = 0;
    m_restoreTotal = queue.size();
    m_restoreSkippedSame = skippedSame;
    m_restoreSkippedUnknown = skippedUnknown;
    m_restoreState = RestoreRunning;
    m_busy = true;
    m_direction = Direction::WriteBatch;
    m_restoreIndex = 0;
    writeNextRestore();
    return true;
}

void ParameterControl::cancelRestore()
{
    if (m_restoreState != RestoreRunning) {
        return;
    }
    // 停掉在途写入：已确认的值不回滚（PARAM_SET 是不可逆动作）
    finishRestoreFailure(QStringLiteral("参数恢复已取消"));
}

void ParameterControl::writeNextRestore()
{
    if (m_restoreIndex >= m_restoreQueue.size()) {
        finishRestoreSuccess();
        return;
    }
    const RestoreItem &item = m_restoreQueue.at(m_restoreIndex);
    m_pendingName = item.name;
    m_pendingValue = item.value;
    m_pendingType = m_params.contains(item.name)
        ? m_params.value(item.name).type
        : static_cast<uint8_t>(MAV_PARAM_TYPE_REAL32);
    m_stepRetries = 0;
    m_statusText = QStringLiteral("正在恢复参数 %1/%2：%3")
                       .arg(m_restoreIndex + 1).arg(m_restoreTotal)
                       .arg(item.name);
    emit stateChanged();
    sendParamSet(m_pendingName, m_pendingValue, m_pendingType);
}

void ParameterControl::finishRestoreSuccess()
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_restoreState = RestoreSucceeded;
    m_statusText = QStringLiteral("已恢复 %1 项参数（%2 项一致跳过，%3 项不在飞控跳过）")
                       .arg(m_restoreDone).arg(m_restoreSkippedSame)
                       .arg(m_restoreSkippedUnknown);
    m_restoreQueue.clear();
    m_restoreIndex = 0;
    emit stateChanged();
}

void ParameterControl::finishRestoreFailure(const QString &message)
{
    m_timeoutTimer.stop();
    m_busy = false;
    m_direction = Direction::None;
    m_restoreState = RestoreFailed;
    const int remaining = m_restoreQueue.size() - m_restoreIndex;
    m_statusText = remaining > 0
        ? QStringLiteral("%1（已写入 %2 / 共 %3，其余未写入）")
              .arg(message).arg(m_restoreDone).arg(m_restoreTotal)
        : message;
    m_restoreQueue.clear();
    m_restoreIndex = 0;
    emit stateChanged();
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
        || !MavlinkMsgUtils::fromTarget(message, m_targetSysid,
                                        m_targetComponent)) {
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
        return;
    }

    if (m_direction == Direction::WriteBatch) {
        if (!valueMatches(value.param_value, m_pendingValue)) {
            finishRestoreFailure(QStringLiteral(
                "参数 %1 写入失败：回读 %2 不符期望 %3")
                .arg(name)
                .arg(value.param_value, 0, 'g', 7)
                .arg(m_pendingValue, 0, 'g', 7));
            return;
        }
        storeParam(name, value.param_value, value.param_type);
        m_timeoutTimer.stop();
        ++m_restoreDone;
        ++m_restoreIndex;
        writeNextRestore();
    }
}

void ParameterControl::onLinksChanged()
{
    // 链路掉线：重新武装自动读取（重连后再次自动读一次），挂起的
    // 延迟请求作废（否则会在断链态发一个注定失败的 PARAM_REQUEST_LIST）
    if (!m_links || m_links->linkState() != MavlinkLink::Connected) {
        m_autoReadArmed = m_autoReadOnConnect;
        m_autoReadTimer.stop();
    }
    if (m_busy) {
        MavlinkLink *l = m_registry
            ? m_registry->linkForSysid(m_targetSysid) : nullptr;
        if (!l || l->linkState() != MavlinkLink::Connected) {
            if (m_direction == Direction::BulkRead) {
                finishBulkFailure(QStringLiteral(
                    "MAVLink 链路丢失，参数读取未完成"));
            } else if (m_direction == Direction::WriteBatch) {
                finishRestoreFailure(QStringLiteral(
                    "MAVLink 链路丢失，参数恢复中止"));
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
    maybeAutoRead();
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
            && m_direction != Direction::WriteOne
            && m_direction != Direction::WriteBatch)) {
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
    if (m_direction == Direction::WriteBatch) {
        finishRestoreFailure(QStringLiteral(
            "参数 %1：飞控未确认，恢复中止").arg(m_pendingName));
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
    // 基线快照：本次读到的值即"原始值"，后续写入据此判定 modified。
    // 只存值不存类型（modified 只看数值差异）。
    m_baseline.clear();
    for (auto it = m_params.constBegin(); it != m_params.constEnd(); ++it) {
        m_baseline.insert(it.key(), it.value().value);
    }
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
            } else if (m_direction == Direction::WriteBatch) {
                finishRestoreFailure(QStringLiteral("当前飞机已离线，参数恢复中止"));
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
            } else if (m_direction == Direction::WriteBatch) {
                finishRestoreFailure(QStringLiteral("已切换飞机，参数恢复中止"));
            } else {
                finishSingleFailure(QStringLiteral("已切换飞机，参数操作中止"));
            }
        }
        m_params.clear();
        m_baseline.clear();
        // 新机缓存为空：重新武装自动读取（2026-11-27），文案随语义区分
        m_autoReadArmed = m_autoReadOnConnect;
        m_statusText = m_autoReadOnConnect
            ? QStringLiteral("已切换飞机，参数缓存已清空，将自动重新读取")
            : QStringLiteral("已切换飞机，参数缓存已清空，请重新读取");
        emit stateChanged();
    }
    m_watchedSysid = sysid;
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatChanged,
        this, &ParameterControl::stateChanged));
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &ParameterControl::stateChanged));
    // 心跳就绪是门禁放行的时刻：自动读取在此判定（链路先连、心跳后到）
    m_vehicleConnections.append(connect(
        vehicle, &VehicleState::heartbeatValidChanged,
        this, &ParameterControl::maybeAutoRead));
}
