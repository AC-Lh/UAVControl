#pragma once

#include <QAbstractNetworkCache>
#include <QNetworkAccessManager>
#include <QObject>
#include <QTimer>
#include <QUrl>
#include <QVector>

// 瓦片离线包预下载器。
//
// 背景：地图缓存是"浏览即落盘"（TileCacheAccessManager 强制 PreferCache），
// 未浏览过的瓦片自动联网下载，断网时已浏览区域仍可用。本类把指定圆形区域 +
// 缩放级别的瓦片批量下载进共享磁盘缓存（与显示层同一个 QNetworkDiskCache），
// 完成后该区域完全离线可用。
//
// 关键约束：URL 必须与 qml/main.qml 的 tileSourceUrl 逐字符一致
//（含子域轮换与 quadkey），否则缓存键不匹配，下载了显示层也读不到。
// 2026-11-12 起支持图源家族（gaode/google/bing；天地图与 OSM 已删除），
// 由调用方按当前 mapSource 传入 sourceFamily；改 URL 模板时两处必须同步。
//
// 下载策略：串行 + 120ms 节流（避免打爆 DNS/连接池与服务端限流），
// 失败每瓦片重试 1 次后计数（重跑一遍即可补齐：已缓存的瓦片秒过）。
class TileDownloader : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool downloading READ downloading NOTIFY progressChanged)
    Q_PROPERTY(int done READ done NOTIFY progressChanged)
    Q_PROPERTY(int total READ total NOTIFY progressChanged)
    Q_PROPERTY(int failed READ failed NOTIFY progressChanged)
    // 共享磁盘缓存目录（设置页"关于/地图"展示用）。目录在构造时确定，
    // 运行期不变，故 CONSTANT。
    Q_PROPERTY(QString cacheDirectory READ cacheDirectory CONSTANT)

public:
    // sharedCache：与 QML 显示层共享的缓存（main.cpp 里全局唯一互斥包装实例，
    // 类型是 QAbstractNetworkCache——QNetworkDiskCache 经 LockedDiskCache 包装）。
    // cacheDir：缓存目录（设置页展示用；包装类不透出 cacheDirectory）
    explicit TileDownloader(QAbstractNetworkCache *sharedCache,
                            const QString &cacheDir,
                            QObject *parent = nullptr);

    bool downloading() const { return m_downloading; }
    // 进度 = 已处理数（含缓存命中与失败）。统一由 m_index 驱动——
    // 曾经分设 m_done 导致进度条绑定的 done 恒为 0（"进度条不动"）。
    int done() const { return m_index; }
    int total() const { return m_total; }
    int failed() const { return m_failed; }

    // 区域预下载。includeRoadmap/includeSatellite 对应普通与卫星两层。
    // sourceFamily："gaode"/"google"/"bing"（默认 gaode）。
    Q_INVOKABLE void start(double centerLat, double centerLon,
                           int zoomMin, int zoomMax, double radiusKm,
                           bool includeRoadmap, bool includeSatellite,
                           const QString &sourceFamily);
    Q_INVOKABLE void cancel();

    // 预估瓦片数（UI 显示用，与 start 同参数）
    Q_INVOKABLE int estimateCount(double centerLat, double centerLon,
                                  int zoomMin, int zoomMax,
                                  double radiusKm) const;

    // 清空共享瓦片缓存：坏缓存（限流期被缓存的 200+非图片响应）无法自愈
    //（显示层 PreferCache 命中即用、不重下），这是唯一的自愈入口
    Q_INVOKABLE void clearTileCache();

    // 缓存目录（设置页展示；构造后不变）
    QString cacheDirectory() const { return m_cacheDir; }

    // 磁盘缓存占用（MB，向下取整）。设置页打开时调用一次即可——
    // 递归遍历数万小文件在机械盘上可达百毫秒级，不要绑到高频刷新处。
    Q_INVOKABLE int cacheSizeMB() const;

    // 瓦片响应有效性：Content-Type 必须是图片、字节数必须非零。
    // 高德限流/封禁时可能返回 200 + HTML/JSON 错误页 —— QNAM 会把 200
    // 自动写入共享缓存，显示层 PreferCache 命中即用、不重下，坏数据就永久呈现。
    static bool isTileContentOk(const QString &contentType, qint64 bytes);

    // Web Mercator 换算（与 main.qml lngToPixelX/latToPixelY 同公式）。
    // 独立成静态方法便于单测。
    struct TileRange {
        int xMin = 0;
        int xMax = 0;
        int yMin = 0;
        int yMax = 0;
        int count() const { return (xMax - xMin + 1) * (yMax - yMin + 1); }
    };
    static TileRange rangeForRadius(double lat, double lon, int zoom,
                                    double radiusKm);

    // URL 工厂（静态可测）：必须与 qml/main.qml tileSourceUrl 逐字符一致。
    // 缓存键 = 完整 URL，两处任何差异（子域/参数顺序/大小写）都会让
    // 预下载的瓦片显示层读不到。
    static QUrl tileUrlFor(int zoom, int x, int y, bool satellite,
                           const QString &sourceFamily);

signals:
    void progressChanged();
    void finished(bool cancelled);

private slots:
    void downloadNext();

private:
    QUrl tileUrl(int zoom, int x, int y, bool satellite) const;
    // Bing quadkey（MSDN 标准算法，与小写 qml tileQuadKey 一致）
    static QString quadKeyFor(int x, int y, int zoom);

    QNetworkAccessManager m_nam;
    QTimer m_paceTimer;
    // 失败重试的独立延时器：不能用 m_paceTimer.start(500) 兼职——
    // QTimer::start(int) 会永久改写 interval，首次重试后节流间隔就被
    // 从 120ms 污染成 500ms（下载速度掉 4 倍）。
    QTimer m_retryTimer;
    struct TileJob {
        int z = 0;
        int x = 0;
        int y = 0;
        bool satellite = false;
    };
    QVector<TileJob> m_queue;
    int m_index = 0;
    int m_total = 0;
    int m_failed = 0;
    bool m_downloading = false;
    bool m_retrying = false;   // 当前 job 已重试过一次（每瓦片最多重试 1 次）
    QString m_cacheDir;        // 共享缓存目录（构造时从 sharedCache 记录）
    // 本次下载的图源家族（start 时写入，tileUrl 读取）
    QString m_family = QStringLiteral("gaode");
};
