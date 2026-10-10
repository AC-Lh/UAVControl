#include "tst_tiledownloader.h"

#include "map/tiledownloader.h"

#include <QtTest>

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
    TileDownloader downloader(nullptr);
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
