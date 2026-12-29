#include "uploadbridge.h"

#include <QFile>
#include <QFileInfo>
#include <QHttpMultiPart>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QUrl>

UploadBridge::UploadBridge(QObject *parent) : QObject(parent)
{
}

QString UploadBridge::localPath(const QString &fileUrl) const
{
    if (fileUrl.isEmpty())
        return QString();
    if (fileUrl.startsWith(QStringLiteral("file:"), Qt::CaseInsensitive))
        return QUrl(fileUrl).toLocalFile();
    return fileUrl;
}

void UploadBridge::uploadProgram(const QString &apiBase, const QString &token,
                                 const QString &nodeId, const QString &fileUrl,
                                 const QString &metaJson)
{
    const QString local = localPath(fileUrl);
    QFileInfo fi(local);
    if (local.isEmpty() || !fi.exists() || !fi.isFile()) {
        emit uploadFinished(false, QStringLiteral("请选择有效的本机 .exe 文件"));
        return;
    }
    if (fi.size() <= 0) {
        emit uploadFinished(false, QStringLiteral("所选文件为空"));
        return;
    }
    QFile *file = new QFile(local);
    if (!file->open(QIODevice::ReadOnly)) {
        const QString err = file->errorString();
        delete file;
        emit uploadFinished(false, QStringLiteral("无法读取文件：") + err);
        return;
    }

    QHttpMultiPart *multi = new QHttpMultiPart(QHttpMultiPart::FormDataType);
    const QJsonObject meta = QJsonDocument::fromJson(metaJson.toUtf8()).object();
    const QStringList keys = {
        QStringLiteral("name"), QStringLiteral("label"), QStringLiteral("args"),
        QStringLiteral("work_dir"), QStringLiteral("config_path"),
        QStringLiteral("desired"), QStringLiteral("restart_policy")
    };
    for (const QString &k : keys) {
        QHttpPart part;
        part.setHeader(QNetworkRequest::ContentDispositionHeader,
                       QStringLiteral("form-data; name=\"%1\"").arg(k));
        part.setBody(meta.value(k).toString().toUtf8());
        multi->append(part);
    }
    QHttpPart filePart;
    filePart.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/octet-stream"));
    filePart.setHeader(QNetworkRequest::ContentDispositionHeader,
                       QStringLiteral("form-data; name=\"file\"; filename=\"%1\"").arg(fi.fileName()));
    file->setParent(multi);
    filePart.setBodyDevice(file);
    multi->append(filePart);

    QString base = apiBase;
    while (base.endsWith('/'))
        base.chop(1);
    QNetworkRequest req(QUrl(base + QStringLiteral("/api/v1/nodes/") + nodeId + QStringLiteral("/programs/upload")));
    if (!token.isEmpty())
        req.setRawHeader("Authorization", QByteArray("Bearer ") + token.toUtf8());
    QNetworkReply *reply = m_nam.post(req, multi);
    multi->setParent(reply);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray data = reply->readAll();
        QString msg;
        QJsonParseError pe{};
        const QJsonDocument doc = QJsonDocument::fromJson(data, &pe);
        if (pe.error == QJsonParseError::NoError && doc.isObject()) {
            const QJsonObject o = doc.object();
            msg = o.value(QStringLiteral("message")).toString();
            if (msg.isEmpty() && o.contains(QStringLiteral("name")))
                msg = QStringLiteral("已提交上传并挂载：") + o.value(QStringLiteral("name")).toString();
        }
        if (status >= 200 && status < 300) {
            emit uploadFinished(true, msg.isEmpty() ? QStringLiteral("上传成功") : msg);
        } else {
            if (msg.isEmpty())
                msg = reply->errorString().isEmpty()
                          ? QStringLiteral("上传失败 (HTTP %1)").arg(status)
                          : reply->errorString();
            emit uploadFinished(false, msg);
        }
        reply->deleteLater();
    });
}
