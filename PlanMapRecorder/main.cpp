#include <QFont>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>

#include "src/recordengine.h"
#include "src/replayplayer.h"

// PlanMapRecorder 入口（2026-12-22）：
// 按配置表把多路组播（视频 / 下行 / 上行）原样记录成 500MB 分块 bin，
// 并可按原始时间戳把记录重发回目的组播。不依赖 PlanMap 的其它模块。
int main(int argc, char *argv[])
{
    QCoreApplication::setAttribute(Qt::AA_EnableHighDpiScaling);

    QGuiApplication app(argc, argv);
    app.setOrganizationName(QStringLiteral("PlanMap"));
    app.setApplicationName(QStringLiteral("PlanMapRecorder"));
    app.setApplicationDisplayName(QStringLiteral("链路记录与回放"));
    app.setFont(QFont(QStringLiteral("Microsoft YaHei")));

    // 深色 Material 样式：这是现场用的工具，暗环境长时间盯屏
    QQuickStyle::setStyle(QStringLiteral("Material"));

    RecordEngine engine;
    ReplayPlayer replay(engine.recordsRoot());

    QQmlApplicationEngine qml;
    qml.rootContext()->setContextProperty(QStringLiteral("recorder"), &engine);
    qml.rootContext()->setContextProperty(QStringLiteral("replay"), &replay);
    qml.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (qml.rootObjects().isEmpty()) {
        return -1;
    }
    return app.exec();
}
