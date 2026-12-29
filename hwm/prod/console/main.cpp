#include <QGuiApplication>
#include <QImage>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSslCertificate>
#include <QSslConfiguration>
#include <QSslSocket>
#include <QTimer>
#include <QUrl>

#include "serversidecar.h"
#include "themesettings.h"
#include "uploadbridge.h"

int main(int argc, char *argv[])
{
#if QT_VERSION < QT_VERSION_CHECK(6, 0, 0)
    QCoreApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
#endif
    QGuiApplication app(argc, argv);
    QGuiApplication::setApplicationName(QStringLiteral("HWM Console"));
    QGuiApplication::setOrganizationName(QStringLiteral("HWM"));
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    const QString caPath = qEnvironmentVariable("HWM_CA_CERT");
    if (!caPath.isEmpty()) {
        const QList<QSslCertificate> certs = QSslCertificate::fromPath(caPath);
        if (!certs.isEmpty()) {
            QSslConfiguration cfg = QSslConfiguration::defaultConfiguration();
            cfg.setCaCertificates(certs);
            cfg.setPeerVerifyMode(QSslSocket::VerifyPeer);
            QSslConfiguration::setDefaultConfiguration(cfg);
        }
    }

    ThemeSettings themeSettings;
    EmbeddedServer embeddedServer;
    embeddedServer.start();
    QObject::connect(&app, &QGuiApplication::aboutToQuit, [&embeddedServer]() {
        embeddedServer.stop();
    });
    QQmlApplicationEngine engine;
    QString apiBase = qEnvironmentVariable("HWM_API_BASE");
    if (apiBase.isEmpty())
        apiBase = qEnvironmentVariable("HWM_DEMO_API", "http://127.0.0.1:18444");
    engine.rootContext()->setContextProperty(QStringLiteral("demoApiBase"), apiBase);
    QString apiToken = qEnvironmentVariable("HWM_API_TOKEN");
    if (apiToken.isEmpty())
        apiToken = qEnvironmentVariable("HWM_MGMT_TOKEN");
    engine.rootContext()->setContextProperty(QStringLiteral("demoApiToken"), apiToken);
    engine.rootContext()->setContextProperty(QStringLiteral("themeSettings"), &themeSettings);
    const bool smokeMode = qEnvironmentVariableIntValue("HWM_DEMO_SMOKE") == 1;
    engine.rootContext()->setContextProperty(QStringLiteral("demoSmokeMode"), smokeMode);
    UploadBridge uploadBridge;
    engine.rootContext()->setContextProperty(QStringLiteral("uploadBridge"), &uploadBridge);
    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty())
        return -1;

    const int autoClose = qEnvironmentVariableIntValue("HWM_DEMO_AUTOCLOSE_MS");
    if (autoClose > 0)
        QTimer::singleShot(autoClose, &app, &QCoreApplication::quit);

    const QString shotPath = qEnvironmentVariable("HWM_DEMO_SHOT");
    if (!shotPath.isEmpty()) {
        int shotMs = qEnvironmentVariableIntValue("HWM_DEMO_SHOT_MS");
        if (shotMs <= 0)
            shotMs = 3000;
        QTimer::singleShot(shotMs, &app, [&engine, shotPath]() {
            if (engine.rootObjects().isEmpty())
                return;
            if (auto *win = qobject_cast<QQuickWindow *>(engine.rootObjects().first()))
                win->grabWindow().save(shotPath);
        });
    }
    return app.exec();
}
