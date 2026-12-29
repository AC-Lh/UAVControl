#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QDebug>
#include <QFont>
#include <QWindow>

#include "core/flightrecorder.h"
#include "core/serviceassembly.h"
#include "core/startupconfig.h"
#include "map/tilecachestack.h"
#include "player/sessionplayer.h"
#include "video/playbackcontroller.h"
#include "video/videocontroller.h"
#include "video/videorecorder.h"

namespace {

// ---------------- 窗口接线 ----------------

// 无边框参数绑定（load 后主窗口才存在）：
//   标题栏 32 = 顶部状态栏高度；整条 HTCAPTION 可拖动；
//   左端豁免 96 = 设置页"‹ 返回"按钮；右端初始豁免 76 = 顶栏系统按钮组。
// 初始豁免会覆盖 QML 在加载期算好的动态右端豁免（安全检测徽章/告警胶囊），
// 窗口就绪后让 QML 依当前徽章实际宽度重算一次。
void applyFramelessWindow(FramelessHelper &helper, QQmlApplicationEngine &engine)
{
    QWindow *mainWindow = qobject_cast<QWindow *>(engine.rootObjects().first());
    if (!mainWindow)
        return;
    helper.setWindow(mainWindow);
    helper.setTitleBarHeight(32);
    helper.setCaptionExcludeRight(76);
    helper.setCaptionExcludeLeft(96);
    helper.setResizeBorder(6);
    if (QObject *rootObject = engine.rootObjects().first())
        QMetaObject::invokeMethod(rootObject, "syncAlarmBarCaptionExclude");
}

// 会话录像 ↔ 图传跨域接线（core × video）：飞行数据会话开录时让同批
// 视频写进同一目录。块小且仅一处调用，留在 main.cpp 具名函数，不独立成模块。
void wireSessionRecording(FlightRecorder &recorder, VideoController &videoStream)
{
    VideoRecorder *vr = qobject_cast<VideoRecorder *>(videoStream.recorder());
    if (!vr)
        return;

    // 一次飞行一个文件夹（2026-12-14）：数据开录即让同批视频写进同一目录，
    // 数据封口即收视频。视频晚于数据连上时，streaming 变true 再补一次启动。
    QObject::connect(&recorder, &FlightRecorder::sessionStarted,
                     vr, [&videoStream, &recorder, vr](const QString &dir) {
        vr->setOutputDir(dir);
        if (!recorder.paused() && videoStream.streaming() && !vr->recording())
            vr->start();
    });
    QObject::connect(&recorder, &FlightRecorder::sessionFinished,
                     vr, [vr](const QString &) {
        if (vr->recording())
            vr->stop();
        vr->setOutputDir(QString());   // 回到手动录像的默认目录
    });
    // 录制暂停/继续与同批视频联动：暂停时收口当前视频分段（写 .meta），
    // 继续后新建 video_2.ts 分段；SessionPlayer 已支持多分段顺序连播。
    QObject::connect(&recorder, &FlightRecorder::pausedChanged,
                     vr, [&videoStream, &recorder, vr]() {
        if (!recorder.recording())
            return;
        if (recorder.paused()) {
            if (vr->recording())
                vr->stop();
        } else if (videoStream.streaming() && !vr->recording()
                   && !vr->outputDir().isEmpty()) {
            vr->start();
        }
    });
    QObject::connect(&videoStream, &VideoController::stateChanged,
                     vr, [&videoStream, &recorder, vr]() {
        if (videoStream.streaming() && recorder.recording()
                && !recorder.paused() && !vr->recording()
                && !vr->outputDir().isEmpty()) {
            vr->start();
        }
    });
}

} // namespace

int main(int argc, char *argv[])
{
    StartupConfig::applyUiAttributes();
    StartupConfig::applyApplicationIdentity();

    // Controls 2 不需要 QtWidgets，故用 QGuiApplication。
    QGuiApplication app(argc, argv);
    app.setFont(QFont("Microsoft YaHei"));
    // 装在引擎初始化之前，保证首批瓦片请求就已经在过滤之下。
    TileCacheStack::installTileCacheMessageFilter();
    StartupConfig::logSslSupport();

    // 图传链路：RTSP → RTP → 组帧 → FFmpeg 解码。声明在 engine 之前：
    // 栈析构逆序保证 engine（及其拥有的 VideoImageProvider）先死。
    VideoController videoStream;
    // 现场部署可环境变量预配置：
    //   PLANMAP_VIDEO_URL=rtsp://[user:pass@]树莓派IP:554/stream
    const QString envVideoUrl = StartupConfig::videoUrlFromEnv();
    if (!envVideoUrl.isEmpty())
        videoStream.setSourceUrl(envVideoUrl);
    QObject::connect(&videoStream, &VideoController::logMessage,
                     [](const QString &line) { qInfo() << qPrintable(line); });

    // 录像回放控制器独立装配（隔离原则：回放故障不影响实时图传）。
    PlaybackController playback;

    // 内嵌复盘播放器（2026-12-14）：设置页飞行回放直接使用，与独立
    // PlanMapPlayer.exe 同一套 25 帧同步引擎。必须声明在 engine 之前：
    // 栈析构逆序保证 engine（及其持有的 SessionImageProvider）先死，
    // 否则退出期 requestImage 会摸到已析构的 SessionPlayer（2026-12-28）。
    SessionPlayer sessionPlayer;

    // NAM 工厂：声明在 engine 之前（栈析构逆序 → factory 比 engine 后死），
    // 且必须在 engine.load() 之前安装。
    CachingNetworkAccessManagerFactory namFactory;
    QQmlApplicationEngine engine;
    engine.setNetworkAccessManagerFactory(&namFactory);

    // 引擎之后构造、之前析构：系统主题、无边框、视觉/遥控链路、链路与各控制类。
    AppServices services(app);
    app.installNativeEventFilter(&services.framelessHelper);
    services.registerOn(engine, videoStream, playback, sessionPlayer);
    wireSessionRecording(services.flightRecorder, videoStream);

    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty()) {
        qCritical() << "Failed to load QML!";
        return -1;
    }

    applyFramelessWindow(services.framelessHelper, engine);
    const int rc = app.exec();
    // 退出前先销毁 QML 组件树：QML 端的 Component.onDestruction 与退出期
    // 绑定求值可能访问 context property（服务对象），必须在 AppServices
    // 析构之前跑完，消除 teardown 期悬垂访问窗口。app.exec() 已返回，
    // 事件循环停止，services 内的定时器此刻不会触发。
    const QList<QObject *> roots = engine.rootObjects();
    for (QObject *root : roots) {
        delete root;
    }
    return rc;
}
