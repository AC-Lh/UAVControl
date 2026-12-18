#include "map/tilecachestack.h"

#include <QAbstractNetworkCache>
#include <QDebug>
#include <QGuiApplication>
#include <QMutex>
#include <QNetworkAccessManager>
#include <QNetworkDiskCache>
#include <QNetworkReply>
#include <QNetworkRequest>

#include "core/apppaths.h"
#include "map/tiledownloader.h"

namespace {

// 瓦片是"内容永不变"的资源：同一 z/x/y 永远是同一张图。PreferCache 的语义是
// 「缓存有就直接用（无论是否过期），没有才走网络」—— 于是浏览过一次的区域永久落盘，
// 断网启动也能正常出图、规划、飞行；未缓存的瓦片自动联网下载。
//
// 曾经用过 AlwaysCache：语义是「只读缓存，绝不碰网络」，缓存未命中时 Qt 5.12
// 不会回退网络而是直接报 ContentNotFoundError —— 首次浏览（缓存必然为空）时
// 所有瓦片全部失败，地图永久全白；且失败路径不写缓存，永远无法自愈。
// 实测复现：最小 QNAM 程序对同一高德 URL，AlwaysCache+空缓存 = ContentNotFoundError，
// PreferCache = HTTP 200。故改为 PreferCache。
// 只对高德域名启用，不影响将来可能加入的其它 HTTP 调用。
class TileCacheAccessManager : public QNetworkAccessManager
{
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &originalRequest,
                                 QIODevice *outgoingData) override
    {
        if (op == GetOperation
            && originalRequest.url().host().contains(QStringLiteral("autonavi.com"))) {
            QNetworkRequest req(originalRequest);
            req.setAttribute(QNetworkRequest::CacheLoadControlAttribute,
                             QNetworkRequest::PreferCache);
            return QNetworkAccessManager::createRequest(op, req, outgoingData);
        }
        return QNetworkAccessManager::createRequest(op, originalRequest, outgoingData);
    }
};

// QNetworkDiskCache 的互斥包装：全部缓存表操作（prepare/data/insert/
// remove/metaData/clear）跨 GUI 线程与 QQuickPixmapReader 线程共享单实例，
// 无锁并发是结构性数据竞争（见 sharedTileCache 注释）。
// backend 的内部过期 timer 不经此锁，剩余窗口极小且 Qt 5.12 无从根治。
// 注：Qt 5.12 的 prepare() 返回 QIODevice*，其后续写入发生在调用方线程
// 锁外——锁保护的是缓存表结构操作本身。
class LockedDiskCache : public QAbstractNetworkCache
{
public:
    LockedDiskCache(QNetworkDiskCache *backend, QObject *parent)
        : QAbstractNetworkCache(parent)
        , m_backend(backend)
    {
    }
    ~LockedDiskCache() override { delete m_backend; }

    QNetworkCacheMetaData metaData(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->metaData(url);
    }
    void updateMetaData(const QNetworkCacheMetaData &metaData) override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->updateMetaData(metaData);
    }
    QIODevice *data(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->data(url);
    }
    bool remove(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->remove(url);
    }
    qint64 cacheSize() const override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->cacheSize();
    }
    void clear() override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->clear();
    }
    void insert(QIODevice *device) override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->insert(device);
    }
    QIODevice *prepare(const QNetworkCacheMetaData &metaData) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->prepare(metaData);
    }

private:
    mutable QMutex m_mutex;
    QNetworkDiskCache *m_backend;
};

// Qt 5.12 已知良性警告：QNetworkDiskCache + PreferCache/AlwaysCache 命中缓存时，
// _q_startOperation 会同时走"缓存后端同步完成"与"常规启动"两条路径，
// 于是每个缓存瓦片打一条日志。瓦片照常出图，Qt 5.12 已 EOL 不会再修。
// 这里按完整消息文本精确过滤这一条，其余日志原样转发给默认处理器 ——
// 本应用里 QNetworkReplyImpl 只有瓦片一个用户，不会误吞别处的真实问题。
QtMessageHandler g_defaultMessageHandler = nullptr;

