#include "missionfile.h"

#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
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

MissionFile::MissionFile(QObject *parent) : QObject(parent)
{
    migrateLegacyVehicleDirs();
}

QString MissionFile::missionsRoot() const
{
    // 放在"文档"下而不是 AppData：任务文件是要给人看、拷贝、传给同事、
    // 拿去 QGC 里验证的东西，藏进 AppData 等于每次都要翻路径。
    const QString base = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString dir = base + QStringLiteral("/PlanMap/missions");
    QDir().mkpath(dir);
    return dir;
}

// 过滤掉路径分隔符等，避免传入的 name 把文件写到目录之外。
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

// 单机化迁移（一次性、幂等）：旧版本把任务按飞机分在 missions/<旧键>/，
// 单机版统一放 missions/ 根下。首次构造时把旧子目录里的 *.waypoints 移上来：
//   · 重名不覆盖——旧文件改名 <name>__<旧目录名>.waypoints，保证旧数据仍可载入；
//     草稿（_draft）冲突时去掉前导下划线（draft__<旧目录名>），否则会被
//     "内部草稿不进载入列表"的过滤规则藏起来；
//   · 迁移失败的源文件原地保留（不让一次 IO 失败吞掉用户的航线）；
//   · 只有空目录才会被 rmdir 删除，非空目录原样保留。
void MissionFile::migrateLegacyVehicleDirs()
{
    QDir root(missionsRoot());
    const QFileInfoList legacyDirs =
        root.entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QFileInfo &dirInfo : legacyDirs) {
        QDir legacy(dirInfo.absoluteFilePath());
        const QFileInfoList files = legacy.entryInfoList(
            QStringList() << QStringLiteral("*.waypoints"), QDir::Files, QDir::Name);
        for (const QFileInfo &fi : files) {
            QString target = fi.fileName();
            if (root.exists(target)) {
                QString base = fi.completeBaseName();
                if (base.startsWith(QLatin1Char('_')))
                    base = base.mid(1);
                target = base + QStringLiteral("__")
                         + sanitize(dirInfo.fileName(), QStringLiteral("legacy"))
                         + QStringLiteral(".waypoints");
            }
            if (QFile::rename(fi.absoluteFilePath(), root.filePath(target))) {
                qInfo() << "[Mission] migrated" << fi.absoluteFilePath() << "->" << target;
            } else {
                qWarning() << "[Mission] migrate failed, kept"
                           << fi.absoluteFilePath();
            }
        }
        legacy.rmdir(legacy.absolutePath());   // 仅空目录成功
    }
}

QString MissionFile::filePathFor(const QString &name) const
{
    QString safe = sanitize(name, QStringLiteral("mission"));
    if (!safe.endsWith(QStringLiteral(".waypoints")))
        safe += QStringLiteral(".waypoints");
    return missionsRoot() + QLatin1Char('/') + safe;
}

void MissionFile::setMessage(bool ok, const QString &msg)
{
    m_lastOk = ok;
    m_lastMessage = msg;
    emit lastMessageChanged();
}

bool MissionFile::saveWpl(const QString &name,
                          const QVariantList &waypoints,
                          double homeLat, double homeLon, bool homeIsFallback)
{
    if (waypoints.isEmpty()) {
        setMessage(false, QStringLiteral("航线为空，没有可保存的内容"));
        return false;
    }

    const QString path = filePathFor(name);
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

QVariantList MissionFile::loadWpl(const QString &name)
{
    const QString path = filePathFor(name);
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

bool MissionFile::hasDraft() const
{
    return QFile::exists(filePathFor(QStringLiteral("_draft")));
}

QStringList MissionFile::listMissions() const
{
    QDir dir(missionsRoot());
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
