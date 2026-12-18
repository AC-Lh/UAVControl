#pragma once

#include <QQmlNetworkAccessManagerFactory>

class QAbstractNetworkCache;

// 瓦片磁盘缓存与 QML 网络栈（2026-12-16 自 main.cpp 迁出，拆分方案见
// docs/main架构拆分分析-20261216.md）。
//
// 不变量（随代码搬入 tilecachestack.cpp，改动前先读）：
//   · sharedTileCache() 是进程级唯一缓存实例——QML 显示层与 TileDownloader
//     （离线包预下载）必须读写同一个缓存，多个实例指向同一目录会互相破坏
//     缓存索引；
//   · 缓存 backend 由 LockedDiskCache 独占持有并在析构里释放，禁止再挂
//     父对象（曾因 qApp 与 wrapper 双重持有导致正常退出即堆破坏）；
//   · QML 工厂的 create() 在 QQuickPixmapReader 独立线程被调，跨线程的
//     缓存表操作靠互斥量串行化。
namespace TileCacheStack {

// 进程级共享磁盘缓存（目录来自 AppPaths::tileCacheDir()，2 GB 上限，
// 详见实现内注释）。
QAbstractNetworkCache *sharedTileCache();

// 过滤 Qt 5.12 QNetworkDiskCache 缓存命中路径的良性警告
//（_q_startOperation ...）。必须在 engine 初始化之前安装，
// 保证首批瓦片请求已经在过滤之下。
void installTileCacheMessageFilter();

} // namespace TileCacheStack

// QML Image 网络加载工厂：PreferCache + 共享磁盘缓存 + SSL 白名单兜底。
// 经 engine.setNetworkAccessManagerFactory() 安装，且必须在 engine.load()
// 之前安装。
class CachingNetworkAccessManagerFactory : public QQmlNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager *create(QObject *parent) override;
};
