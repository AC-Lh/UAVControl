#ifndef TILEPROVIDER_H
#define TILEPROVIDER_H

#include <QQuickImageProvider>
#include <QImage>

class TileProvider : public QQuickImageProvider
{
public:
    explicit TileProvider(bool satellite);
    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override;

private:
    bool m_satellite;
    QImage fetchTile(const QString &url);
    void mergeOverlay(QImage &base, const QImage &overlay);
};

#endif // TILEPROVIDER_H