void tileCacheWarningFilter(QtMsgType type, const QMessageLogContext &context,
                            const QString &message)
{
    if (message.contains(QStringLiteral("_q_startOperation was called more than once")))
        return;
    if (g_defaultMessageHandler)
        g_defaultMessageHandler(type, context, message);
}

// 给 QML 的 Image 网络加载装磁盘缓存。
// 不装的话只有 QML 内存图像缓存（默认约 2 MB ≈ 8 张 256×256 瓦片），
// 而一个 1600×900 窗口需要约 28 张 —— 平移时瓦片会被反复重新下载。
//
// 缓存是全局共享单例：QML 显示层与 TileDownloader（离线包预下载）必须
// 读写同一个缓存实例——多个实例指向同一目录会互相破坏缓存索引。共享后，
// 预下载的瓦片显示层直接 PreferCache 命中。
//
// 线程模型：Qt 5.12 的 QQuickPixmapReader 是独立线程，工厂 create() 在该
// 线程被调用，显示层 NAM 的缓存命中/写入跑在 reader 线程；TileDownloader
// 的 metaData/remove/clear/下载写入跑在 GUI 线程。QNetworkDiskCache 无内部
// 锁，两线程并发访问同一实例是数据竞争（QCache 结构性破坏，症状即下文
// 记录的"命中路径访问冲突"）。LockedDiskCache 用互斥量把全部缓存表操作
// 串行化——backend 内部的容量过期 timer 仍有极小窗口（Qt 5.12 无从根治），
// 但高频 per-tile 路径的竞争面已消除。
QAbstractNetworkCache *g_tileCache = nullptr;

} // namespace

namespace TileCacheStack {

QAbstractNetworkCache *sharedTileCache()
{
    if (!g_tileCache) {
        // backend 不挂父对象：它由 LockedDiskCache 独占持有并在析构里释放。
        // 曾同时把 qApp 设为 backend 的父对象，导致 qApp 先删 backend、
        // wrapper 析构再 delete 一次（正常退出即堆破坏）。
        auto *disk = new QNetworkDiskCache(nullptr);
        disk->setCacheDirectory(AppPaths::tileCacheDir());
        // QNetworkDiskCache 默认只有 50 MB，对瓦片地图远远不够。
        // 一张瓦片约 30-80 KB，2 GB 可存数万张，足以覆盖常用作业区域。
        disk->setMaximumCacheSize(2LL * 1024 * 1024 * 1024);
        g_tileCache = new LockedDiskCache(disk, qApp);
        qInfo() << "[Tiles] disk cache at" << disk->cacheDirectory()
                << "max" << (disk->maximumCacheSize() / (1024 * 1024)) << "MB"
                << "(cache-first: browsed tiles work offline)";
    }
    return g_tileCache;
}

void installTileCacheMessageFilter()
{
    g_defaultMessageHandler = qInstallMessageHandler(tileCacheWarningFilter);
}

} // namespace TileCacheStack

QNetworkAccessManager *CachingNetworkAccessManagerFactory::create(QObject *parent)
{
    auto *nam = new TileCacheAccessManager(parent);
    nam->setCache(TileCacheStack::sharedTileCache());
    // sslErrors 显式处理：Qt 默认（信号无人接）整个请求静默失败。
    // 瓦片源是公开 CDN，证书异常多因现场系统时间漂移/节点轮换，
    // 地图可用性优先——显式忽略并留日志
    QObject::connect(nam, &QNetworkAccessManager::sslErrors, nam,
                     [](QNetworkReply *reply, const QList<QSslError> &errors) {
        const QUrl url = reply->url();
        if (!TileDownloader::sslErrorsIgnorable(url, errors)) {
            qWarning() << "[SSL] tile cert refused for" << url.host()
                       << (errors.isEmpty() ? QString()
                                            : errors.first().errorString());
            return;   // 不忽略：请求失败并进入显示层失败计数
        }
        qWarning() << "[SSL] tile cert issue ignored for" << url.host();
        reply->ignoreSslErrors();
    });
    return nam;
}
