#include "tiledownloader.h"

#include "../core/startupconfig.h"

#include <QBuffer>
#include <QDirIterator>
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

TileDownloader::TileDownloader(QAbstractNetworkCache *sharedCache,
                               const QString &cacheDir, QObject *parent)
    : QObject(parent)
    , m_cacheDir(cacheDir)
{
    // 共享缓存：与 QML Image 显示层同一个缓存实例（main.cpp 的互斥包装），
    // 下载的数据自动落盘，显示层用 PreferCache 就能离线命中。
    if (sharedCache) {
        m_nam.setCache(sharedCache);
    }
    // sslErrors 显式处理：Qt 默认（信号无人接）整个请求静默失败。瓦片源是
    // 公开 CDN，证书异常时以可用性优先，显式忽略并留日志
    connect(&m_nam, &QNetworkAccessManager::sslErrors, this,
            [](QNetworkReply *reply, const QList<QSslError> &errors) {
        const QUrl url = reply->url();
        if (!TileDownloader::sslErrorsIgnorable(url, errors)) {
            qWarning() << "[SSL] tile cert refused for" << url.host()
                       << (errors.isEmpty() ? QString()
                                            : errors.first().errorString());
            return;   // 不忽略 → 请求失败，走既有失败/重试路径
        }
        qWarning() << "[SSL] tile cert issue ignored for" << url.host();
        reply->ignoreSslErrors();
    });
    m_paceTimer.setSingleShot(true);
    // 默认 120ms（≈8 请求/秒）：裸 UA 高频请求会触发高德服务端限流（403/
    // 连接重置/200+错误页），限流是"部分区域加载失败"的主要根因 —— 15ms
    // （66/s）的旧值跑一次预下载就会把整个 IP 拉黑几分钟，显示层同源同伤。
    // 可经 PLANMAP_TILE_PACE_MS 覆盖。
    m_paceTimer.setInterval(StartupConfig::tilePaceMs());
    connect(&m_paceTimer, &QTimer::timeout,
            this, &TileDownloader::downloadNext);
    // 失败重试的独立 500ms 延时（见 m_retryTimer 注释：不复用节流 timer）
    m_retryTimer.setSingleShot(true);
    connect(&m_retryTimer, &QTimer::timeout,
            this, &TileDownloader::downloadNext);

    // 缓存占用分片扫描（S-37）：0ms 间隔的链式单发，每 tick 处理固定条目
    m_sizeScanTimer.setInterval(0);
    connect(&m_sizeScanTimer, &QTimer::timeout,
            this, &TileDownloader::scanCacheSizeChunk);
}

bool TileDownloader::sslErrorsIgnorable(const QUrl &url,
                                        const QList<QSslError> &errors)
{
    static const QStringList kHosts = {
        QStringLiteral("autonavi.com"),
        QStringLiteral("amap.com"),
        QStringLiteral("bing.com"),
        QStringLiteral("virtualearth.net"),
        QStringLiteral("google.com"),
        QStringLiteral("googleapis.com"),
        QStringLiteral("gstatic.com"),
        QStringLiteral("tianditu.gov.cn")
    };
    const QString host = url.host().toLower();
    bool hostAllowed = false;
    for (const QString &suffix : kHosts) {
        if (host == suffix
                || host.endsWith(QLatin1Char('.') + suffix)) {
            hostAllowed = true;
            break;
        }
    }
    if (!hostAllowed) {
        return false;
    }
    for (const QSslError &error : errors) {
        switch (error.error()) {
        case QSslError::CertificateExpired:
        case QSslError::CertificateNotYetValid:
        case QSslError::SelfSignedCertificate:
        case QSslError::SelfSignedCertificateInChain:
            break;   // 现场时间漂移/自签节点：可用性优先
        default:
            return false;   // 主机名不符、链被替换等：直接失败
        }
    }
    return true;
}

