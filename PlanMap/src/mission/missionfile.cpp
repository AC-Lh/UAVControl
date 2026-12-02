#include "missionfile.h"

#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QStandardPaths>
#include <QTextStream>
#include <QRegularExpression>
#include <QVariantMap>

namespace {

// WPL110 的列顺序（制表符分隔）：
//   seq current frame command param1 param2 param3 param4 x y z autocontinue
constexpr int kWplColumns = 12;

// Qt 6 兼容：QString::SkipEmptyParts 在 Qt 5.14 起迁移到 Qt::SkipEmptyParts
//（Qt 6 已彻底移除 QString 版）。按版本选择枚举，两代 Qt 编译均通过。
#if QT_VERSION >= QT_VERSION_CHECK(5, 14, 0)
const auto kSkipEmptyParts = Qt::SkipEmptyParts;
#else
const auto kSkipEmptyParts = QString::SplitBehavior::SkipEmptyParts;
#endif

// MAV_FRAME_GLOBAL_RELATIVE_ALT —— 我们的 alt 是相对起飞点高度。
// 写成 MSL(0) 会让航点高度语义整个错掉：飞控会把它当成海拔。
constexpr int kFrameRelativeAlt = 3;

// MAV_CMD_NAV_WAYPOINT。第 0 行（Home）按惯例也填这个命令。
constexpr int kCmdNavWaypoint = 16;

// 空格分隔 WPL 兼容行的分列正则（文件级缓存，避免逐行重编译）
const QRegularExpression kWsSplit(QStringLiteral("\\s+"));

QString num(double v, int decimals)
{
    return QString::number(v, 'f', decimals);
}

} // namespace

MissionFile::MissionFile(QObject *parent) : QObject(parent) {}

QString MissionFile::missionsRoot() const
{
    // 放在"文档"下而不是 AppData：任务文件是要给人看、拷贝、传给同事、
    // 拿去 QGC 里验证的东西，藏进 AppData 等于每次都要翻路径。
    const QString base = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString dir = base + QStringLiteral("/PlanMap/missions");
    QDir().mkpath(dir);
    return dir;
}

// 过滤掉路径分隔符等，避免传入的 key/name 把文件写到目录之外。
//
// 注意：CJK 范围必须用花括号十六进制转义（见下），不能写成 u 转义 ——
// QRegularExpression 用的是 PCRE，不认 u 转义。写错的话正则**整体无效**，
// 而 QString::replace 遇到无效正则只打一条警告、随后当成"没有匹配"处理，
// 等于**过滤完全没生效**：路径分隔符会原样穿过去。
// 这种失效是静默的，只有运行期警告才会暴露 —— 而它只在
// "函数第一次被调用"时才出现，所以可能潜伏很久。
// 下面用 Q_ASSERT 把"正则必须有效"这件事变成一道显式的检查。
static QString sanitize(const QString &in, const QString &fallback)
{
    static const QRegularExpression bad(
        QStringLiteral("[^A-Za-z0-9_\\-\\x{4e00}-\\x{9fa5}]"));
    QString s = in;
    if (bad.isValid()) {
        s.replace(bad, QStringLiteral("_"));
    } else {
        // 正则无效时**绝不能静默地不过滤** —— 那等于放行路径分隔符。
        // 降级到最保守的允许集（ASCII 字母数字、下划线、横线）。
        // 这里不用 Q_ASSERT：release 构建定义了 QT_NO_DEBUG，断言会被整个编译掉，
        // 也就是说"看起来加了检查"但实际什么都没做。
        qWarning() << "MissionFile: sanitize 正则无效，退化为保守过滤";
        s.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9_\\-]")),
                  QStringLiteral("_"));
    }
    if (s.isEmpty() || s == QStringLiteral(".."))
        s = fallback;
    return s;
}

QString MissionFile::droneDir(const QString &droneKey) const
{
    // 未连接飞机时用 unassigned：允许"先在办公室规划、连上再上传"这个常见流程，
    // 但目录名要明确表示它还不属于任何一架飞机。
    const QString key = sanitize(droneKey, QStringLiteral("unassigned"));
    const QString dir = missionsRoot() + QLatin1Char('/') + key;
    QDir().mkpath(dir);
    return dir;
}

QString MissionFile::filePathFor(const QString &droneKey, const QString &name) const
{
    return filePathWithExt(droneKey, name, QStringLiteral(".waypoints"));
}

