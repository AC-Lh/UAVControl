#include <QFont>
#include <QFile>
#include <cstdlib>
#include <QGuiApplication>
#include <QDebug>
#include <QMutex>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickImageProvider>
#include <QTextStream>
#include <QUrl>

#include "player/sessionplayer.h"

namespace {

// 诊断用：设置 PLANMAP_PLAYER_LOG=<文件路径> 时把 Qt 日志写入文件。
// GUI 子系统程序的日志默认进调试器，看不到——排查"双击闪退"靠它。
// 文件句柄常驻（原实现每条消息 open/close 文件，日志密集时开销大），
// 加锁保证跨线程日志安全；QtFatalMsg 先落盘再 abort，避免闪退日志丢失。
void fileMessageHandler(QtMsgType type, const QMessageLogContext &,
                        const QString &msg)
{
    static QMutex mutex;
    QMutexLocker locker(&mutex);
    static QFile f(qEnvironmentVariable("PLANMAP_PLAYER_LOG"));
    if (!f.isOpen()) {
        if (!f.open(QIODevice::Append | QIODevice::Text)) {
            return;
        }
    }
    QTextStream ts(&f);
    ts.setCodec("UTF-8");
    ts << msg << "\n";
    ts.flush();
    f.flush();
    if (type == QtFatalMsg) {
        abort();
    }
}

} // namespace

// 独立复盘播放器入口（2026-12-14）：不启动地面站，双击即可打开一次飞行。
// 数据与视频共用 SessionPlayer 的 25 帧主时钟，保证画面与遥测同步。
int main(int argc, char *argv[])
{
    QCoreApplication::setAttribute(Qt::AA_EnableHighDpiScaling);

    if (!qEnvironmentVariable("PLANMAP_PLAYER_LOG").isEmpty()) {
        qInstallMessageHandler(fileMessageHandler);
    }

    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("PlanMapPlayer"));
    app.setOrganizationName(QStringLiteral("PlanMap"));
    app.setFont(QFont(QStringLiteral("Microsoft YaHei")));

    // 播放器对象声明在引擎之前：保证析构时 QML 图像供给器不再摸到它
    SessionPlayer player;

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("session"),
                            player.createImageProvider());
    engine.rootContext()->setContextProperty(QStringLiteral("sessionPlayer"),
                                             &player);
    // 会话根目录给 QML 直接显示
    engine.rootContext()->setContextProperty(QStringLiteral("sessionsRoot"),
                                             player.sessionsRoot());

    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty()) {
        return -1;
    }

    // 命令行直达：PlanMapPlayer.exe --open <会话名>
    // 供地面站"用播放器打开"调用，也便于排查打不开的问题（配合日志）。
    QString autoOpen;
    for (int i = 1; i + 1 < argc; ++i) {
        if (QString::fromLocal8Bit(argv[i]) == QStringLiteral("--open")) {
            autoOpen = QString::fromLocal8Bit(argv[i + 1]);
            break;
        }
    }
    if (!autoOpen.isEmpty()) {
        const bool ok = player.openSession(autoOpen);
        qInfo() << "[Player] open" << autoOpen << "ok=" << ok
                << "status=" << player.statusText()
                << "durationMs=" << player.durationMs()
                << "hasVideo=" << player.hasVideo();
    }

    return app.exec();
}
