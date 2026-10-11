#ifndef GEOMETRYFILEHANDLER_H
#define GEOMETRYFILEHANDLER_H

#include <QObject>
#include <QVariant>

class GeometryFileHandler : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool lastOk READ lastOk NOTIFY lastMessageChanged)
    Q_PROPERTY(QString lastMessage READ lastMessage NOTIFY lastMessageChanged)

public:
    explicit GeometryFileHandler(QObject *parent = nullptr);

    // 保存几何集合为 JSON。结果经 lastOk/lastMessage 带出——
    // 排查轮 C4 之前写失败会静默报成功。
    Q_INVOKABLE bool saveToFile(const QString &filePath, const QVariant &geometryData);

    // 加载几何集合。返回 QVariantList；失败返回空列表（lastOk=false 区分
    // "合法的空集合"与"加载失败"，调用方必须看消息不能只看空列表）。
    // 容错语义（排查轮 C4）：version 不匹配整文件拒绝；未知类型/缺关键字段
    // 的条目跳过并计数——绝不静默生成默认项（会画出"半径 0 的圆"这类假图形）。
    Q_INVOKABLE QVariant loadFromFile(const QString &filePath);

    bool lastOk() const { return m_lastOk; }
    QString lastMessage() const { return m_lastMessage; }

signals:
    void lastMessageChanged();

private:
    void setMessage(bool ok, const QString &msg);

    bool m_lastOk = false;
    QString m_lastMessage;
};

#endif // GEOMETRYFILEHANDLER_H