QString MissionFile::filePathWithExt(const QString &droneKey, const QString &name,
                                     const QString &ext) const
{
    // 传 "foo.plan" 时先剥后缀再 sanitize —— 点会被 sanitize 换成下划线，
    // 否则会得到 foo_plan.plan 这种怪名字
    QString base = name;
    if (base.endsWith(ext, Qt::CaseInsensitive))
        base.chop(ext.size());
    QString safe = sanitize(base, QStringLiteral("mission")) + ext;
    return droneDir(droneKey) + QLatin1Char('/') + safe;
}

void MissionFile::setMessage(bool ok, const QString &msg)
{
    m_lastOk = ok;
    m_lastMessage = msg;
    emit lastMessageChanged();
}

bool MissionFile::saveWpl(const QString &droneKey, const QString &name,
                          const QVariantList &waypoints,
                          double homeLat, double homeLon, bool homeIsFallback)
{
    if (waypoints.isEmpty()) {
        setMessage(false, QStringLiteral("航线为空，没有可保存的内容"));
        return false;
    }

    const QString path = filePathFor(droneKey, name);
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Text)) {
        setMessage(false, QStringLiteral("无法写入 %1：%2").arg(path, file.errorString()));
        return false;
    }

    QTextStream out(&file);
    // WPL110 用制表符分隔。用空格会被 QGC 拒绝 —— 它在按 tab 切分。
    out << "QGC WPL 110\n";

    // 第 0 行必须是 Home，否则 QGC / ArduPilot 不接受该文件。
    out << "0\t1\t0\t" << kCmdNavWaypoint << "\t0\t0\t0\t0\t"
        << num(homeLat, 7) << '\t' << num(homeLon, 7) << "\t0.000000\t1\n";

    for (int i = 0; i < waypoints.size(); ++i) {
        const QVariantMap w = waypoints.at(i).toMap();
        const int seq  = i + 1;
        const int cmd  = w.value(QStringLiteral("cmd"), kCmdNavWaypoint).toInt();
        const double lat = w.value(QStringLiteral("lat")).toDouble();
        const double lon = w.value(QStringLiteral("lon")).toDouble();
        const double alt = w.value(QStringLiteral("alt")).toDouble();

        // current 标记"当前目标航点"。计划阶段给第一个航点置 1，其余 0 —— QGC 也是这么写的。
        const int current = (seq == 1) ? 1 : 0;

        out << seq << '\t' << current << '\t' << kFrameRelativeAlt << '\t' << cmd
            << "\t0\t0\t0\t0\t"
            << num(lat, 7) << '\t' << num(lon, 7) << '\t' << num(alt, 2) << '\t' << 1 << '\n';
    }
    out.flush();
    file.close();

    // 写后必须查设备错误（排查轮 C3）：磁盘满时 QTextStream 只置状态，
    // 不查就报"已保存 N 个航点"的假成功——拿去上传的文件可能是截断的
    if (file.error() != QFileDevice::NoError) {
        setMessage(false, QStringLiteral("保存失败（写入未完成）：%1")
                              .arg(file.errorString()));
        return false;
    }

    QString msg = QStringLiteral("已保存 %1 个航点 → %2")
                      .arg(waypoints.size())
                      .arg(QFileInfo(path).fileName());
    if (homeIsFallback) {
        // 必须说明：这个 Home 是用第一个航点顶替的，拿去飞可能起点不对
        msg += QStringLiteral("（Home 用第一个航点顶替 —— 尚无 Home 数据，飞行前请核对）");
    }
    setMessage(true, msg);
    return true;
}