TileDownloader::TileRange TileDownloader::rangeForRadius(double lat, double lon,
                                                         int zoom,
                                                         double radiusKm)
{
    TileRange range;
    // 只防 UB：1 << 负数未定义（estimateCount/QML 入参无守卫）。
    // zoom 0-2 是合法几何（全球/大洲级），不能钳掉——单测直接用 zoom 0；
    // 业务域 3..19 由 start()/estimateCount 各自钳位
    zoom = qBound(0, zoom, 22);
    const int maxN = 1 << zoom;

    // 入参防御：非有限值会让后续 floor(NaN)/除零变成 UB。
    // 纬度按 Web Mercator 有效域钳位 ±85.0511°（cos(±90°)=0 → mPerPx=0）
    if (!std::isfinite(lat)) {
        lat = 0.0;
    }
    if (!std::isfinite(lon)) {
        lon = 0.0;
    }
    if (!std::isfinite(radiusKm) || radiusKm < 0.0) {
        radiusKm = 0.0;
    }
    lat = qBound(-85.0511, lat, 85.0511);

    // 半径换算成该缩放级别下的像素跨度：
    // 地面分辨率 = 156543.03392 * cos(lat) / 2^z （米/像素，赤道处 156543）
    const qreal latRad = qDegreesToRadians(lat);
    const qreal mPerPx = 156543.03392 * std::cos(latRad) / qPow(2.0, zoom);
    const qreal radiusPx = mPerPx > 0.0 ? (radiusKm * 1000.0) / mPerPx : 0.0;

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
    // 与 start() 同款钳位：QML 直传的 zoom 无守卫，rangeForRadius 内部
    // 也钳了（1 << 负数是 UB），这里钳外层保证循环域一致
    zoomMin = qBound(3, zoomMin, 19);
    zoomMax = qBound(zoomMin, zoomMax, 19);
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
    // 新会话：旧会话在途 reply 的回调一律丢弃
    ++m_sessionId;
    // 复位重试态：cancel 时若正处重试延时中，m_retrying 会残留为 true——
    // 下次下载的首个瓦片失败就跳过重试（每瓦片重试 1 次的语义被破坏）
    m_retrying = false;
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
    // 作废旧会话并中止在途请求：否则旧 reply 迟到完成会按旧结果推进
    // 新会话（若用户取消后立即重新 start）
    ++m_sessionId;
    if (m_activeReply) {
        m_activeReply->abort();
    }
    m_queue.clear();
    m_paceTimer.stop();
    m_retryTimer.stop();
    emit progressChanged();
    emit finished(true);
    qInfo() << "[Tiles] offline pack cancelled at" << m_index << "/" << m_total;
}

bool TileDownloader::isTileContentOk(const QString &contentType, qint64 bytes)
{
    if (bytes <= 0) {
        return false;
    }
    // 高德瓦片为 image/jpeg（路网/卫星）；错误页是 text/html 或 application/json。
    // 只接受 image/*，其余一律视为服务端异常（限流/封禁/节点故障）。
    return contentType.startsWith(QStringLiteral("image/"), Qt::CaseInsensitive);
}

void TileDownloader::clearTileCache()
{
    if (m_nam.cache()) {
        m_nam.cache()->clear();
        qInfo() << "[Tiles] tile cache cleared by user";
    }
    // 缓存清空后占用归零，进行中的统计作废（S-37）
    m_sizeScanTimer.stop();
    m_sizeIterator.reset();
    m_sizeScanBytes = 0;
    if (m_cacheSizeMb != 0) {
        m_cacheSizeMb = 0;
        emit cacheSizeMbChanged();
    }
}

int TileDownloader::cacheSizeMB() const
{
    // 保留同步接口的语义已改为"读最近结果"（见头文件）；真正统计走
    // refreshCacheSize() 的分片扫描（S-37），打开设置页不再冻结主线程
    return m_cacheSizeMb;
}

void TileDownloader::refreshCacheSize()
{
    if (!m_sizeIterator.isNull()) {
        return;   // 已在统计：重复调用不重置进度
    }
    if (m_cacheDir.isEmpty()) {
        m_cacheSizeMb = 0;
        emit cacheSizeMbChanged();
        return;
    }
    m_sizeScanBytes = 0;
    m_sizeIterator.reset(new QDirIterator(
        m_cacheDir, QDir::Files | QDir::NoDotAndDotDot,
        QDirIterator::Subdirectories));
    emit cacheSizeMbChanged();   // computing 状态变化
    m_sizeScanTimer.start();
}

void TileDownloader::scanCacheSizeChunk()
{
    // 每 tick 2000 条：数万文件的目录分几十个事件循环切片完成，
    // 单片耗时可忽略；迭代推进必须先 next() 再取 fileInfo()
    const int kChunk = 2000;
    for (int i = 0; i < kChunk && !m_sizeIterator.isNull()
                         && m_sizeIterator->hasNext(); ++i) {
        m_sizeIterator->next();
        m_sizeScanBytes += m_sizeIterator->fileInfo().size();
    }
    if (!m_sizeIterator.isNull() && m_sizeIterator->hasNext()) {
        return;
    }
    m_sizeIterator.reset();
    m_sizeScanTimer.stop();
    m_cacheSizeMb = static_cast<int>(m_sizeScanBytes / (1024 * 1024));
    emit cacheSizeMbChanged();
}

