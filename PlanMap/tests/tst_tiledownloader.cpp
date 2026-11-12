#include "tst_tiledownloader.h"

#include "map/tiledownloader.h"

#include <QtTest>

// 瓦片响应有效性：坏缓存防线。
// 限流/封禁时高德可能返回 200 + HTML/JSON 错误页，QNAM 会把 200 自动写入
// 共享缓存，而显示层 PreferCache 命中即用、不重下 —— 校验函数必须只放行 image/*。
void TestTileDownloader::tileContentValidationRejectsNonImages()
{
    // 放行：合法图片类型 + 非零体积
    QVERIFY(TileDownloader::isTileContentOk(QStringLiteral("image/jpeg"), 30000));
    QVERIFY(TileDownloader::isTileContentOk(QStringLiteral("image/png"), 1000));
    QVERIFY(TileDownloader::isTileContentOk(QStringLiteral("Image/JPEG"), 500));   // 大小写不敏感

    // 拒绝：服务端异常页与空响应
    QVERIFY(!TileDownloader::isTileContentOk(QStringLiteral("text/html"), 500));
    QVERIFY(!TileDownloader::isTileContentOk(QStringLiteral("application/json"), 80));
    QVERIFY(!TileDownloader::isTileContentOk(QString(), 100));
    QVERIFY(!TileDownloader::isTileContentOk(QStringLiteral("image/jpeg"), 0));
    QVERIFY(!TileDownloader::isTileContentOk(QStringLiteral("image/jpeg"), -1));
}

// 瓦片范围计算的纯几何验证（不发任何网络请求）。
// 换算公式必须与 main.qml 的 lngToPixelX/latToPixelY 一致——
// 否则预下载的瓦片显示层读不到（缓存键不匹配）。
void TestTileDownloader::rangeCoversExpectedTiles()
{
    // zoom 0：全球一张瓦片，任何半径都落在 (0,0)
    const TileDownloader::TileRange z0 =
        TileDownloader::rangeForRadius(39.9, 116.4, 0, 5.0);
    QCOMPARE(z0.xMin, 0);
    QCOMPARE(z0.xMax, 0);
    QCOMPARE(z0.yMin, 0);
    QCOMPARE(z0.yMax, 0);

    // zoom 15、北京、5 km：每瓦片地面约 1.19 km（赤道修正后），
    // 半径 5 km → 约 9 个瓦片宽；范围应为奇数边长左右、中心在附近
    const TileDownloader::TileRange z15 =
        TileDownloader::rangeForRadius(39.9042, 116.4074, 15, 5.0);
    QVERIFY(z15.xMax >= z15.xMin);
    QVERIFY(z15.yMax >= z15.yMin);
    const int w = z15.xMax - z15.xMin + 1;
    const int h = z15.yMax - z15.yMin + 1;
    // 5km / 1.19km ≈ 4.2 个瓦片半径 → 8-10 个瓦片宽（经度方向随纬度收窄更大）
    QVERIFY2(w >= 6 && w <= 12, qPrintable(QString("width = %1").arg(w)));
    QVERIFY2(h >= 6 && h <= 12, qPrintable(QString("height = %1").arg(h)));
}

// 世界边界：极区/反经线外不越界（y 钳制到 [0, 2^z-1]）
void TestTileDownloader::rangeClampsToWorldBounds()
{
    // 北极高纬 + 大半径：yMin 会被钳到 0，不得为负
    const TileDownloader::TileRange north =
        TileDownloader::rangeForRadius(84.0, 0.0, 8, 500.0);
    QVERIFY(north.yMin >= 0);
    QVERIFY(north.yMax < (1 << 8));
    QVERIFY(north.xMin >= 0);
    QVERIFY(north.xMax < (1 << 8));
}

// 多层级估算 = 各层之和（与 UI 预估文本的一致性基础）
void TestTileDownloader::estimateSumsAcrossZooms()
{
    TileDownloader downloader(nullptr, QString());
    const int zMin = 14, zMax = 16;
    int manual = 0;
    for (int z = zMin; z <= zMax; ++z) {
        manual += TileDownloader::rangeForRadius(
                    39.9042, 116.4074, z, 2.0).count();
    }
    QCOMPARE(downloader.estimateCount(39.9042, 116.4074, zMin, zMax, 2.0),
             manual);
    QVERIFY(manual > 0);
}

// URL 工厂逐源校验（2026-11-12）：
// 预下载与显示层共用同一个磁盘缓存，缓存键 = 完整 URL。任何字符差异
//（子域公式/参数顺序/扩展名/quadkey）都会导致"下载完成但地图仍空白"。
// 这组断言即是 main.qml tileSourceUrl 的镜像，改模板必须两处同步。
// 天地图/OSM 已于 2026-11-12 移除，不再有对应分支。
void TestTileDownloader::urlFactoryMatchesDisplayTemplates()
{
    const int z = 5, x = 26, y = 12;   // srv = (26+12)%4+1 = 3

    // 高德路网 / 卫星（与既有实现逐字符一致）
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, false,
                                        QStringLiteral("gaode")).toString(),
             QStringLiteral("https://webrd03.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=26&y=12&z=5"));
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, true,
                                        QStringLiteral("gaode")).toString(),
             QStringLiteral("https://webst03.is.autonavi.com/appmaptile?style=6&x=26&y=12&z=5"));

    // Google：mt 子域 = (x+y)%4，lyrs=m/s
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, false,
                                        QStringLiteral("google")).toString(),
             QStringLiteral("https://mt2.google.com/vt/lyrs=m&x=26&y=12&z=5"));
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, true,
                                        QStringLiteral("google")).toString(),
             QStringLiteral("https://mt2.google.com/vt/lyrs=s&x=26&y=12&z=5"));

    // Bing：quadkey(26,12,5) = 13210，路网 png / 影像 jpeg，固定 ?g=1
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, false,
                                        QStringLiteral("bing")).toString(),
             QStringLiteral("https://ecn.t2.tiles.virtualearth.net/tiles/r13210.png?g=1"));
    QCOMPARE(TileDownloader::tileUrlFor(z, x, y, true,
                                        QStringLiteral("bing")).toString(),
             QStringLiteral("https://ecn.t2.tiles.virtualearth.net/tiles/a13210.jpeg?g=1"));
}
