// 单一测试可执行文件里跑多个测试类：自定义 main，逐个调用 QTest::qExec。
// 这样不必为每个测试类建一个 .pro（保持文件少、构建快）。
//
// 为什么不用 QtTest 位置参数挑类/挑文件：位置参数只匹配「测试函数名」，而且在多类
// 可执行文件里，第一个不拥有该函数名的类会直接终止进程（实测：传第二个类的函数名时，
// 第一个类报 Unknown test function 并退出，第二个类根本没跑）。
// 所以改用环境变量 PLANMAP_TEST_CLASS 选类，未设置则全部跑。
#include <QtTest>

#include <cstdio>

#include "tst_smoke.h"
#include "tst_mavlinklink.h"
#include "tst_vehiclestate.h"
#include "tst_vehicleregistry.h"
#include "tst_mapqml.h"
#include "tst_flightcontrol.h"
#include "tst_missioncontrol.h"

namespace {

int g_status = 0;      // 各测试类结果的按位或
int g_matched = 0;     // 被选中的类数
QString g_wantClass;   // 空 = 全部跑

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

    if (!g_wantClass.isEmpty() && g_matched == 0) {
        std::fprintf(stderr,
                     "Unknown test class: %s\n"
                     "Known classes are those registered in main.cpp via runClass<>().\n",
                     qPrintable(g_wantClass));
        return 1;
    }
    return g_status;
}
