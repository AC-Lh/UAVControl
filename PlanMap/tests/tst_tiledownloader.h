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
};
