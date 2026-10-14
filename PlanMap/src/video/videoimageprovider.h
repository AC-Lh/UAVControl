#pragma once

#include <QQuickImageProvider>

#include "videocontroller.h"

// 视频帧的 QML Image 供给器。
//
// QML 侧每解出一帧改一次 source（"image://video/<frameId>"），引擎
// 随即调 requestImage 同步返回最新帧（QImage 隐式共享，零拷贝）。
//
// 所有权：QQmlEngine::addImageProvider 接管（引擎析构时删除），
// 只能 heap 构造。
class VideoImageProvider : public QQuickImageProvider
{
public:
    explicit VideoImageProvider(VideoController *controller);

    QImage requestImage(const QString &id, QSize *size,
                        const QSize &requestedSize) override;

private:
    VideoController *m_controller = nullptr;
};