void TileDownloader::downloadNext()
{
    if (!m_downloading) {
        return;
    }

    // 缓存命中走迭代而非递归：z12/13 层大量命中时（数千块），旧实现的
    // 同步自调用递归深度不可控（默认 1MB 栈接近临界）。
    while (m_index < m_queue.size()) {
        const TileJob job = m_queue.at(m_index);
        const QUrl url = tileUrl(job.z, job.x, job.y, job.satellite);

        // 已在缓存中的瓦片直接跳过（省流量：重跑补齐场景几乎零成本）。
        // 跳过不节流、立即处理下一个——z12/13 层大量命中时若仍走节流
        // 定时器，数百个命中会白等数秒，观感就是"进度条卡住"。
        if (m_nam.cache() && !m_nam.cache()->metaData(url).url().isEmpty()) {
            ++m_index;
            emit progressChanged();
            continue;
        }

        issueRequest(url);
        return;   // 异步：等回调驱动下一块
    }

    finishIfDone();
}

void TileDownloader::issueRequest(const QUrl &url)
{
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    QNetworkReply *reply = m_nam.get(request);
    m_activeReply = reply;
    // Qt 5.12 无 QNetworkRequest::setTransferTimeout（5.15 才引入）：
    // 自挂单发 QTimer 兜底，慢节点/半开连接 15s 后中止，走既有失败
    // 重试路径。timer 挂 reply 上，reply 析构时一并销毁
    QTimer *timeout = new QTimer(reply);
    timeout->setSingleShot(true);
    connect(timeout, &QTimer::timeout, reply, &QNetworkReply::abort);
    timeout->start(StartupConfig::tileRequestTimeoutMs());
    const quint64 session = m_sessionId;
    connect(reply, &QNetworkReply::finished, this, [this, reply, url, session]() {
        if (session != m_sessionId) {
            reply->deleteLater();   // 旧会话迟到回调：丢弃
            return;
        }
        handleReply(reply, url);
    });
}

void TileDownloader::handleReply(QNetworkReply *reply, const QUrl &url)
{
    if (m_activeReply == reply) {
        m_activeReply.clear();
    }
    reply->deleteLater();
    if (!m_downloading) {
        return;   // 已取消：后续瓦片不再继续
    }

    // 内容校验：200 但非图片 = 服务端异常页 —— QNAM 已把它写进共享缓存，
    // 必须立即 remove，否则显示层 PreferCache 命中即用、不重下，坏数据永久呈现。
    bool ok = reply->error() == QNetworkReply::NoError
        && isTileContentOk(reply->header(QNetworkRequest::ContentTypeHeader)
                               .toString(),
                           reply->bytesAvailable());
    // 落盘校验（S-19）：网络成功 ≠ 写进磁盘。缓存目录不可写/磁盘满时
    // QNetworkDiskCache 静默失败，界面却会显示"离线包已就绪"
    if (ok && m_nam.cache() && !m_nam.cache()->metaData(url).isValid()) {
        ok = false;
        qWarning("[Tiles] cache write missed z=%d x=%d y=%d",
                 m_queue.at(m_index).z, m_queue.at(m_index).x,
                 m_queue.at(m_index).y);
    }
    if (!ok && reply->error() == QNetworkReply::NoError
        && m_nam.cache()) {
        m_nam.cache()->remove(url);
    }

    if (ok) {
        m_retrying = false;
        ++m_index;
        emit progressChanged();
        m_paceTimer.start();   // 固定 120ms 节流（interval 恒定）
        return;
    }

    // 失败/坏内容：每瓦片重试 1 次（默认 500ms 后，限流瞬时抖动多数能过），
    // 重试仍失败计 failed 继续 —— 不阻塞队列。
    if (!m_retrying) {
        m_retrying = true;
        m_retryTimer.start(StartupConfig::tileRetryDelayMs());   // 独立重试 timer
        return;   // m_index 不动：downloadNext 重发同一 job
    }
    m_retrying = false;
    ++m_failed;
    qWarning("[Tiles] tile failed z=%d x=%d y=%d err=%d ct=%s",
             m_queue.at(m_index).z, m_queue.at(m_index).x,
             m_queue.at(m_index).y, static_cast<int>(reply->error()),
             qPrintable(reply->header(QNetworkRequest::ContentTypeHeader)
                            .toString()));
    ++m_index;
    emit progressChanged();
    m_paceTimer.start();
}

void TileDownloader::finishIfDone()
{
    const bool cancelled = !m_downloading;
    m_downloading = false;
    emit progressChanged();
    emit finished(cancelled);
    qInfo() << "[Tiles] offline pack done:" << m_index << "/"
            << m_total << "failed =" << m_failed;
}
