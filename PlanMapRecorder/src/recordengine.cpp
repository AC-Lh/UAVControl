#include "recordengine.h"

#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>

namespace {

// 显示用体积文本（记录状态表消费）
QString bytesText(qint64 bytes)
{
    if (bytes >= 1024LL * 1024 * 1024) {
        return QStringLiteral("%1 GB").arg(double(bytes) / (1024.0 * 1024 * 1024), 0, 'f', 2);
    }
    if (bytes >= 1024 * 1024) {
        return QStringLiteral("%1 MB").arg(double(bytes) / (1024.0 * 1024), 0, 'f', 1);
    }
    if (bytes >= 1024) {
        return QStringLiteral("%1 KB").arg(double(bytes) / 1024.0, 0, 'f', 1);
    }
    return QStringLiteral("%1 B").arg(bytes);
}

} // namespace

RecordEngine::RecordEngine(QObject *parent)
    : QObject(parent)
{
    // 记录根目录：<文档>/PlanMapRecorder/records（与 PlanMap 的 flights 同级思路）
    const QString docs = QStandardPaths::writableLocation(
        QStandardPaths::DocumentsLocation);
    m_recordsRoot = (docs.isEmpty() ? QDir::homePath() : docs)
                    + QStringLiteral("/PlanMapRecorder/records");
    QDir().mkpath(m_recordsRoot);

    // 配置：%APPDATA%/<组织>/<程序>/config.json
    QString cfgDir = QStandardPaths::writableLocation(
        QStandardPaths::AppConfigLocation);
    if (cfgDir.isEmpty()) {
        cfgDir = QDir::homePath() + QStringLiteral("/PlanMapRecorder");
    }
    QDir().mkpath(cfgDir);
    m_configPath = cfgDir + QStringLiteral("/config.json");

    loadConfigFromDisk();

    m_rowsTimer = new QTimer(this);
    m_rowsTimer->setInterval(1000);
    connect(m_rowsTimer, &QTimer::timeout, this, [this]() {
        emit rowsChanged();
    });
}

RecordEngine::~RecordEngine()
{
    for (LinkChannel *ch : m_channels) {
        if (ch) {
            ch->stop();
        }
    }
    qDeleteAll(m_channels);
    m_channels.clear();
}

QString RecordEngine::kindLabel(const QString &kind) const
{
    if (kind == QLatin1String("video")) {
        return QStringLiteral("视频");
    }
    if (kind == QLatin1String("down")) {
        return QStringLiteral("下行");
    }
    return QStringLiteral("上行");
}

QString RecordEngine::nextName(const QString &kind) const
{
    const QString label = kindLabel(kind);
    int n = 0;
    for (const Item &it : m_items) {
        if (it.kind == kind) {
            ++n;
        }
    }
    return label + QString::number(n + 1);
}

QVariantMap RecordEngine::itemToMap(const Item &item) const
{
    QVariantMap m;
    m.insert(QStringLiteral("name"), item.name);
    m.insert(QStringLiteral("kind"), item.kind);
    m.insert(QStringLiteral("kindText"), kindLabel(item.kind));
    m.insert(QStringLiteral("localIp"), item.localIp);
    m.insert(QStringLiteral("recGroup"), item.recGroup);
    m.insert(QStringLiteral("recPort"), item.recPort);
    m.insert(QStringLiteral("dstGroup"), item.dstGroup);
    m.insert(QStringLiteral("dstPort"), item.dstPort);
    m.insert(QStringLiteral("header"), item.header);
    return m;
}

QVariantList RecordEngine::items() const
{
    QVariantList out;
    for (const Item &it : m_items) {
        out.append(itemToMap(it));
    }
    return out;
}

QVariantList RecordEngine::rows() const
{
    QVariantList out;
    for (int i = 0; i < m_items.size(); ++i) {
        const Item &it = m_items.at(i);
        QVariantMap m = itemToMap(it);
        LinkChannel *ch = (i < m_channels.size()) ? m_channels.at(i) : nullptr;
        if (ch) {
            m.insert(QStringLiteral("state"), ch->stateText());
            m.insert(QStringLiteral("packets"),
                     QVariant::fromValue<qulonglong>(ch->packets()));
            m.insert(QStringLiteral("rateText"),
                     bytesText(qint64(ch->bps())) + QStringLiteral("/s"));
            m.insert(QStringLiteral("file"), ch->currentFile());
            m.insert(QStringLiteral("sizeText"), bytesText(ch->fileBytes()));
            m.insert(QStringLiteral("hits"),
                     QVariant::fromValue<qulonglong>(ch->headerHits()));
            m.insert(QStringLiteral("bad"),
                     QVariant::fromValue<qulonglong>(ch->badFrames()));
            m.insert(QStringLiteral("error"), ch->errorText());
            m.insert(QStringLiteral("active"), ch->running());
        } else {
            m.insert(QStringLiteral("state"), QStringLiteral("未开始"));
            m.insert(QStringLiteral("packets"), QVariant::fromValue<qulonglong>(0));
            m.insert(QStringLiteral("rateText"), QStringLiteral("—"));
            m.insert(QStringLiteral("file"), QString());
            m.insert(QStringLiteral("sizeText"), QStringLiteral("—"));
            m.insert(QStringLiteral("hits"), QVariant::fromValue<qulonglong>(0));
            m.insert(QStringLiteral("bad"), QVariant::fromValue<qulonglong>(0));
            m.insert(QStringLiteral("error"), QString());
            m.insert(QStringLiteral("active"), false);
        }
        out.append(m);
    }
    return out;
}

