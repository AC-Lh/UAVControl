#pragma once

#include <QNetworkAccessManager>
#include <QObject>
#include <QString>

// 管理端文件上传桥：QML 没有直接读取本地文件字节并 multipart 上传的能力，
// 由 C++ 侧把选中的 .exe 通过 multipart/form-data 提交到服务端挂载上传接口。
class UploadBridge : public QObject
{
    Q_OBJECT
public:
    explicit UploadBridge(QObject *parent = nullptr);

    Q_INVOKABLE void uploadProgram(const QString &apiBase, const QString &token,
                                   const QString &nodeId, const QString &fileUrl,
                                   const QString &metaJson);
    Q_INVOKABLE QString localPath(const QString &fileUrl) const;

signals:
    void uploadFinished(bool ok, const QString &message);

private:
    QNetworkAccessManager m_nam;
};