QVariantList MissionFile::loadWpl(const QString &droneKey, const QString &name)
{
    const QString path = filePathFor(droneKey, name);
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        setMessage(false, QStringLiteral("无法读取 %1：%2")
                              .arg(QFileInfo(path).fileName(), file.errorString()));
        return {};
    }
    // 输入体积上限（与 geometryfilehandler/chartexporter 同族防线）：
    // 用户可手工放入任意大的文件，readAll 无上限会 OOM/长冻结
    if (file.size() > 16 * 1024 * 1024) {
        setMessage(false, QStringLiteral("%1 超过 16MB 体积上限，疑似损坏的航线文件")
                              .arg(QFileInfo(path).fileName()));
        return {};
    }

    const QString all = QString::fromUtf8(file.readAll());
    file.close();

    const QStringList lines = all.split(QLatin1Char('\n'), kSkipEmptyParts);
    if (lines.isEmpty()) {
        setMessage(false, QStringLiteral("文件为空"));
        return {};
    }

    QVariantList result;
    int badLines = 0;

    for (int i = 0; i < lines.size(); ++i) {
        QString line = lines.at(i).trimmed();
        if (line.isEmpty())
            continue;
        // 表头
        if (line.startsWith(QStringLiteral("QGC WPL"), Qt::CaseInsensitive))
            continue;

        QStringList f = line.split(QLatin1Char('\t'));
        // 兼容用空格分隔的文件（手改过或别的工具导出）。
        // 正则提为文件级 static const：整份空格分隔文件逐行 split 时
        // 避免 O(n) 次 PCRE 编译（QRegularExpression 构造成本高）
        if (f.size() < kWplColumns)
            f = line.split(kWsSplit, kSkipEmptyParts);
        if (f.size() < kWplColumns) {
            ++badLines;
            continue;
        }

        bool ok = false;
        const int seq = f.at(0).toInt(&ok);
        if (!ok) { ++badLines; continue; }

        // 第 0 行是 Home，不是任务项 —— 混进来会多出一个"航点 1"，
        // 而且会让后续所有序号错位。跳过即可，不需要计数。
        if (seq == 0)
            continue;

        QVariantMap w;
        // 数值必须可解析且经纬度在有效域（排查轮 D6 / 评估轮 R3）：
        // 旧实现 toInt/toDouble 不查 ok，坏值静默变 0 会生成
        // "航点在 (0,0) 海平面"的假任务并被上传飞控
        bool cmdOk = false, latOk = false, lonOk = false, altOk = false;
        const int cmd = f.at(3).toInt(&cmdOk);
        const double lat = f.at(8).toDouble(&latOk);
        const double lon = f.at(9).toDouble(&lonOk);
        const double alt = f.at(10).toDouble(&altOk);
        if (!cmdOk || !latOk || !lonOk || !altOk
                || lat < -90.0 || lat > 90.0
                || lon < -180.0 || lon > 180.0) {
            ++badLines;
            continue;
        }
        // 契约（missionfile.h）承诺返回 seq 字段：写入文件原序号。
        // 坏行跳过后可能有空洞；上传侧 buildItems 按索引重建并重编号，
        // 此 seq 供按契约消费的调用方对账
        w[QStringLiteral("seq")] = seq;
        w[QStringLiteral("cmd")] = cmd;
        w[QStringLiteral("lat")] = lat;
        w[QStringLiteral("lon")] = lon;
        w[QStringLiteral("alt")] = alt;
        result.append(w);
    }

    if (result.isEmpty()) {
        setMessage(false, badLines > 0
                              ? QStringLiteral("没有解析出任何航点（%1 行格式不对）").arg(badLines)
                              : QStringLiteral("文件里没有航点"));
        return {};
    }

    QString msg = QStringLiteral("已载入 %1 个航点").arg(result.size());
    if (badLines > 0)
        msg += QStringLiteral("（跳过 %1 行无法解析的内容）").arg(badLines);
    setMessage(true, msg);
    return result;
}

