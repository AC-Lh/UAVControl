#include "videoimageprovider.h"

VideoImageProvider::VideoImageProvider(VideoController *controller)
    : QQuickImageProvider(QQuickImageProvider::Image)
    , m_controller(controller)
{
}

QImage VideoImageProvider::requestImage(const QString &id, QSize *size,
                                        const QSize &requestedSize)
{
    Q_UNUSED(id)
    Q_UNUSED(requestedSize)
    const QImage image = m_controller ? m_controller->frame() : QImage();
    if (size)
        *size = image.size();
    return image;
}
