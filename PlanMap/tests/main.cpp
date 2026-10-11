// 单一测试可执行文件里跑多个测试类：自定义 main，逐个调用 QTest::qExec。
// 环境变量 PLANMAP_TEST_CLASS 选类，未设置则全部跑。
#include <QtTest>

#include <cstdio>

#include "tst_smoke.h"
#include "tst_mavlinklink.h"
#include "tst_vehiclestate.h"
#include "tst_vehicleregistry.h"
#include "tst_mapqml.h"
#include "tst_flightcontrol.h"
#include "tst_missioncontrol.h"
#include "tst_parametercontrol.h"
#include "tst_tiledownloader.h"
#include "tst_chartexporter.h"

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
    QCoreApplication app(argc, argv);
    g_wantClass = QString::fromLocal8Bit(qgetenv("PLANMAP_TEST_CLASS"));

    runClass<TestSmoke>("TestSmoke", argc, argv);
    runClass<TestMavlinkLink>("TestMavlinkLink", argc, argv);
    runClass<TestVehicleState>("TestVehicleState", argc, argv);
    runClass<TestVehicleRegistry>("TestVehicleRegistry", argc, argv);
    runClass<TestMapQml>("TestMapQml", argc, argv);
    runClass<TestFlightControl>("TestFlightControl", argc, argv);
    runClass<TestMissionControl>("TestMissionControl", argc, argv);
    runClass<TestParameterControl>("TestParameterControl", argc, argv);
    runClass<TestTileDownloader>("TestTileDownloader", argc, argv);
    runClass<TestChartExporter>("TestChartExporter", argc, argv);

    if (!g_wantClass.isEmpty() && g_matched == 0) {
        std::fprintf(stderr,
                     "Unknown test class: %s\n",
                     qPrintable(g_wantClass));
        return 1;
    }
    return g_status;
}
