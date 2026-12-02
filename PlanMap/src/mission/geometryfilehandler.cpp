#include "geometryfilehandler.h"
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QDateTime>

namespace {

// 条目关键字段校验（排查轮 C4）：缺字段/值非法的条目跳过计数，
// 不再静默填默认值——"半径 0 的圆""无坐标的点"画到地图上是假图形。
// 经纬度做 ±90/±180 域校验（与 missionfile loadWpl 同标准）：导入的
// 文件来自任意用户，越界坐标会把标注画到地球另一侧。
bool itemFieldsValid(const QJsonObject &obj, const QString &type)
{
    const auto coordOk = [](double lat, double lon) {
        return qIsFinite(lat) && qIsFinite(lon)
            && lat >= -90.0 && lat <= 90.0
            && lon >= -180.0 && lon <= 180.0;
    };
    if (type == QStringLiteral("point"))
        return obj.contains(QStringLiteral("lat"))
            && obj.contains(QStringLiteral("lon"))
            && coordOk(obj[QStringLiteral("lat")].toDouble(),
                       obj[QStringLiteral("lon")].toDouble());
    if (type == QStringLiteral("line")) {
        // 线段必须逐点校验：其他类型都做了有限性/经纬度域检查，唯独 line
        // 只看点数，NaN/越界坐标会直接进地图模型（2026-12-02 审查 S-20）
        const QJsonArray path = obj[QStringLiteral("linePath")].toArray();
        if (path.size() < 2)
            return false;
        for (const QJsonValue &value : path) {
            double lat = 0.0;
            double lon = 0.0;
            if (value.isObject()) {
                const QJsonObject p = value.toObject();
                if (!p.contains(QStringLiteral("lat"))
                        || !p.contains(QStringLiteral("lon")))
                    return false;
                lat = p.value(QStringLiteral("lat")).toDouble();
                lon = p.value(QStringLiteral("lon")).toDouble();
            } else if (value.isArray()) {
                const QJsonArray p = value.toArray();
                if (p.size() < 2)
                    return false;
                lat = p.at(0).toDouble();
                lon = p.at(1).toDouble();
            } else {
                return false;
            }
            if (!coordOk(lat, lon))
                return false;
        }
        return qIsFinite(obj.value(QStringLiteral("lineDistance")).toDouble());
    }
    if (type == QStringLiteral("circle"))
        return obj[QStringLiteral("radius")].toDouble() > 0
            && obj.contains(QStringLiteral("centerLat"))
            && obj.contains(QStringLiteral("centerLon"))
            && coordOk(obj[QStringLiteral("centerLat")].toDouble(),
                       obj[QStringLiteral("centerLon")].toDouble());
    if (type == QStringLiteral("rectangle"))
        return obj.contains(QStringLiteral("topLeftLat"))
            && obj.contains(QStringLiteral("topLeftLon"))
            && obj.contains(QStringLiteral("bottomRightLat"))
            && obj.contains(QStringLiteral("bottomRightLon"))
            && coordOk(obj[QStringLiteral("topLeftLat")].toDouble(),
                       obj[QStringLiteral("topLeftLon")].toDouble())
            && coordOk(obj[QStringLiteral("bottomRightLat")].toDouble(),
                       obj[QStringLiteral("bottomRightLon")].toDouble());
    return false;
}

} // namespace

GeometryFileHandler::GeometryFileHandler(QObject *parent) : QObject(parent) {}

void GeometryFileHandler::setMessage(bool ok, const QString &msg)
{
    m_lastOk = ok;
    m_lastMessage = msg;
    emit lastMessageChanged();
}

