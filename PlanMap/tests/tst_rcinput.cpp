#include "tst_rcinput.h"

#include "control/rcinput.h"

#include <QSignalSpy>
#include <QtTest>

void TestRcInput::axisMapParsingIsTolerant()
{
    RcInput::AxisMap map = RcInput::parseAxisMap(QStringLiteral("x,-y,z,r"));
    QCOMPARE(map.axis[0], 0);
    QCOMPARE(map.axis[1], 1);
    QCOMPARE(map.axis[2], 2);
    QCOMPARE(map.axis[3], 3);
    QVERIFY(!map.invert[0]);
    QVERIFY(map.invert[1]);
    QVERIFY(!map.invert[2]);
    QVERIFY(!map.invert[3]);

    // 大写 / 空格 / 缺段 / 非法字母：逐段回落该功能的默认轴，不整串作废
    map = RcInput::parseAxisMap(QStringLiteral(" R , -X ,  ,  9 "));
    QCOMPARE(map.axis[0], 3);          // R
    QVERIFY(!map.invert[0]);
    QCOMPARE(map.axis[1], 0);          // -X
    QVERIFY(map.invert[1]);
    QCOMPARE(map.axis[2], 2);          // 空段 → 默认油门 Z
    QCOMPARE(map.axis[3], 3);          // 非法 "9" → 默认偏航 R

    // 序列化：小写、负号前缀
    QCOMPARE(RcInput::axisMapText(map), QStringLiteral("r,-x,z,r"));
    RcInput::AxisMap round = RcInput::parseAxisMap(
        RcInput::axisMapText(RcInput::parseAxisMap(QStringLiteral("-y,u,-v,-r"))));
    QCOMPARE(RcInput::axisMapText(round), QStringLiteral("-y,u,-v,-r"));
}

void TestRcInput::normalizationMapsFullRange()
{
    QCOMPARE(RcInput::normalizeRaw(0), -1.0);
    QCOMPARE(RcInput::normalizeRaw(65535), 1.0);
    // 中位：±0.001 以内（32767/32768 的量化误差，不做位级相等断言）
    QVERIFY(qAbs(RcInput::normalizeRaw(32767)) < 0.001);
    QVERIFY(qAbs(RcInput::normalizeRaw(32768)) < 0.001);
    // 自定义量程（部分设备的轴不是 0..65535）
    QCOMPARE(RcInput::normalizeRaw(1500, 1000, 2000), 0.0);
    QCOMPARE(RcInput::normalizeRaw(1000, 1000, 2000), -1.0);
    QCOMPARE(RcInput::normalizeRaw(2000, 1000, 2000), 1.0);
    // 退化量程（max <= min）不产生除零/NaN
    QCOMPARE(RcInput::normalizeRaw(42, 100, 100), 0.0);
}

void TestRcInput::deadbandZeroesCenterOnly()
{
    QCOMPARE(RcInput::applyDeadband(0.03, 0.08), 0.0);
    QCOMPARE(RcInput::applyDeadband(-0.08, 0.08), 0.0);
    QCOMPARE(RcInput::applyDeadband(0.081, 0.08), 0.081);
    QCOMPARE(RcInput::applyDeadband(-0.5, 0.08), -0.5);
    // 死区为 0 时不改动数值
    QCOMPARE(RcInput::applyDeadband(0.02, 0.0), 0.02);
}

void TestRcInput::axisMapSetterCanonicalizes()
{
    RcInput input;
    QSignalSpy spy(&input, &RcInput::configChanged);

    QCOMPARE(input.axisMap(), QStringLiteral("x,y,z,r"));
    input.setAxisMap(QStringLiteral(" Y , -x , z , r "));
    QCOMPARE(input.axisMap(), QStringLiteral("y,-x,z,r"));
    QCOMPARE(spy.count(), 1);

    // 同值再设不重复发信号
    input.setAxisMap(QStringLiteral("y,-x,z,r"));
    QCOMPARE(spy.count(), 1);

    // 非法串按段回落到默认
    input.setAxisMap(QStringLiteral("garbage"));
    QCOMPARE(input.axisMap(), QStringLiteral("x,y,z,r"));
    QCOMPARE(spy.count(), 2);
}

void TestRcInput::deadbandPercentIsClamped()
{
    RcInput input;
    QCOMPARE(input.deadbandPercent(), 8);
    input.setDeadbandPercent(99);
    QCOMPARE(input.deadbandPercent(), 30);
    input.setDeadbandPercent(-5);
    QCOMPARE(input.deadbandPercent(), 0);
}

void TestRcInput::enabledIsOffByDefaultAndSignalsOnce()
{
    RcInput input;
    QVERIFY(!input.enabled());
    // 设备相关的读数只做值域断言（测试机可能真的接着手柄）：
    // 归一化输出一旦越界就是映射/死区写错了
    QVERIFY(input.roll() >= -1.0 && input.roll() <= 1.0);
    QVERIFY(input.pitch() >= -1.0 && input.pitch() <= 1.0);
    QVERIFY(input.yaw() >= -1.0 && input.yaw() <= 1.0);
    QVERIFY(input.throttle() >= 0.0 && input.throttle() <= 1.0);
    QCOMPARE(input.rawAxes().count(), 6);

    QSignalSpy spy(&input, &RcInput::enabledChanged);
    input.setEnabled(true);
    QVERIFY(input.enabled());
    QCOMPARE(spy.count(), 1);
    input.setEnabled(true);          // 同值不重复发信号
    QCOMPARE(spy.count(), 1);
    input.setEnabled(false);
    QCOMPARE(spy.count(), 2);
}
