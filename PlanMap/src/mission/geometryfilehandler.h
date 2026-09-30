#ifndef GEOMETRYFILEHANDLER_H
#define GEOMETRYFILEHANDLER_H

#include <QObject>
#include <QVariant>

class GeometryFileHandler : public QObject
{
    Q_OBJECT
public:
    explicit GeometryFileHandler(QObject *parent = nullptr);

    Q_INVOKABLE bool saveToFile(const QString &filePath, const QVariant &geometryData);
    Q_INVOKABLE QVariant loadFromFile(const QString &filePath);
};

#endif // GEOMETRYFILEHANDLER_H