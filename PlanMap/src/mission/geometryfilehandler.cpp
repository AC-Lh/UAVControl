#include "geometryfilehandler.h"
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonArray>
#include <QDateTime>

GeometryFileHandler::GeometryFileHandler(QObject *parent) : QObject(parent) {}

bool GeometryFileHandler::saveToFile(const QString &filePath, const QVariant &geometryData)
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
            QJsonDocument lpDoc = QJsonDocument::fromJson(m["linePath"].toString().toUtf8());
            obj["linePath"] = lpDoc.array();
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
    root["savedAt"] = QDateTime::currentDateTime().toString(Qt::ISODate);
    root["count"] = items.size();
    root["geometries"] = items;

    QFile file(filePath);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    file.write(QJsonDocument(root).toJson(QJsonDocument::Indented));
    file.close();
    return true;
}

QVariant GeometryFileHandler::loadFromFile(const QString &filePath)
{
    QFile file(filePath);
    if (!file.open(QIODevice::ReadOnly))
        return QVariantList();

    QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
    file.close();

    if (!doc.isObject())
        return QVariantList();

    QJsonObject root = doc.object();
    QJsonArray items = root["geometries"].toArray();
    QVariantList result;

    for (const QJsonValue &v : items) {
        QJsonObject obj = v.toObject();
        QVariantMap m;
        m["type"] = obj["type"].toString();
        m["id"] = obj["id"].toInt();
        m["name"] = obj["name"].toString();
        m["color"] = obj["color"].toString();
        m["visible"] = obj["visible"].toBool(true);
        m["altitude"] = obj["altitude"].toDouble(0);
        m["label"] = obj["label"].toString();

        QString type = obj["type"].toString();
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
    return result;
}