bool MissionFile::savePlan(const QString &droneKey, const QString &name,
                           const QVariantList &waypoints,
                           double homeLat, double homeLon, bool homeIsFallback)
{
    if (waypoints.isEmpty()) {
        setMessage(false, QStringLiteral("航线为空，没有可保存的内容"));
        return false;
    }

    const QString path = filePathWithExt(droneKey, name, QStringLiteral(".plan"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Text)) {
        setMessage(false, QStringLiteral("无法写入 %1：%2").arg(path, file.errorString()));
        return false;
    }

    // QGC .plan 结构（version 1）：fileType / mission{plannedHomePosition,
    // items[]} / 空围栏与集合点。任务项用 SimpleItem——survey 等复杂项
    // 本应用表达不了，也不写出去（避免 QGC 打开后看到半条任务）。
    QJsonObject root;
    root[QStringLiteral("fileType")] = QStringLiteral("Plan");
    root[QStringLiteral("version")] = 1;
    root[QStringLiteral("groundStation")] = QStringLiteral("PlanMap");

    QJsonObject geoFence;
    geoFence[QStringLiteral("circles")] = QJsonArray();
    geoFence[QStringLiteral("polygons")] = QJsonArray();
    geoFence[QStringLiteral("version")] = 2;
    root[QStringLiteral("geoFence")] = geoFence;

    QJsonObject rallyPoints;
    rallyPoints[QStringLiteral("points")] = QJsonArray();
    rallyPoints[QStringLiteral("version")] = 2;
    root[QStringLiteral("rallyPoints")] = rallyPoints;

    QJsonObject mission;
    mission[QStringLiteral("version")] = 2;
    // firmwareType 12 = ArduPilotMega（与服务飞控一致）；vehicleType 2 = 多旋翼
    mission[QStringLiteral("firmwareType")] = 12;
    mission[QStringLiteral("vehicleType")] = 2;
    mission[QStringLiteral("cruiseSpeed")] = 15;
    mission[QStringLiteral("hoverSpeed")] = 5;
    mission[QStringLiteral("globalPlanAltitudeMode")] = 1;   // 相对高度
    QJsonArray homePos;
    homePos.append(homeLat);
    homePos.append(homeLon);
    homePos.append(0.0);
    mission[QStringLiteral("plannedHomePosition")] = homePos;

    QJsonArray items;
    for (int i = 0; i < waypoints.size(); ++i) {
        const QVariantMap w = waypoints.at(i).toMap();
        const int cmd = w.value(QStringLiteral("cmd"), kCmdNavWaypoint).toInt();
        const double lat = w.value(QStringLiteral("lat")).toDouble();
        const double lon = w.value(QStringLiteral("lon")).toDouble();
        const double alt = w.value(QStringLiteral("alt")).toDouble();

        QJsonObject item;
        item[QStringLiteral("type")] = QStringLiteral("SimpleItem");
        item[QStringLiteral("command")] = cmd;
        item[QStringLiteral("frame")] = kFrameRelativeAlt;
        item[QStringLiteral("doJumpId")] = i + 1;
        item[QStringLiteral("autoContinue")] = true;
        item[QStringLiteral("Altitude")] = alt;
        item[QStringLiteral("AltitudeMode")] = 1;
        item[QStringLiteral("AMSLAltAboveTerrain")] = QJsonValue::Null;
        // params[4..6] = 纬度/经度/相对高度（frame 3 的固定位序）
        QJsonArray params;
        params.append(0.0);
        params.append(0.0);
        params.append(0.0);
        params.append(QJsonValue::Null);
        params.append(lat);
        params.append(lon);
        params.append(alt);
        item[QStringLiteral("params")] = params;

        items.append(item);
    }
    mission[QStringLiteral("items")] = items;
    root[QStringLiteral("mission")] = mission;

    file.write(QJsonDocument(root).toJson(QJsonDocument::Indented));
    if (file.error() != QFileDevice::NoError) {
        setMessage(false, QStringLiteral("保存失败（写入未完成）：%1")
                              .arg(file.errorString()));
        return false;
    }
    file.close();

    QString msg = QStringLiteral("已保存 %1 个航点 → %2（QGC .plan）")
                      .arg(waypoints.size())
                      .arg(QFileInfo(path).fileName());
    if (homeIsFallback) {
        msg += QStringLiteral("（Home 用第一个航点顶替 —— 尚无 Home 数据，飞行前请核对）");
    }
    setMessage(true, msg);
    return true;
}