QString RecordEngine::summaryText() const
{
    if (!m_recording) {
        return QStringLiteral("未记录 · 共 %1 条配置").arg(m_items.size());
    }
    int active = 0;
    qint64 total = 0;
    for (LinkChannel *ch : m_channels) {
        if (ch && ch->running()) {
            ++active;
            total += qint64(ch->bytes());
        }
    }
    return QStringLiteral("记录中 · %1/%2 路 · 已写 %3")
        .arg(active).arg(m_items.size()).arg(bytesText(total));
}

void RecordEngine::addItem(const QString &kind)
{
    if (m_recording) {
        emit message(QStringLiteral("记录中不能增删条目，请先停止"));
        return;
    }
    Item it;
    it.kind = (kind == QLatin1String("video") || kind == QLatin1String("down"))
            ? kind : QStringLiteral("up");
    it.name = nextName(it.kind);
    it.header = (it.kind == QLatin1String("video"))
            ? QStringLiteral("无") : QString();
    m_items.append(it);
    saveConfig();
    emit itemsChanged();
    emit rowsChanged();
}

void RecordEngine::removeItem(int index)
{
    if (m_recording) {
        emit message(QStringLiteral("记录中不能增删条目，请先停止"));
        return;
    }
    if (index < 0 || index >= m_items.size()) {
        return;
    }
    m_items.remove(index);
    if (index < m_channels.size()) {
        LinkChannel *ch = m_channels.takeAt(index);
        if (ch) {
            ch->stop();
            ch->deleteLater();
        }
    }
    saveConfig();
    emit itemsChanged();
    emit rowsChanged();
}

void RecordEngine::setItemField(int index, const QString &field,
                                const QVariant &value)
{
    if (index < 0 || index >= m_items.size()) {
        return;
    }
    Item &it = m_items[index];
    if (field == QLatin1String("name")) {
        it.name = value.toString().trimmed();
    } else if (field == QLatin1String("kind")) {
        it.kind = value.toString();
    } else if (field == QLatin1String("localIp")) {
        it.localIp = value.toString().trimmed();
    } else if (field == QLatin1String("recGroup")) {
        it.recGroup = value.toString().trimmed();
    } else if (field == QLatin1String("recPort")) {
        it.recPort = value.toInt();
    } else if (field == QLatin1String("dstGroup")) {
        it.dstGroup = value.toString().trimmed();
    } else if (field == QLatin1String("dstPort")) {
        it.dstPort = value.toInt();
    } else if (field == QLatin1String("header")) {
        it.header = value.toString().trimmed();
    } else {
        return;
    }
    saveConfig();
    emit itemsChanged();
    emit rowsChanged();
}

bool RecordEngine::startRecording()
{
    if (m_recording) {
        return true;
    }
    if (m_items.isEmpty()) {
        emit message(QStringLiteral("配置表为空，先添加一条"));
        return false;
    }
    // 清掉上一轮的通道对象（保留配置）
    for (LinkChannel *ch : m_channels) {
        if (ch) {
            ch->stop();
            delete ch;
        }
    }
    m_channels.clear();

    int ok = 0;
    QStringList errors;
    for (const Item &it : m_items) {
        LinkChannel *ch = new LinkChannel(this);
        LinkChannel::Config cfg;
        cfg.name = it.name;
        cfg.kind = it.kind;
        cfg.localIp = it.localIp;
        cfg.recGroup = it.recGroup;
        cfg.recPort = it.recPort;
        cfg.dstGroup = it.dstGroup;
        cfg.dstPort = it.dstPort;
        cfg.header = it.header;
        QString err;
        if (ch->start(cfg, m_recordsRoot, &err)) {
            ++ok;
        } else {
            errors << QStringLiteral("%1：%2").arg(it.name, err);
        }
        m_channels.append(ch);
    }
    if (ok == 0) {
        emit message(QStringLiteral("启动失败：%1").arg(errors.join(QStringLiteral("；"))));
        emit rowsChanged();
        return false;
    }
    m_recording = true;
    m_rowsTimer->start();
    emit stateChanged();
    emit rowsChanged();
    if (errors.isEmpty()) {
        emit message(QStringLiteral("已开始记录 %1 路").arg(ok));
    } else {
        emit message(QStringLiteral("已开始 %1 路，%2 路失败：%3")
                         .arg(ok).arg(errors.size())
                         .arg(errors.join(QStringLiteral("；"))));
    }
    return true;
}

