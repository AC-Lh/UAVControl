#include <QGuiApplication>
#include <QImage>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickWindow>
#include <QSslCertificate>
#include <QSslConfiguration>
#include <QSslSocket>
#include <QTimer>
#include <QUrl>

int main(int argc, char *argv[])
{
    QCoreApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication app(argc, argv);

    // 可选：加载私有 CA 证书，使 Qt 能校验 HTTPS 服务端证书（HWM_CA_CERT）。
    const QString caPath = qEnvironmentVariable("HWM_CA_CERT");
    if (!caPath.isEmpty()) {
        const QList<QSslCertificate> certs = QSslCertificate::fromPath(caPath);
        if (!certs.isEmpty()) {
            QSslConfiguration cfg = QSslConfiguration::defaultConfiguration();
            cfg.setCaCertificates(certs);
            cfg.setPeerVerifyMode(QSslSocket::VerifyPeer);
            QSslConfiguration::setDefaultConfiguration(cfg);
            QSslSocket::addDefaultCaCertificates(caPath);
        }
    }

    QQmlApplicationEngine engine;
    QString apiBase = qEnvironmentVariable("HWM_API_BASE");
    if (apiBase.isEmpty())
        apiBase = qEnvironmentVariable("HWM_DEMO_API", "http://127.0.0.1:18443");
    engine.rootContext()->setContextProperty(QStringLiteral("demoApiBase"), apiBase);
    const bool smokeMode = qEnvironmentVariableIntValue("HWM_DEMO_SMOKE") == 1;
    engine.rootContext()->setContextProperty(QStringLiteral("demoSmokeMode"), smokeMode);
    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty())
        return -1;

    // 仅用于自动化冒烟：加载成功后定时退出。
    const int autoClose = qEnvironmentVariableIntValue("HWM_DEMO_AUTOCLOSE_MS");
    if (autoClose > 0)
        QTimer::singleShot(autoClose, &app, &QCoreApplication::quit);

    // 仅用于自动化冒烟：抓取一张窗口截图便于检查布局。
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
