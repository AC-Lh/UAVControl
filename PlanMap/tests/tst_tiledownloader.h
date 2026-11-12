#pragma once

#include <QObject>

class TestTileDownloader : public QObject
{
    Q_OBJECT
private slots:
    // 范围计算：几何正确性 + 边界 clamp + 数量估算
    void rangeCoversExpectedTiles();
    void rangeClampsToWorldBounds();
    void estimateSumsAcrossZooms();
    // 瓦片响应有效性：坏缓存防线（限流的 200+错误页不得进共享缓存）
    void tileContentValidationRejectsNonImages();
    // URL 工厂逐源校验（2026-11-12）：必须与 main.qml tileSourceUrl 逐字符一致，
    // 否则预下载写入的缓存键显示层永远读不到（Bing/Google 缓存问题的根因）。
    void urlFactoryMatchesDisplayTemplates();
};
