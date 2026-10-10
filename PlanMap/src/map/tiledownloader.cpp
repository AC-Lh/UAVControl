#include "tiledownloader.h"

#include <QBuffer>
#include <QElapsedTimer>
#include <QNetworkReply>
#include <QtMath>

#include <cmath>

namespace {

// Web Mercator 常量（与 main.qml 瓦片换算一致）
constexpr int kTileSize = 256;

// 估算单瓦片体积（高德 JPEG 约 20-90 KB），仅用于 UI 预估显示
constexpr int kApproxTileKB = 60;

qreal worldPx(int zoom)
{
    return qPow(2.0, zoom) * kTileSize;
}

qreal lngToPx(double lon, int zoom)
{
    return (lon + 180.0) / 360.0 * worldPx(zoom);
}

qreal latToPx(double lat, int zoom)
{
    const qreal latRad = qDegreesToRadians(lat);
    return (1.0 - std::log(std::tan(latRad) + 1.0 / std::cos(latRad))
            / M_PI) / 2.0 * worldPx(zoom);
}

} // namespace

TileDownloader::TileDownloader(QNetworkDiskCache *sharedCache, QObject *parent)
    : QObject(parent)
{
    // 共享缓存：与 QML Image 显示层同一个 QNetworkDiskCache 实例，
    // 下载的数据自动落盘，显示层用 AlwaysCache 就能离线命中。
    if (sharedCache) {
        m_nam.setCache(sharedCache);
    }
    m_paceTimer.setSingleShot(true);
    m_paceTimer.setInterval(15);
    connect(&m_paceTimer, &QTimer::timeout,
            this, &TileDownloader::downloadNext);
}

TileDownloader::TileRange TileDownloader::rangeForRadius(double lat, double lon,
                                                         int zoom,
                                                         double radiusKm)
{
    TileRange range;
    const int maxN = 1 << zoom;

    // 半径换算成该缩放级别下的像素跨度：
    // 地面分辨率 = 156543.03392 * cos(lat) / 2^z （米/像素，赤道处 156543）
    const qreal latRad = qDegreesToRadians(lat);
    const qreal mPerPx = 156543.03392 * std::cos(latRad) / qPow(2.0, zoom);
    const qreal radiusPx = (radiusKm * 1000.0) / mPerPx;

    const qreal cxPx = lngToPx(lon, zoom);
    const qreal cyPx = latToPx(lat, zoom);

    range.xMin = qBound(0, static_cast<int>(std::floor((cxPx - radiusPx) / kTileSize)), maxN - 1);
    range.xMax = qBound(0, static_cast<int>(std::floor((cxPx + radiusPx) / kTileSize)), maxN - 1);
    range.yMin = qBound(0, static_cast<int>(std::floor((cyPx - radiusPx) / kTileSize)), maxN - 1);
    range.yMax = qBound(0, static_cast<int>(std::floor((cyPx + radiusPx) / kTileSize)), maxN - 1);
    return range;
}

QUrl TileDownloader::tileUrl(int zoom, int x, int y, bool satellite) const
{
    // srv 子域轮换与显示层一致：(realTx + ty) % 4 + 1
    const int srv = (x + y) % 4 + 1;
    return satellite
        ? QUrl(QStringLiteral("https://webst0%1.is.autonavi.com/appmaptile?style=6&x=%2&y=%3&z=%4")
                   .arg(srv).arg(x).arg(y).arg(zoom))
        : QUrl(QStringLiteral("https://webrd0%1.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=%2&y=%3&z=%4")
                   .arg(srv).arg(x).arg(y).arg(zoom));
}

int TileDownloader::estimateCount(double centerLat, double centerLon,
                                  int zoomMin, int zoomMax,
                                  double radiusKm) const
{
    int count = 0;
    for (int z = zoomMin; z <= zoomMax; ++z) {
        count += rangeForRadius(centerLat, centerLon, z, radiusKm).count();
    }
    return count;
}

void TileDownloader::start(double centerLat, double centerLon,
                           int zoomMin, int zoomMax, double radiusKm,
                           bool includeRoadmap, bool includeSatellite)
{
    if (m_downloading) {
        return;
    }

    m_queue.clear();
    m_index = 0;
    m_failed = 0;
    zoomMin = qBound(3, zoomMin, 19);
    zoomMax = qBound(zoomMin, zoomMax, 19);

    // 两层交错入队：即使中途取消，普通/卫星的覆盖进度也均衡
    for (int z = zoomMin; z <= zoomMax; ++z) {
        const TileRange range = rangeForRadius(centerLat, centerLon, z, radiusKm);
        for (int y = range.yMin; y <= range.yMax; ++y) {
            for (int x = range.xMin; x <= range.xMax; ++x) {
                if (includeRoadmap) {
                    m_queue.append(TileJob{z, x, y, false});
                }
                if (includeSatellite) {
                    m_queue.append(TileJob{z, x, y, true});
                }
            }
        }
    }

    if (m_queue.isEmpty()) {
        m_total = 0;
        emit progressChanged();
        emit finished(false);
        return;
    }

    m_total = m_queue.size();
    m_downloading = true;
    qInfo() << "[Tiles] offline pack: queue =" << m_queue.size()
            << "z" << zoomMin << "-" << zoomMax
            << "radius" << radiusKm << "km";
    emit progressChanged();
    downloadNext();
}

void TileDownloader::cancel()
{
    if (!m_downloading) {
        return;
    }
    m_downloading = false;
    m_queue.clear();
    m_paceTimer.stop();
    emit progressChanged();
    emit finished(true);
    qInfo() << "[Tiles] offline pack cancelled at" << m_index << "/" << m_total;
}

void TileDownloader::downloadNext()
{
    if (!m_downloading || m_index >= m_queue.size()) {
        const bool cancelled = !m_downloading;
        m_downloading = false;
        emit progressChanged();
        emit finished(cancelled);
        qInfo() << "[Tiles] offline pack done:" << m_index << "/"
                << m_total << "failed =" << m_failed;
        return;
    }

    const TileJob job = m_queue.at(m_index);
    const QUrl url = tileUrl(job.z, job.x, job.y, job.satellite);

    // 已在缓存中的瓦片直接跳过（省流量：重跑补齐场景几乎零成本）。
    // 跳过不节流、立即处理下一个——z12/13 层大量命中时若仍走 15ms
    // 定时器，数百个命中会白等数秒，观感就是"进度条卡住"。
    if (m_nam.cache() && !m_nam.cache()->metaData(url).url().isEmpty()) {
        ++m_index;
        emit progressChanged();
        downloadNext();
        return;
    }

    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    QNetworkReply *reply = m_nam.get(request);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        reply->deleteLater();
        if (!m_downloading) {
            return;   // 已取消：后续瓦片不再继续
        }
        ++m_index;
        // HTTP 200 且有数据才算成功；磁盘缓存的写入由 QNAM 自动完成
        if (reply->error() != QNetworkReply::NoError
            || reply->bytesAvailable() == 0) {
            ++m_failed;
        }
        emit progressChanged();
        m_paceTimer.start();
    });
}