void RecordEngine::stopRecording()
{
    if (!m_recording) {
        return;
    }
    for (LinkChannel *ch : m_channels) {
        if (ch) {
            ch->stop();
        }
    }
    m_recording = false;
    m_rowsTimer->stop();
    emit stateChanged();
    emit rowsChanged();
    emit message(QStringLiteral("已停止记录（文件已封口）"));
}

void RecordEngine::pushDefaults()
{
    // 首次启动给三条示例：地址留空，避免误绑别人正在用的端口；
    // 帧头按草稿图里的协议预填，用户可改
    Item v;
    v.kind = QStringLiteral("video");
    v.name = QStringLiteral("视频1");
    v.header = QStringLiteral("无");
    Item d;
    d.kind = QStringLiteral("down");
    d.name = QStringLiteral("下行1");
    d.header = QStringLiteral("AA55");
    Item u;
    u.kind = QStringLiteral("up");
    u.name = QStringLiteral("上行1");
    u.header = QStringLiteral("E216");
    m_items << v << d << u;
}

void RecordEngine::loadConfigFromDisk()
{
    m_items.clear();
    QFile f(m_configPath);
    if (f.open(QIODevice::ReadOnly)) {
        const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
        const QJsonArray arr = doc.object().value(QStringLiteral("items")).toArray();
        for (const QJsonValue &v : arr) {
            const QJsonObject o = v.toObject();
            Item it;
            it.name = o.value(QStringLiteral("name")).toString();
            it.kind = o.value(QStringLiteral("kind")).toString();
            if (it.kind.isEmpty()) {
                it.kind = QStringLiteral("video");
            }
            it.localIp = o.value(QStringLiteral("localIp")).toString();
            it.recGroup = o.value(QStringLiteral("recGroup")).toString();
            it.recPort = o.value(QStringLiteral("recPort")).toInt();
            it.dstGroup = o.value(QStringLiteral("dstGroup")).toString();
            it.dstPort = o.value(QStringLiteral("dstPort")).toInt();
            it.header = o.value(QStringLiteral("header")).toString();
            if (!it.name.trimmed().isEmpty()) {
                m_items.append(it);
            }
        }
    }
    if (m_items.isEmpty()) {
        pushDefaults();
        saveConfig();
    }
}

void RecordEngine::saveConfig()
{
    QJsonArray arr;
    for (const Item &it : m_items) {
        QJsonObject o;
        o.insert(QStringLiteral("name"), it.name);
        o.insert(QStringLiteral("kind"), it.kind);
        o.insert(QStringLiteral("localIp"), it.localIp);
        o.insert(QStringLiteral("recGroup"), it.recGroup);
        o.insert(QStringLiteral("recPort"), it.recPort);
        o.insert(QStringLiteral("dstGroup"), it.dstGroup);
        o.insert(QStringLiteral("dstPort"), it.dstPort);
        o.insert(QStringLiteral("header"), it.header);
        arr.append(o);
    }
    QJsonObject root;
    root.insert(QStringLiteral("version"), 1);
    root.insert(QStringLiteral("items"), arr);
    QFile f(m_configPath);
    if (f.open(QIODevice::WriteOnly)) {
        f.write(QJsonDocument(root).toJson(QJsonDocument::Indented));
    }
}

void RecordEngine::reloadConfig()
{
    if (m_recording) {
        emit message(QStringLiteral("记录中不能重载配置，请先停止"));
        return;
    }
    loadConfigFromDisk();
    emit itemsChanged();
    emit rowsChanged();
    emit message(QStringLiteral("配置已重新加载"));
}

void RecordEngine::openRecordsFolder() const
{
    QDesktopServices::openUrl(QUrl::fromLocalFile(m_recordsRoot));
}

QVariantList RecordEngine::listFiles(const QString &itemName) const
{
    QVariantList out;
    const QString dirPath = m_recordsRoot + QLatin1Char('/')
            + LinkChannel::safeName(itemName);
    QDir dir(dirPath);
    const QFileInfoList files = dir.entryInfoList(
        QStringList() << QStringLiteral("*.bin"), QDir::Files, QDir::Name);
    for (const QFileInfo &fi : files) {
        QVariantMap m;
        m.insert(QStringLiteral("name"), fi.fileName());
        m.insert(QStringLiteral("sizeBytes"), double(fi.size()));
        m.insert(QStringLiteral("sizeText"), bytesText(fi.size()));
        m.insert(QStringLiteral("modifiedText"),
                 fi.lastModified().toString(QStringLiteral("MM-dd hh:mm:ss")));
        out.append(m);
    }
    return out;
}

QVariantList RecordEngine::itemNames() const
{
    QVariantList out;
    for (const Item &it : m_items) {
        out.append(it.name);
    }
    return out;
}