QVariantList MissionFile::loadPlan(const QString &droneKey, const QString &name)
{
    const QString path = filePathWithExt(droneKey, name, QStringLiteral(".plan"));
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        setMessage(false, QStringLiteral("无法读取 %1：%2")
                              .arg(QFileInfo(path).fileName(), file.errorString()));
        return {};
    }
    if (file.size() > 16 * 1024 * 1024) {
        setMessage(false, QStringLiteral("%1 超过 16MB 体积上限，疑似损坏的计划文件")
                              .arg(QFileInfo(path).fileName()));
        return {};
    }
    const QByteArray raw = file.readAll();
    file.close();

    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(raw, &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject()) {
        setMessage(false, QStringLiteral("%1 不是有效的 JSON（%2）")
                              .arg(QFileInfo(path).fileName(), err.errorString()));
        return {};
    }
    const QJsonObject root = doc.object();
    if (root.value(QStringLiteral("fileType")).toString() != QStringLiteral("Plan")) {
        setMessage(false, QStringLiteral("%1 不是 QGC 计划文件（fileType 非 Plan）")
                              .arg(QFileInfo(path).fileName()));
        return {};
    }

    const QJsonArray items =
        root.value(QStringLiteral("mission")).toObject()
            .value(QStringLiteral("items")).toArray();

    QVariantList result;
    int skipped = 0;
    for (int i = 0; i < items.size(); ++i) {
        const QJsonObject item = items.at(i).toObject();
        // 只吃 SimpleItem：ComplexItem（survey/structureScan）无法用
        // "单点命令"表达，跳过并计数，由提示行告诉操作员
        if (item.value(QStringLiteral("type")).toString() != QStringLiteral("SimpleItem")) {
            ++skipped;
            continue;
        }
        const int cmd = item.value(QStringLiteral("command")).toInt();
        // 本应用任务表只支持这五类导航命令（见 main.qml cmdTable）
        if (cmd != 16 && cmd != 19 && cmd != 20 && cmd != 21 && cmd != 22) {
            ++skipped;
            continue;
        }
        // 只接受相对高度（frame 3）：别的 frame 的 alt 语义会被当相对高度
        // 上传给飞控，属于静默数据错误
        if (item.value(QStringLiteral("frame")).toInt(kFrameRelativeAlt) != kFrameRelativeAlt) {
            ++skipped;
            continue;
        }
        const QJsonArray params = item.value(QStringLiteral("params")).toArray();
        if (params.size() < 7) {
            ++skipped;
            continue;
        }
        // 类型必须先判 isDouble：对字符串/null 调 toDouble() 会静默得 0，
        // "lat 变 0、lon 有效"的航点会被当合法接收（2026-12-02 审查 S-20）
        if (!params.at(4).isDouble() || !params.at(5).isDouble()
                || !params.at(6).isDouble()) {
            ++skipped;
            continue;
        }
        const double lat = params.at(4).toDouble();
        const double lon = params.at(5).toDouble();
        const double alt = params.at(6).toDouble();
        // (0,0) 是缺失占位，不是有效航点；高度补合理域上限
        if (lat < -90.0 || lat > 90.0 || lon < -180.0 || lon > 180.0
                || (lat == 0.0 && lon == 0.0)
                || !qIsFinite(alt) || alt < 0.0 || alt > 1000.0) {
            ++skipped;
            continue;
        }
        QVariantMap w;
        w[QStringLiteral("seq")] = result.size() + 1;
        w[QStringLiteral("cmd")] = cmd;
        w[QStringLiteral("lat")] = lat;
        w[QStringLiteral("lon")] = lon;
        w[QStringLiteral("alt")] = alt;
        result.append(w);
    }

    if (result.isEmpty()) {
        setMessage(false, skipped > 0
                              ? QStringLiteral("没有可载入的任务项（%1 项格式/命令不受支持）")
                                    .arg(skipped)
                              : QStringLiteral("计划文件里没有任务项"));
        return {};
    }
    QString msg = QStringLiteral("已载入 %1 个航点（QGC .plan）").arg(result.size());
    if (skipped > 0)
        msg += QStringLiteral("（跳过 %1 项不受支持的任务项）").arg(skipped);
    setMessage(true, msg);
    return result;
}

bool MissionFile::hasDraft(const QString &droneKey) const
{
    return QFile::exists(filePathFor(droneKey, QStringLiteral("_draft")));
}

// 草稿清空语义（2026-10-27 航线 bug 修复）：删除文件 = 明确的"无草稿"
// 状态，hasDraft 随之转 false，restoreDraft 不再复活旧航线。旧实现里
// 删光航点后 saveWpl 走 isEmpty 拦截直接返回，_draft 滞留旧内容。
bool MissionFile::removeDraft(const QString &droneKey)
{
    const QString path = filePathFor(droneKey, QStringLiteral("_draft"));
    if (!QFile::exists(path)) {
        return true;   // 幂等：本就无草稿
    }
    if (QFile::remove(path)) {
        setMessage(true, QStringLiteral("草稿已清空"));
        return true;
    }
    setMessage(false, QStringLiteral("无法删除草稿文件 %1").arg(path));
    return false;
}

QStringList MissionFile::listMissions(const QString &droneKey) const
{
    // 只列当前飞机的目录 —— 列表里出现别的飞机的航线会诱导误载入。
    QDir dir(droneDir(droneKey));
    const QFileInfoList files = dir.entryInfoList(QStringList() << QStringLiteral("*.waypoints"),
                                                  QDir::Files, QDir::Time);
    QStringList names;
    names.reserve(files.size());
    for (const QFileInfo &fi : files) {
        // 草稿文件是内部状态，不该出现在"载入"列表里诱导用户手动载入
        if (fi.completeBaseName().startsWith(QLatin1Char('_')))
            continue;
        names << fi.completeBaseName();
    }
    return names;
}
