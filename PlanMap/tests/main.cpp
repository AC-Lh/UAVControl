// 单一测试可执行文件里跑多个测试类：自定义 main，逐个调用 QTest::qExec。
// 这样不必为每个测试类建一个 .pro（保持文件少、构建快）。
#include <QtTest>

#include "tst_smoke.h"

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);

    int status = 0;
    {
        TestSmoke tc;
        status |= QTest::qExec(&tc, argc, argv);
    }
    return status;
}