bool GeometryFileHandler::saveToFile(const QString &filePath,
                                     const QVariant &geometryData)
{
    // Qt 6 兼容：QVariant::toList() 已废弃，改用模板取值
    QVariantList list = geometryData.value<QVariantList>();
    QJsonArray items;
    for (const QVariant &v : list) {
        QVariantMap m = v.toMap();
        QJsonObject obj;
        obj["type"] = m["type"].toString();
        obj["id"] = m["id"].toInt();
        obj["name"] = m["name"].toString();
        obj["color"] = m["color"].toString();
        obj["visible"] = m["visible"].toBool();
        obj["altitude"] = m["altitude"].toDouble();
        obj["label"] = m["label"].toString();

        QString type = m["type"].toString();
        if (type == "point") {
            obj["lat"] = m["lat"].toDouble();
            obj["lon"] = m["lon"].toDouble();
        } else if (type == "line") {
            // linePath is stored as a JSON string in the model
            const QJsonDocument lpDoc = QJsonDocument::fromJson(
                m["linePath"].toString().toUtf8());
            // 模型内字符串损坏时 fromJson 返回 null 文档：显式写空数组，
            // 不让坏数据静默落盘成未定义内容
            obj["linePath"] = lpDoc.isNull() ? QJsonArray() : lpDoc.array();
            obj["lineDistance"] = m["lineDistance"].toDouble();
        } else if (type == "circle") {
            obj["centerLat"] = m["centerLat"].toDouble();
            obj["centerLon"] = m["centerLon"].toDouble();
            obj["radius"] = m["radius"].toDouble();
        } else if (type == "rectangle") {
            obj["topLeftLat"] = m["topLeftLat"].toDouble();
            obj["topLeftLon"] = m["topLeftLon"].toDouble();
            obj["bottomRightLat"] = m["bottomRightLat"].toDouble();
            obj["bottomRightLon"] = m["bottomRightLon"].toDouble();
        }
        items.append(obj);
    }

    QJsonObject root;
    root["version"] = 1;
    // UTC 时间戳：任务文件可能跨时区/跨设备交换，本地时区带 DST 歧义
    root["savedAt"] = QDateTime::currentDateTimeUtc().toString(Qt::ISODate);
    root["count"] = items.size();
    root["geometries"] = items;

    QFile file(filePath);
    if (!file.open(QIODevice::WriteOnly)) {
        setMessage(false, QStringLiteral("无法写入 %1：%2")
                              .arg(filePath, file.errorString()));
        return false;
    }
    file.write(QJsonDocument(root).toJson(QJsonDocument::Indented));
    // 写后必须查设备错误（排查轮 C4/C3 同族）：磁盘满时不查就静默成功
    const bool writeOk = file.error() == QFileDevice::NoError;
    file.close();
    if (!writeOk) {
        setMessage(false, QStringLiteral("保存失败（写入未完成）：%1")
                              .arg(file.errorString()));
        return false;
    }
    setMessage(true, QStringLiteral("已保存 %1 项几何 → %2")
                         .arg(items.size()).arg(filePath));
    return true;
}

QVariant GeometryFileHandler::loadFromFile(const QString &filePath)
{
    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly)) {
        setMessage(false, QStringLiteral("无法读取 %1：%2")
                              .arg(filePath, file.errorString()));
        return QVariantList();
    }
    // 输入体积上限（与 chartexporter 同族防线）：几何文件来自任意用户，
    // 数 GB 的垃圾文件 readAll 会 OOM/长冻结。正常几何远小于 16MB
    if (file.size() > 16 * 1024 * 1024) {
        setMessage(false, QStringLiteral("%1 超过 16MB 体积上限，疑似非几何文件")
                              .arg(filePath));
        return QVariantList();
    }

    QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    file.close();

    if (!doc.isObject()) {
        setMessage(false, QStringLiteral("%1 不是有效的几何 JSON").arg(filePath));
        return QVariantList();
    }

    QJsonObject root = doc.object();
    // version 校验（排查轮 C4）：此前写入 version=1 却从不校验，
    // 未来格式升级时旧代码会把新文件静默解析成垃圾
    if (root[QStringLiteral("version")].toInt() != 1) {
        setMessage(false, QStringLiteral("%1 的几何格式版本不受支持")
                              .arg(filePath));
        return QVariantList();
    }

    QJsonArray items = root["geometries"].toArray();
    QVariantList result;
    int skipped = 0;

    for (const QJsonValue &v : items) {
        QJsonObject obj = v.toObject();
        const QString type = obj[QStringLiteral("type")].toString();
        if (!itemFieldsValid(obj, type)) {
            ++skipped;   // 未知类型或缺关键字段：跳过并计数，不生成默认项
            continue;
        }

        QVariantMap m;
        m["type"] = type;
        m["id"] = obj["id"].toInt();
        m["name"] = obj["name"].toString();
        m["color"] = obj["color"].toString();
        m["visible"] = obj["visible"].toBool(true);
        m["altitude"] = obj["altitude"].toDouble(0);
        m["label"] = obj["label"].toString();

        if (type == "point") {
            m["lat"] = obj["lat"].toDouble();
            m["lon"] = obj["lon"].toDouble();
        } else if (type == "line") {
            // Store linePath as JSON string for the QML model
            m["linePath"] = QString::fromUtf8(QJsonDocument(obj["linePath"].toArray()).toJson(QJsonDocument::Compact));
            m["lineDistance"] = obj["lineDistance"].toDouble();
        } else if (type == "circle") {
            m["centerLat"] = obj["centerLat"].toDouble();
            m["centerLon"] = obj["centerLon"].toDouble();
            m["radius"] = obj["radius"].toDouble();
        } else if (type == "rectangle") {
            m["topLeftLat"] = obj["topLeftLat"].toDouble();
            m["topLeftLon"] = obj["topLeftLon"].toDouble();
            m["bottomRightLat"] = obj["bottomRightLat"].toDouble();
            m["bottomRightLon"] = obj["bottomRightLon"].toDouble();
        }
        result.append(m);
    }

    QString msg = QStringLiteral("已载入 %1 项几何").arg(result.size());
    if (skipped > 0)
        msg += QStringLiteral("（跳过 %1 项类型未知或字段不全的内容）").arg(skipped);
    setMessage(true, msg);
    return result;
}
