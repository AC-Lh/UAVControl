// 单一测试可执行文件里跑多个测试类：自定义 main，逐个调用 QTest::qExec。
// 环境变量 PLANMAP_TEST_CLASS 选类，未设置则全部跑。
#include <QtGui/QGuiApplication>
#include <QtTest>

#include <cstdio>

#include "tst_smoke.h"
#include "tst_mavlinklink.h"
#include "tst_vehiclestate.h"
#include "tst_vehicleregistry.h"
#include "tst_mapqml.h"
#include "tst_flightcontrol.h"
#include "tst_guidedcontrol.h"
#include "tst_rcinput.h"
#include "tst_visionlink.h"
#include "tst_missioncontrol.h"
#include "tst_missionfile.h"
#include "tst_parametercontrol.h"
#include "tst_compasscalibration.h"
#include "tst_linkmanager.h"
#include "tst_tiledownloader.h"
#include "tst_chartexporter.h"
#include "tst_rtspclient.h"
#include "tst_rtpsession.h"
#include "tst_rtpdepacketizer.h"
#include "tst_avdecoder.h"
#include "tst_videocontroller.h"
#include "tst_srtreceiver.h"
#include "tst_videorecorder.h"
#include "tst_replayengine.h"

namespace {

int g_status = 0;
int g_matched = 0;
QString g_wantClass;

template <typename T>
void runClass(const char *name, int argc, char **argv)
{
    if (!g_wantClass.isEmpty() && g_wantClass != QLatin1String(name)) {
        return;
    }
    ++g_matched;
    T tc;
    g_status |= QTest::qExec(&tc, argc, argv);
}

} // namespace

int main(int argc, char *argv[])
{
    // 可视化 QML 探针（SettingsPage 等）需要 QGuiApplication：QQuickControl
    // 创建期会读 QStyleHints（QStyleHints::useHoverEffects），QCoreApplication
    // 下是空指针崩溃点（实测 0xC0000005）。默认 offscreen 平台——无窗口、
    // 不弹框、CI 友好；显式设置了 QT_QPA_PLATFORM 时尊重用户选择。
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM"))
        qputenv("QT_QPA_PLATFORM", "offscreen");
    QGuiApplication app(argc, argv);

    g_wantClass = QString::fromLocal8Bit(qgetenv("PLANMAP_TEST_CLASS"));

    runClass<TestSmoke>("TestSmoke", argc, argv);
    runClass<TestMavlinkLink>("TestMavlinkLink", argc, argv);
    runClass<TestVehicleState>("TestVehicleState", argc, argv);
    runClass<TestVehicleRegistry>("TestVehicleRegistry", argc, argv);
    runClass<TestMapQml>("TestMapQml", argc, argv);
    runClass<TestFlightControl>("TestFlightControl", argc, argv);
    runClass<TestGuidedControl>("TestGuidedControl", argc, argv);
    runClass<TestRcInput>("TestRcInput", argc, argv);
    runClass<TestVisionLink>("TestVisionLink", argc, argv);
    runClass<TestMissionControl>("TestMissionControl", argc, argv);
    runClass<TestMissionFile>("TestMissionFile", argc, argv);
    runClass<TestParameterControl>("TestParameterControl", argc, argv);
    runClass<TestCompassCalibration>("TestCompassCalibration", argc, argv);
    runClass<TestLinkManager>("TestLinkManager", argc, argv);
    runClass<TestTileDownloader>("TestTileDownloader", argc, argv);
    runClass<TestChartExporter>("TestChartExporter", argc, argv);
    runClass<TestRtspClient>("TestRtspClient", argc, argv);
    runClass<TestRtpSession>("TestRtpSession", argc, argv);
    runClass<TestRtpDepacketizer>("TestRtpDepacketizer", argc, argv);
    runClass<TestAvDecoder>("TestAvDecoder", argc, argv);
    runClass<TestVideoController>("TestVideoController", argc, argv);
    runClass<TestSrtReceiver>("TestSrtReceiver", argc, argv);
    runClass<TestVideoRecorder>("TestVideoRecorder", argc, argv);
    runClass<TestReplayEngine>("TestReplayEngine", argc, argv);

    if (!g_wantClass.isEmpty() && g_matched == 0) {
        std::fprintf(stderr,
                     "Unknown test class: %s\n",
                     qPrintable(g_wantClass));
        return 1;
    }
    return g_status;
}
