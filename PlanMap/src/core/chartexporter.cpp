#include "chartexporter.h"

#include <QDir>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QTextStream>

namespace {

// CSV 字段转义：含逗号/引号/换行的字段加引号包裹（RFC 4180）。
// 公式注入守卫（排查轮 D8）：以 = + - @ 开头且**不是数字**的字段前置
// 单引号，防 Excel/WPS 把单元格当公式执行。负数（"-12.3"）能被 toDouble
// 解析，不加前缀——否则数值列会被破坏成文本（时间戳数字开头不触发）。
QString csvField(const QVariant &v)
{
    QString s = v.toString();
    if (!s.isEmpty()) {
        const QChar head = s.at(0);
        if (head == QLatin1Char('=') || head == QLatin1Char('+')
                || head == QLatin1Char('-') || head == QLatin1Char('@')) {
            bool numeric = false;
            s.toDouble(&numeric);
            if (!numeric)
                s.prepend(QLatin1Char('\''));
        }
    }
    if (s.contains(QLatin1Char(',')) || s.contains(QLatin1Char('"'))
        || s.contains(QLatin1Char('\n'))) {
        s.replace(QLatin1Char('"'), QStringLiteral("\"\""));
        return QLatin1Char('"') + s + QLatin1Char('"');
    }
    return s;
}

} // namespace

ChartExporter::ChartExporter(QObject *parent)
    : QObject(parent)
{
}

QString ChartExporter::defaultDir() const
{
    // 测试隔离口：单测用 QTemporaryDir 接管落盘位置，避免污染用户文档。
    const QString overrideDir =
        qEnvironmentVariable("PLANMAP_EXPORT_DIR").trimmed();
    if (!overrideDir.isEmpty())
        return overrideDir;
    const QString docs =
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    return docs.isEmpty() ? QDir::homePath() + QStringLiteral("/PlanMap")
                          : docs + QStringLiteral("/PlanMap");
}

QString ChartExporter::sanitizeProfileName(const QString &name)
{
    QString out;
    out.reserve(name.size());
    for (const QChar &ch : name) {
        // 字母（含中文）/数字/下划线/连字符之外一律剥除——
        // 目录分隔符、点号（路径穿越的原料）都不放行
        if (ch.isLetterOrNumber() || ch == QLatin1Char('_')
            || ch == QLatin1Char('-')) {
            out.append(ch);
        }
    }
    return out;
}

QString ChartExporter::profilePath(const QString &name) const
{
    return defaultDir() + QLatin1Char('/') + sanitizeProfileName(name)
           + QStringLiteral(".json");
}

bool ChartExporter::exportCsv(const QString &path, const QStringList &header,
                              const QVariantList &rows)
{
    m_lastOk = false;

    if (header.isEmpty()) {
        m_lastMessage = QStringLiteral("导出失败：列名为空");
        emit lastMessageChanged();
        return false;
    }

    // 目录不存在则创建（首次导出前文档下没有 PlanMap 目录）
    const QFileInfo info(path);
    if (!QDir().mkpath(info.absolutePath())) {
        m_lastMessage = QStringLiteral("导出失败：无法创建目录 %1")
                            .arg(info.absolutePath());
        emit lastMessageChanged();
        return false;
    }

    // 注意不要加 Text 标志：本函数显式写 "\r\n"（RFC 4180 要求 CRLF），
    // QTextStream 在 Text 设备上会再把 \n 转成 \r\n，产生 0D 0D 0A 双回车
    // （Excel/Numbers 读出大量空行）——排查轮实测曝光的既有缺陷。
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        m_lastMessage = QStringLiteral("导出失败：%1").arg(file.errorString());
        emit lastMessageChanged();
        return false;
    }

    // UTF-8：列名为英文，但路径/将来文本列可能含中文
    QTextStream out(&file);
    out.setCodec("UTF-8");

    QStringList parts;
    for (const QString &h : header)
        parts << csvField(h);
    out << parts.join(QLatin1Char(',')) << "\r\n";

    // rows 为等宽行（QVariantList of QVariantList）。
    // ⚠ C++ 侧构造时必须 QVariant(rowList) 整体包装再 append——
    // QList::append(const QList&) 重载是"拼接元素"，裸传会把行内
    // cell 拼进 rows 顶层（排查轮实测：firstType=QString 的教训）；
    // QML 侧 JS 数组经 QJSEngine 转换无此问题。
    for (const QVariant &rowVar : rows) {
        const QVariantList row = rowVar.toList();
        parts.clear();
        for (const QVariant &cell : row)
            parts << csvField(cell);
        out << parts.join(QLatin1Char(',')) << "\r\n";
    }

    // 写后必须 flush 并查设备错误（排查轮 C3）：磁盘满/写失败时
    // QTextStream 只置状态不抛异常，不查就报"已导出 N 行"的假成功
    out.flush();
    if (out.status() != QTextStream::Ok
            || file.error() != QFileDevice::NoError) {
        m_lastOk = false;
        m_lastMessage = QStringLiteral("导出失败（写入未完成）：%1")
                            .arg(file.errorString());
        emit lastMessageChanged();
        return false;
    }

    m_lastOk = true;
    m_lastMessage = QStringLiteral("已导出 %1 行 → %2").arg(rows.size()).arg(path);
    emit lastMessageChanged();
    return true;
}

