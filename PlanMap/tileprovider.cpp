#include "tileprovider.h"
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QEventLoop>
#include <QUrl>

TileProvider::TileProvider(bool satellite)
    : QQuickImageProvider(QQuickImageProvider::Image), m_satellite(satellite)
{
}

QImage TileProvider::requestImage(const QString &id, QSize *size, const QSize &requestedSize)
{
    Q_UNUSED(requestedSize)
    if (size) *size = QSize(256, 256);

    // id: "tx/ty/z"
    QStringList parts = id.split('/');
    if (parts.size() < 3) return QImage(256, 256, QImage::Format_ARGB32);

    int tx = parts[0].toInt();
    int ty = parts[1].toInt();
    int z = parts[2].toInt();
    int srv = (tx + ty) % 4 + 1;

    if (!m_satellite) {
        // 普通地图：路网瓦片
        QString url = QString("https://webrd0%1.is.autonavi.com/appmaptile?"
                              "lang=zh_cn&size=1&scale=1&style=8&x=%2&y=%3&z=%4")
                          .arg(srv).arg(tx).arg(ty).arg(z);
        return fetchTile(url);
    }

    // 卫星地图：卫星底图 + 路网地名叠加（去掉奶油色背景）
    QString satUrl = QString("https://webst0%1.is.autonavi.com/appmaptile?"
                             "style=6&x=%2&y=%3&z=%4")
                         .arg(srv).arg(tx).arg(ty).arg(z);
    QString ovlUrl = QString("https://webst0%1.is.autonavi.com/appmaptile?"
                             "style=7&x=%2&y=%3&z=%4")
                         .arg(srv).arg(tx).arg(ty).arg(z);

    QImage satImg = fetchTile(satUrl);
    QImage ovlImg = fetchTile(ovlUrl);

    if (!satImg.isNull() && !ovlImg.isNull()) {
        mergeOverlay(satImg, ovlImg);
    } else if (satImg.isNull() && !ovlImg.isNull()) {
        return ovlImg;
    }
    return satImg;
}

QImage TileProvider::fetchTile(const QString &url)
{
    QNetworkAccessManager nam;
    QNetworkReply *reply = nam.get(QNetworkRequest(QUrl(url)));
    QEventLoop loop;
    QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
    loop.exec();

    QImage img;
    if (reply->error() == QNetworkReply::NoError) {
        img.loadFromData(reply->readAll());
    }
    reply->deleteLater();
    return img;
}

void TileProvider::mergeOverlay(QImage &base, const QImage &overlay)
{
    const QRgb bgColor = qRgb(252, 249, 242);
    const int tolerance = 30;

    QImage ovl = overlay;
    if (ovl.size() != base.size())
        ovl = ovl.scaled(base.size(), Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    if (ovl.format() != QImage::Format_ARGB32)
        ovl = ovl.convertToFormat(QImage::Format_ARGB32);
    if (base.format() != QImage::Format_ARGB32)
        base = base.convertToFormat(QImage::Format_ARGB32);

    for (int y = 0; y < ovl.height(); ++y) {
        const QRgb *src = reinterpret_cast<const QRgb *>(ovl.constScanLine(y));
        QRgb *dst = reinterpret_cast<QRgb *>(base.scanLine(y));
        for (int x = 0; x < ovl.width(); ++x) {
            int dr = qRed(src[x]) - qRed(bgColor);
            int dg = qGreen(src[x]) - qGreen(bgColor);
            int db = qBlue(src[x]) - qBlue(bgColor);
            if (qAbs(dr) > tolerance || qAbs(dg) > tolerance || qAbs(db) > tolerance) {
                dst[x] = src[x];
            }
        }
    }
}