bool ChartExporter::exportProfile(const QString &name, const QVariantMap &profile)
{
    m_lastOk = false;
    const QString safe = sanitizeProfileName(name);
    if (safe.isEmpty()) {
        m_lastMessage = QStringLiteral("保存失败：配置名只能含中文/字母/数字/下划线/连字符");
        emit lastMessageChanged();
        return false;
    }

    const QString path = profilePath(name);
    if (!QDir().mkpath(defaultDir())) {
        m_lastMessage = QStringLiteral("保存失败：无法创建目录 %1").arg(defaultDir());
        emit lastMessageChanged();
        return false;
    }

    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        m_lastMessage = QStringLiteral("保存失败：%1").arg(file.errorString());
        emit lastMessageChanged();
        return false;
    }

    // QJsonDocument::fromVariant 对 QVariantMap 做严格 1:1 转换；
    // indent 2 便于人工核对与 git diff。
    const QJsonDocument doc = QJsonDocument::fromVariant(QVariant(profile));
    file.write(doc.toJson(QJsonDocument::Indented));
    if (file.error() != QFileDevice::NoError) {
        m_lastMessage = QStringLiteral("保存失败：%1").arg(file.errorString());
        emit lastMessageChanged();
        return false;
    }

    m_lastOk = true;
    m_lastMessage = QStringLiteral("已保存配置 %1 → %2").arg(safe).arg(path);
    emit lastMessageChanged();
    return true;
}

QVariantMap ChartExporter::readProfile(const QString &name)
{
    m_lastOk = false;
    const QString safe = sanitizeProfileName(name);
    if (safe.isEmpty()) {
        m_lastMessage = QStringLiteral("读取失败：无效配置名");
        emit lastMessageChanged();
        return QVariantMap();
    }

    QFile file(profilePath(name));
    if (!file.open(QIODevice::ReadOnly)) {
        m_lastMessage = QStringLiteral("读取失败：配置 %1 不存在").arg(safe);
        emit lastMessageChanged();
        return QVariantMap();
    }

    // 大小上限（排查轮 D2）：配置文件不应超过 1MB——意外/恶意的超大
    // JSON 会把内存与 QSettings 一起撑爆。正常配置 < 10KB。
    if (file.size() > 1LL * 1024 * 1024) {
        m_lastMessage = QStringLiteral("读取失败：配置 %1 超过 1MB 上限").arg(safe);
        emit lastMessageChanged();
        return QVariantMap();
    }

    const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    if (!doc.isObject()) {
        m_lastMessage = QStringLiteral("读取失败：%1 不是有效的配置 JSON").arg(safe);
        emit lastMessageChanged();
        return QVariantMap();
    }

    m_lastOk = true;
    m_lastMessage = QStringLiteral("已读取配置 %1").arg(safe);
    emit lastMessageChanged();
    return doc.object().toVariantMap();
}

QVariantList ChartExporter::listProfiles() const
{
    QVariantList out;
    QDir dir(defaultDir());
    const QFileInfoList files =
        dir.entryInfoList(QStringList() << QStringLiteral("*.json"),
                          QDir::Files, QDir::Time);
    for (const QFileInfo &info : files) {
        QVariantMap entry;
        entry.insert(QStringLiteral("name"), info.completeBaseName());
        entry.insert(QStringLiteral("modified"),
                     info.lastModified().toString(Qt::ISODate));
        out.append(entry);
    }
    return out;
}

bool ChartExporter::deleteProfile(const QString &name)
{
    m_lastOk = false;
    const QString safe = sanitizeProfileName(name);
    if (safe.isEmpty()) {
        m_lastMessage = QStringLiteral("删除失败：无效配置名");
        emit lastMessageChanged();
        return false;
    }
    QFile file(profilePath(name));
    if (!file.remove()) {
        m_lastMessage = QStringLiteral("删除失败：%1").arg(file.errorString());
        emit lastMessageChanged();
        return false;
    }
    m_lastOk = true;
    m_lastMessage = QStringLiteral("已删除配置 %1").arg(safe);
    emit lastMessageChanged();
    return true;
}
