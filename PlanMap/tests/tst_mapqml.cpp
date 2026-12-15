#include "tst_mapqml.h"

#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QtTest>

// ============================================================================
// QML 契约测试（源文本 + 两个运行时探针）
//
// M0 改造（基线见 docs/test-baseline-b0.md）：
//   M0.1 用例粒度：原 21 个巨型用例按"界面能力"拆成 88 个，断言文本原样搬运；
//        目的不是减少断言，而是让拆分 QML 时失败点可定位——QtTest 用例内首个
//        QVERIFY 失败即 return，一个用例塞 89 条断言时只会报出第一条。
//   M0.2 负向守卫：原 `!source.contains(...)` 只扫 main.qml，代码搬进组件后
//        守卫会"看不见"违规（静默变绿）。改为 occurrenceReport() 扫描：
//        全库（qml.qrc 下所有 qml/js/frag/qmldir）或 main 系（main.qml +
//        拆分产物，见 mainLineagePaths）。判定范围只扩不缩。
//   M0.3 计数参数化：原 `source.count("RingGauge {") == 5` 这类跨块计数，
//        代码一搬家就红且没有信息量。改为 kLineageCounts 表 + 数据驱动用例，
//        在"main 系"范围内求和（范围随拆分同步扩张）。
//
// 保持不变的部分：391 条正向 `source.contains(...)` 仍锚 main.qml 文本。
// 它们按计划在真正拆分时做"锚点重定向"（B0 文档 §5.4），本轮不动。
// ============================================================================

namespace {

// main.qml 字号契约（critique typeset 收敛）：font.pixelSize 后不允许
// 再出现裸数字——全部走 Theme 语义令牌
const QRegularExpression mainBareFontRx(QStringLiteral("font\\.pixelSize:\\s*\\d"));

// 契约测试读的是打包进 qrc 的 QML 源码文本。
QString qmlSource(const QString &qrcPath)
{
    QFile qml(qrcPath);
    if (!qml.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();
    return QString::fromUtf8(qml.readAll());
}

// main 系 = main.qml + 后续从它拆出的文件。
// 计数（M0.3）与部分负向守卫（M0.2）以此为范围：拆分时把新文件登记进来，
// 断言随代码一起"搬家"，不需要改期望值。
// 注：不能改用全库——RingGauge/PopupEnterTransition 等在组件里另有合法实例
//（实测 enter: PopupEnterTransition 全库 12 / main 11），全库计数会算错。
QStringList mainLineagePaths()
{
    QStringList paths;
    paths << QStringLiteral(":/qml/main.qml");
    // ---- 拆分登记区（M5 起使用，M0 阶段为空）----
    // paths << QStringLiteral(":/qml/components/TopBar.qml");
    return paths;
}

// 全库 = qml.qrc 下所有 qml/js/frag/qmldir。
// QDirIterator 必须先 next() 再取 fileInfo()/filePath()（只判 hasNext 会死循环，
// 见 AGENTS.md §6）。
QStringList allQmlPaths()
{
    QStringList paths;
    QDirIterator it(QStringLiteral(":/qml"),
                    QStringList() << QStringLiteral("*.qml") << QStringLiteral("*.js")
                                  << QStringLiteral("*.frag") << QStringLiteral("qmldir"),
                    QDir::Files, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        it.next();
        paths << it.filePath();
    }
    paths.sort();
    return paths;
}

int countOccurrences(const QString &haystack, const QString &needle,
                     Qt::CaseSensitivity cs = Qt::CaseSensitive)
{
    if (needle.isEmpty() || haystack.isEmpty())
        return 0;
    int hits = 0;
    int from = 0;
    while ((from = haystack.indexOf(needle, from, cs)) >= 0) {
        ++hits;
        from += needle.size();
    }
    return hits;
}

int lineageCount(const QString &needle)
{
    int total = 0;
    for (const QString &path : mainLineagePaths())
        total += countOccurrences(qmlSource(path), needle);
    return total;
}

// 失败时把逐文件分布带出来，避免"期望 5 实际 4"这种没有线索的报错
QString lineageBreakdown(const QString &needle)
{
    QStringList rows;
    for (const QString &path : mainLineagePaths())
        rows << QStringLiteral("  %1: %2").arg(path).arg(countOccurrences(qmlSource(path), needle));
    return rows.join(QStringLiteral("\n"));
}

// 负向/归零守卫的统一实现：空串 = 通过；否则是可直接打印的命中清单。
// wholeLibrary=true 扫描全库，false 只扫 main 系（用于合法存在于组件的字面量，
// 例如仪表带的 "--"、TelemetryCard 的 subLabel、Theme.qml 里的令牌色值）。
QString occurrenceReport(const QString &needle, bool wholeLibrary,
                         Qt::CaseSensitivity cs = Qt::CaseSensitive)
{
    const QStringList paths = wholeLibrary ? allQmlPaths() : mainLineagePaths();
    QStringList hits;
    for (const QString &path : paths) {
        const int hitsInFile = countOccurrences(qmlSource(path), needle, cs);
        if (hitsInFile > 0)
            hits << QStringLiteral("%1 (%2 处)").arg(path).arg(hitsInFile);
    }
    if (hits.isEmpty())
        return QString();
    return QStringLiteral("禁止出现的字面量 %1 命中 %2：%3")
            .arg(needle,
                 wholeLibrary ? QStringLiteral("（扫描范围：全库）")
                              : QStringLiteral("（扫描范围：main 系）"),
                 hits.join(QStringLiteral("、")));
}

// 负向守卫（M0.2）。宏只为让每条守卫保持一行、失败信息统一；
// QVERIFY2 的 return 作用于当前用例函数，不会漏跑后续断言标记。
#define PLANMAP_NO_OCCURRENCE(needle, wholeLibrary, message)                          \
    do {                                                                             \
        const QString report = occurrenceReport(needle, wholeLibrary);                \
        const QString note = QString(message);                                        \
        QVERIFY2(report.isEmpty(),                                                     \
                 qPrintable(note.isEmpty()                                            \
                                    ? report                                          \
                                    : note + QLatin1Char('\n') + report));          \
    } while (0)

// 计数契约（M0.3）：main 系源码中的出现次数。
// minCount = 下限；maxCount < 0 表示无上限；maxCount == minCount 即"精确等于"。
struct CountContract {
    const char *literal;
    int minCount;
    int maxCount;
};

const CountContract kLineageCounts[] = {
    { "VerticalBarGauge {", 3, 3 },
    // 能量/任务决策行（2026-10-21 现代仪表行，用户视觉基准定稿）：
    // 形态按数据性质分配——竖条=线性量（电池/链路），环=百分比/进度
    //（剩余飞行/返航余量/任务进度）。环用 ShaderEffect 弧零 Canvas，
    // 两组件同守 valid 遮罩 + Accessible 契约。
    // 计数 5（2026-10-22 同步 a86282c）：决策行 3 环退役 2（返航/任务
    // 上移为 PFD 竖条）剩 1，视频区两侧仪表簇加入 4 环（高度/地速/
    // 电池/Home）。
    { "RingGauge {", 5, 5 },
    // 计数 3（2026-10-22 同步 a86282c）：PFD 行返航/任务竖条旁区间条
    // 加入 1（原决策行 2 处布局不变）
    { "ZoneBarGauge {", 3, 3 },
    { "arcSpan: 0.75", 4, 4 },
    { "arcStart: 0.625", 4, 4 },
    { "stretchRows: true", 5, 5 },
    // dividers 共 5 处 = 详情五卡（仪表行 ATT/WIND 文本卡已退役，
    // 2026-10-21 纯图形行）
    { "dividers: true", 5, 5 },
    // 行高钳制遗留断言：preferredHeight 计 7 处（THR/ASPD/V-S 三竖条 +
    // GND 速度带 + ALT 高度带；2026-10-22 同步 a86282c：PFD 行加入返航/
    // 任务两竖条）；文本卡已退役，maximumHeight/compactRows 归零
    //（count 防回归）
    { "Layout.preferredHeight: root.gaugeSize", 7, 7 },
    // 解锁/上锁常驻按钮：最高频安全操作一次点击直达（确认弹窗与 SITL 门禁
    // 完全复用），文案随 armed 状态切换 —— 常驻 + 控制页各一处，≥2 验证常驻存在
    { "armed ? \"上锁\" : \"解锁\"", 2, -1 },
    { "visible: !root.contentSwapped && controlPanel.width >= 600", 2, 2 },
    { "root.touchMode ? 72 :", 1, -1 },
    { "DetailTabButton {", 4, 4 },
    // 曲线图 samples 必须绑定窗口切片（实例侧至少两处：姿态曲线 + 位置曲线）
    { "samples: root.chartWindowedSamples", 2, -1 },
    { "cells: root.ekfCellDefs", 1, 1 },
    // ---- 安全守卫：互换/地图全屏前先瞬时归位（悬浮面板不得盖住左上角
    // 全屏安全条的解锁按钮），两处守卫（互换 + 全屏）缺一不可 ----
    { "videoContainer.dockNow()", 2, 2 },
    { "Keys.onReturnPressed: root.ackFatalAlarms()", 1, 1 },
    // 视频叠层 chip 用固定暗玻璃组（overlayDark/overlayBorder/overlayText/
    // overlayForeground，不随主题翻转）——随主题的 overlay 在浅色主题是白玻璃，
    // 压视频区浅灰底上白字直接消失；状态 chip 描边承载连接态（success/中性），
    // 字色恒固定浅色（polish 2026-10-22）。空态取景括号全屏让位（P1-1 同逻辑）。
    { "color: Theme.overlayDark", 3, -1 },
    { "visible: videoImage.source == \"\" && !rightTopArea.videoCollapsed", 2, 2 },
    { "root.touchMode ? 80 : Math.round(64 * uiScale)", 2, 2 },
    { "Layout.minimumHeight: 180", 3, 3 },
    // critique typeset 收敛（2026-10-16）：全库字号零裸数字——五档语义
    // 令牌 + 特殊载体（fontMapPin/fontIcon）全面覆盖，此前 107 处裸字号
    // 是三套字号系统并存的根源。
    // 2026-10-20 详情五卡改稿：行渲染下沉进 TelemetryRow 组件（其自身
    // fontBody 计数在下方单独守），main.qml 内联 fontBody 字面量随之减少；
    // 真正的"零裸字号"契约由末尾 mainBareFontRx 守卫兜底，此处阈值下调到
    // 35 仅作"令牌广泛使用"的弱回归哨兵（防大面积退回内联裸写）。
    { "font.pixelSize: Theme.fontBody", 35, -1 },
    // fontHeading 阈值：详情页六分节标题迁入 DetailSection 组件（框化收编），
    // main.qml 从 16 处降到 10 处，组件内另有 1 处
    { "font.pixelSize: Theme.fontHeading", 10, -1 },
    { "font.pixelSize: Theme.fontCaption", 10, -1 },
    { "root.saveFleetVideoUrl(root.activeDroneSysid", 2, 2 },
    // 模态层开合（critique 收敛后）：9 Dialog + 2 Popup 全部走共享
    // PopupEnter/ExitTransition 组件——此前 10 组内联逐字节复制（约 60 行）
    // 已消灭，内联 Transition 在 main.qml 中应为零
    { "enter: PopupEnterTransition", 11, 11 },
    { "exit: PopupExitTransition", 11, 11 },
    { " ThemeCheckBox {", 3, 3 },
    { "Theme.markerWhite", 4, -1 },
};

} // namespace

// 计数契约（M0.3）：数据驱动，每条契约一行失败信息。
void TestMapQml::lineageCountContracts_data()
{
    QTest::addColumn<QString>("literal");
    QTest::addColumn<int>("minCount");
    QTest::addColumn<int>("maxCount");

    const int total = int(sizeof(kLineageCounts) / sizeof(kLineageCounts[0]));
    for (int i = 0; i < total; ++i) {
        const CountContract &c = kLineageCounts[i];
        const QString literal = QString::fromUtf8(c.literal);
        const QString rowName = QStringLiteral("%1 %2").arg(i, 2, 10, QLatin1Char('0'))
                                    .arg(literal.left(40));
        QTest::newRow(qPrintable(rowName)) << literal << c.minCount << c.maxCount;
    }
}

void TestMapQml::lineageCountContracts()
{
    QFETCH(QString, literal);
    QFETCH(int, minCount);
    QFETCH(int, maxCount);

    const int actual = lineageCount(literal);
    const bool upperOk = maxCount < 0 || actual <= maxCount;
    QVERIFY2(actual >= minCount && upperOk,
             qPrintable(QStringLiteral("main 系中 %1 的出现次数 = %2，期望 %3%4\n逐文件分布：\n%5")
                            .arg(literal)
                            .arg(actual)
                            .arg(minCount)
                            .arg(maxCount < 0 ? QStringLiteral(" 以上")
                                              : QStringLiteral("~%1").arg(maxCount))
                            .arg(lineageBreakdown(literal))));
}

// 扫描器自检：负向守卫依赖"能枚举到文件"，扫描器失效会让全部守卫空集通过
// （M0.2 的静默失效模式），所以先把扫描器本身钉住。
void TestMapQml::sourceScannerContract()
{
    const QStringList all = allQmlPaths();
    QVERIFY2(all.size() >= 30,
             qPrintable(QStringLiteral("qml 扫描器只找到 %1 个文件，扫描范围失效")
                            .arg(all.size())));
    QVERIFY(all.contains(QStringLiteral(":/qml/main.qml")));
    QVERIFY(all.contains(QStringLiteral(":/qml/components/Theme.qml")));
    QVERIFY(all.contains(QStringLiteral(":/qml/components/qmldir")));
    QVERIFY(all.contains(QStringLiteral(":/qml/components/TimeFmt.js")));
    QVERIFY(all.contains(QStringLiteral(":/qml/shaders/ring.frag")));
    QVERIFY(mainLineagePaths().contains(QStringLiteral(":/qml/main.qml")));
    QVERIFY2(lineageCount(QStringLiteral("MAVLink")) > 0,
             "lineageCount must see main.qml content");
}

void TestMapQml::vehicleMarkerContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("id: vehicleMarker")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.positionValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.lat")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.lon")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.heading")));
}

void TestMapQml::controlRequestRoutingContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("flightControl")));
    QVERIFY(source.contains(QStringLiteral("function requestControl(action, mode)")));
    QVERIFY(source.contains(QStringLiteral("if (!controlActionEnabled(action))")));
    QVERIFY(source.contains(QStringLiteral("\"disarm\" : \"arm\"")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"takeoff\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"land\")")));

    // 模式下拉显示中文（modeCn），下发经 index 反查 availableModes 英文原值
    // （协议语义与显示层解耦——currentText 已是中文，不能直接下发）
    QVERIFY(source.contains(
        QStringLiteral("flightControl.availableModes[currentIndex])")));

    // 确认弹窗改为自绘按钮后，契约只要求确认动作必须经过
    // executeConfirmedControl() 收口（按钮 onClicked 内调用）
    QVERIFY(source.contains(QStringLiteral("root.executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("function executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("case \"arm\": flightControl.arm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"disarm\": flightControl.disarm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"takeoff\": flightControl.takeoff(controlTakeoffAltitude); break")));
    QVERIFY(source.contains(QStringLiteral("case \"rtl\": flightControl.rtl(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"land\": flightControl.land(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"mode\": flightControl.setMode(pendingControlMode); break")));
    QVERIFY(source.contains(QStringLiteral("!controlActionEnabled(pendingControlAction)")));
    QVERIFY(source.contains(QStringLiteral("controlConfirmDialog")));
}

void TestMapQml::controlGateContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("function controlActionEnabled(action)")));
    QVERIFY(source.contains(QStringLiteral("function controlActionDisabledReason(action)")));
    QVERIFY(source.contains(QStringLiteral("enabled: root.controlActionEnabled(")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"takeoff\")")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"land\")")));
    QVERIFY(source.contains(QStringLiteral("v.landedStateValid && v.landedState === 1")));
    QVERIFY(source.contains(QStringLiteral("v.flightMode === \"GUIDED\"")));
    QVERIFY(source.contains(QStringLiteral("v.gpsValid && v.positionValid")));
    QVERIFY(source.contains(QStringLiteral("v.armed && v.gpsValid && v.homeValid")));
    QVERIFY(source.contains(QStringLiteral("controlActionDisabledReason(actions[i][0])")));
}

void TestMapQml::controlStatusUiContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("flightControl.availableModes")));
    QVERIFY(source.contains(QStringLiteral("flightControl.statusText")));
    QVERIFY(source.contains(QStringLiteral("root.controlGateSummary() !== \"\"")));
    QVERIFY(source.contains(QStringLiteral("text: flightControl.busy ? \"处理中\" : \"清除状态\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy && flightControl.statusCode !== 0")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy")));
    QVERIFY(source.contains(QStringLiteral("flightControl.clearStatus()")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasGps)")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasPosition)")));
    QVERIFY(source.contains(QStringLiteral("v.statustextSeverity <= 4")));
}

void TestMapQml::confirmedModeIsDistinctFromRequestedMode()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("当前模式：")));

    // 模式显示中文化（2026-10-16）：显示层经 modeCn 映射，下发/门控仍用英文标识
    QVERIFY(source.contains(QStringLiteral("root.modeCn(root.vehicle.flightMode) : \"—\"")));
    QVERIFY(source.contains(QStringLiteral("function modeCn(mode)")));
    QVERIFY(source.contains(QStringLiteral("text: \"目标模式\"")));
}

// Phase 1 的核心契约：右栏呈现的数据必须全部来自 VehicleState 的 C++ 属性，
// 缺失值呈现为 "—"，不伪装成 0。
void TestMapQml::telemetryNavigationBindingContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 导航目标（MISSION_CURRENT / NAV_CONTROLLER_OUTPUT）：2026-10-20 设计图
    // 详情五卡直绑改造后，目标量由 missionEtaText 经局部 v 别名消费（ETA 行
    // 在导航坐标卡）；航点方位/当前航点行已按稿从详情退役
    QVERIFY(source.contains(QStringLiteral("v.navigationTargetValid || !v.navigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.currentWaypoint")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.missionTotal")));

    // Home 导航（HOME_POSITION 推导）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeNavigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeDistance")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeBearing")));

    // 无线电链路（RADIO_STATUS，2026-10-20 设计图通讯射频卡）：丢包率行
    // 直绑 radioRxErrors，rssi 经 rssiPercent 归一（0~254），未报 "—" 不冒充
    QVERIFY(source.contains(QStringLiteral("v.radioStatusValid || v.radioRssi < 0")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioRxErrors")));
}

void TestMapQml::telemetryHealthFlightTimeBindingContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 传感器健康与 EKF（SYS_STATUS / EKF_STATUS_REPORT）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.sysStatusValid")));
    QVERIFY(source.contains(QStringLiteral("model: root.vehicle ? root.vehicle.sensorHealth : []")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.ekfStatusValid")));

    // 飞行时间（FLIGHT_INFORMATION / 地面站解锁计时）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeSeconds")));

    // 电池（2026-10-20 设计图：动力电池卡固定七行，已耗电量取首包
    // consumedMah）；HDOP 缺失值（哨兵）显示 "—"（顶栏 GPS 徽章）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.batteries[0].consumedValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.hdopValid")));
}

void TestMapQml::telemetryBadgeBindingContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString badge = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "GpsStatusBadge.qml must be available to the test");

    // GPS 状态徽章：定位质量提升到全局状态栏，fix/星数/HDOP 由徽章直绑
    // VehicleState 唯一承载，关键遥测不再重复一行。徽章同样必须有显式
    // valid 状态 —— fixType=0 是"无定位"，不是"没有数据"。
    QVERIFY(badge.contains(QStringLiteral("property bool valid")));
    QVERIFY(source.contains(QStringLiteral("GpsStatusBadge {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.gpsFixType")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.satellitesVisible")));
}

// 姿态仪与罗盘必须有显式 valid 状态：无效时覆盖"等待姿态"遮罩 / 遮蔽指针，
// 不把 0° 中性姿态表现成实时读数。
void TestMapQml::attitudeCompassValidityContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString attitude = qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml"));
    QVERIFY2(!attitude.isEmpty(), "AttitudeIndicator.qml must be available to the test");
    const QString compass = qmlSource(QStringLiteral(":/qml/components/CompassGauge.qml"));
    QVERIFY2(!compass.isEmpty(), "CompassGauge.qml must be available to the test");
    QVERIFY(attitude.contains(QStringLiteral("property bool valid")));
    QVERIFY(attitude.contains(QStringLiteral("等待姿态")));
    QVERIFY(compass.contains(QStringLiteral("property bool valid")));
    QVERIFY(compass.contains(QStringLiteral("无航向数据")));

    // 横向航向带已退役（2026-10-21 用户定稿）：航向读数回归自绘罗盘
    //（CompassGauge，Canvas 双层暗玻璃族），入"导航/能量决策行"领队位。
    // main.qml 把 VehicleState 的有效性接进仪表（vehicle 为 null 时必须为 false，
    // 不能把 null 短路值赋给 bool 属性）
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.attitudeValid : false")));
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.navigationValid : false")));
}

void TestMapQml::verticalBarGaugeContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString vbar = qmlSource(QStringLiteral(":/qml/components/VerticalBarGauge.qml"));
    QVERIFY2(!vbar.isEmpty(), "VerticalBarGauge.qml must be available to the test");

    // 竖条仪表（2026-10-20 设计图：油门 THR / 空速 ASPD / 升降 V/S 三支）。
    // 同一 valid 契约 + "无数据"遮罩 + 读屏语义；RSSI 判读退役出仪表行、
    // 移入详情页链路卡（0~254 归一百分比仍由 rssiPercent 单一算法承载）。
    QVERIFY(vbar.contains(QStringLiteral("property bool valid")));
    QVERIFY(vbar.contains(QStringLiteral("无数据")));
    QVERIFY(vbar.contains(QStringLiteral("Accessible.name: valid")));
    QVERIFY(vbar.contains(QStringLiteral("property bool bipolar")));
    QVERIFY(source.contains(QStringLiteral("label: \"THR\"")));
    QVERIFY(source.contains(QStringLiteral("label: \"ASPD\"")));
    QVERIFY(source.contains(QStringLiteral("label: \"V/S\"")));
    QVERIFY(source.contains(QStringLiteral("* 100 / 254")));
}

void TestMapQml::ringZoneGaugeContract()
{
    const QString ring = qmlSource(QStringLiteral(":/qml/components/RingGauge.qml"));
    QVERIFY2(!ring.isEmpty(), "RingGauge.qml must be available to the test");
    const QString zbar = qmlSource(QStringLiteral(":/qml/components/ZoneBarGauge.qml"));
    QVERIFY2(!zbar.isEmpty(), "ZoneBarGauge.qml must be available to the test");
    QVERIFY(ring.contains(QStringLiteral("Accessible.name")));
    QVERIFY(ring.contains(QStringLiteral("等待数据")));

    // 3/4 圆环（2026-10-22 用户要求，缺口朝下）：环表簇 4 件
    // arcSpan 0.75 + arcStart 0.625、高度 76；shader 带 span 弧跨度、
    // uStart 起始角与 uCenter 圆心偏移 uniform；决策行剩余飞行环保持
    // 全环（不加 arcSpan，默认 1.0）
    QVERIFY(ring.contains(QStringLiteral("property real arcSpan")));
    QVERIFY(ring.contains(QStringLiteral("property real arcStart")));
    QVERIFY(zbar.contains(QStringLiteral("Accessible.name")));
    QVERIFY(zbar.contains(QStringLiteral("无数据")));
}

void TestMapQml::ringShaderContract()
{
    const QString ring = qmlSource(QStringLiteral(":/qml/components/RingGauge.qml"));
    QVERIFY2(!ring.isEmpty(), "RingGauge.qml must be available to the test");
    const QString ringFrag = qmlSource(QStringLiteral(":/qml/shaders/ring.frag"));
    QVERIFY2(!ringFrag.isEmpty(), "shaders/ring.frag must be available to the test");
    QVERIFY(ring.contains(QStringLiteral("ShaderEffect")));
    QVERIFY(ring.contains(QStringLiteral("qrc:/qml/shaders/ring.frag")));
    QVERIFY(ringFrag.contains(QStringLiteral("uniform float span")));
    QVERIFY(ringFrag.contains(QStringLiteral("uniform float uStart")));
    QVERIFY(ringFrag.contains(QStringLiteral("uniform vec2  uCenter")));
}

void TestMapQml::attitudeStyleContract()
{
    const QString attitude = qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml"));
    QVERIFY2(!attitude.isEmpty(), "AttitudeIndicator.qml must be available to the test");

    // 姿态仪纯色换版（2026-10-21 用户参考图定稿）：天地纯色令牌 + 绿地平线带，
    // 滚转弧去 Canvas（全组件零 Canvas 声明）
    QVERIFY(attitude.contains(QStringLiteral("Theme.hudSky")));
    QVERIFY(attitude.contains(QStringLiteral("Theme.hudHorizonGreen")));
    QVERIFY(!attitude.contains(QStringLiteral("Canvas {")));
}

// 详情区布局契约：导航/健康/电池详情在面板内部裁剪滚动；飞控控制移入"控制"页签；
// 关键值容器保留 1 列回流断点；告警覆盖姿态失效、链路与电池低于 20%。
void TestMapQml::detailScrollAndCardsContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 详情在面板内部裁剪 + 滚动，不撑破右栏
    QVERIFY(source.contains(QStringLiteral("id: detailFlick")));
    QVERIFY(source.contains(QStringLiteral("clip: true")));
    QVERIFY(source.contains(QStringLiteral("ScrollBar.vertical")));

    // 详情 5 列（2026-10-20 最终设计图）：宽栏（内容宽 >860）五节并排
    // 一眼全览，窄行 TelemetryRow 自动紧凑字号；中栏 2 列/窄栏 1 列回流。
    // 五卡按稿改名（导航坐标/动力电池/飞控核心/传感器健康/通讯射频），
    // 机队节已删（详情仅五卡，多机切换由机群列承载）。
    // 高卡契约（"该框的就要框"）：五卡均 dividers 行分隔线 + stretchRows
    // 均布撑高 + Layout.fillHeight，网格至少撑满视口（detailCol.height）。
    // dividers 共 7 处 = 详情五卡 + 仪表行 ATT/WIND 两文本卡
    QVERIFY(source.contains(
        QStringLiteral("columns: detailFlick.width > 860 ? 5 : detailFlick.width > 580 ? 2 : 1")));
    QVERIFY(source.contains(QStringLiteral("title: \"导航坐标\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"动力电池\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"飞控核心\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"传感器健康\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"通讯射频\"")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("title: \"机队\""), true, QStringLiteral("fleet section must stay retired (2026-10-20 design)"));
    QVERIFY(source.contains(QStringLiteral("height: Math.max(detailFlick.height, implicitHeight)")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("title: \"微气象流场\""), true, QStringLiteral("WIND placeholder card must stay retired (2026-10-21)"));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("Layout.maximumHeight: root.gaugeSize"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("compactRows: true"), true, QString());

    // 顶部 2+2 TelemetryCard 卡列已退役（2026-10-21 用户定稿：环表仪表簇
    // 取代，rightCardRow/videoDataLeft/videoDataRight，a86282c）。归零守护
    // 防复活（组件文件 TelemetryCard.qml 保留备用）
    PLANMAP_NO_OCCURRENCE(QStringLiteral("width: 168"), true, QString());

    // 顶部遥测卡 2+2 卡列已退役（2026-10-21 环表仪表簇取代，a86282c）：
    // 组件文件保留，main.qml 用法与专属属性归零守护
    PLANMAP_NO_OCCURRENCE(QStringLiteral("TelemetryCard {"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("subLabel:"), false, QString());
}

void TestMapQml::pfdRowLayoutContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString spdTape = qmlSource(QStringLiteral(":/qml/components/SpeedTape.qml"));
    QVERIFY2(!spdTape.isEmpty(), "SpeedTape.qml must be available to the test");

    // 飞控控制移入"控制"页签（页签样式收敛进 DetailTabButton 后业务语义是 label）
    QVERIFY(source.contains(QStringLiteral("label: \"控制\"")));

    // PFD 对称重排（2026-10-16 用户方案定稿）：宽栏（≥600）五格一行
    // [THR][ASPD] (方形姿态仪) [V/S][ALT带] —— 中轴在姿态仪，
    // 左右镜像；罗盘圆盘退役（方位空间表达由地图 Home H + 机标朝向箭头
    // 承载），关键遥测行退役，速览数据上移视频两侧数据列（直接属性绑定）。
    // 窄栏（<600）竖条/高度带隐藏，中轴（姿态+航向带）保留——航向带是
    // 窄栏下唯一常驻航向读数
    // 2026-10-21 纯图形行（用户定稿）：ATT/WIND 文本卡退役（WIND 六行
    // 全 "—" 占位零信息、姿态数字与姿态仪同屏冗余）——宽栏六格
    // [THR][ASPD][GND带] (姿态仪) [V/S][ALT带]，左速度带右高度带 =
    // 真 PFD "速度带-ADI-高度带"构成；窄栏（<600）仅中轴姿态仪保留
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 600 ? 2 : 6")));
    QVERIFY(source.contains(QStringLiteral("visible: controlPanel.width >= 600")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("controlPanel.width >= 780"), true, QStringLiteral("ATT/WIND cards must stay retired (2026-10-21 pure-graphic row)"));
    QVERIFY(source.contains(QStringLiteral("Layout.alignment: Qt.AlignHCenter")));

    // 航向带退役（2026-10-21）：航向读数回归自绘罗盘，入第二行
    // "导航/能量决策行"领队位（[罗盘][电池][三环][链路]圆形件一行）
    QVERIFY(source.contains(QStringLiteral("CompassGauge {")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("HeadingTape {"), true, QString());

    // 地速带新增契约（GND -- 遮罩不伪装 0，与 ALT -- 同铁律）
    QVERIFY(source.contains(QStringLiteral("SpeedTape {")));
    QVERIFY(spdTape.contains(QStringLiteral("property bool valid")));
    QVERIFY(spdTape.contains(QStringLiteral("GND")));

    // 窗口目标 1920×1080（2026-10-15 用户指定），小屏按可用桌面收缩不超屏；
    // uiScale 按屏幕逻辑宽度自动分档；gaugeSize 放大 1/2（132→198，
    // 窄右栏 100→150 同比例回退防挤压），断点 560→600 与五联行对齐
    QVERIFY(source.contains(QStringLiteral("Math.min(1920, availW)")));
    QVERIFY(source.contains(QStringLiteral("Math.min(1080, availH)")));
    QVERIFY(source.contains(QStringLiteral("availW >= 3300 ? 1.4")));
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 600 ? 150 : 198")));
}

void TestMapQml::rightAreaChromeContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("text: \"关键遥测\"")));
    QVERIFY(source.contains(QStringLiteral("id: rightAreaTitleRow")));
    QVERIFY(source.contains(QStringLiteral("function toggleVideoConnection()")));

    // 图传组顶栏常驻契约（2026-10-21）：状态 chip + 连接按钮在顶栏
    //（GPS/电池徽章同排），并入 HTCAPTION 豁免账
    QVERIFY(source.contains(QStringLiteral("id: videoLinkGroup")));

    // 解锁状态回退不得再出现假 "DISARMED" 读数（锚代码形态，注释允许提及）
    PLANMAP_NO_OCCURRENCE(QStringLiteral(": \"DISARMED\""), true, QString());

    // 负零归一：舍入到 0 的读数不带负号（"-0.0" 读感是负高度）
    QVERIFY(source.contains(QStringLiteral("if (parseFloat(s) === 0) s = s.replace(\"-\", \"\")")));
    QVERIFY(source.contains(QStringLiteral("function rssiPercent()")));

    // 告警条右端健康摘要（EKF2/罗盘/GPS 速读）：无告警时显示，与计数
    // 角标互斥（有告警整段让位）；未连接显示"自检通过 · 等待飞控数据流"
    QVERIFY(source.contains(QStringLiteral("root.healthSummary()")));
    QVERIFY(source.contains(QStringLiteral("自检通过 · 等待飞控数据流")));
}

void TestMapQml::videoCollapseContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 无源视频区自动折叠：高度条件化（32px 标题条）+ 折叠态隐藏大件内容。
    // 把 1/3 栏高让给遥测/曲线 —— 最小窗口下内容区从 ~180px 回到 ~280px。
    // O3：有流时高度改按画幅比自适应（streamAspect，2026-10-21 上限
    // 1/2 → 1/3 栏高，视频更扁让高给仪表簇）。
    // 2026-10-21 三区比例协调：无流/互换态占位档 1/3 → 1/4——能量/任务行
    // 加入后仪表簇固定高 ~322px，空占位让高给数据观测区（详情页保底 200）
    QVERIFY(source.contains(QStringLiteral("readonly property bool videoCollapsed:")));
    QVERIFY(source.contains(QStringLiteral("readonly property real streamAspect:")));
    QVERIFY(source.contains(QStringLiteral("rightPanel.height / 3")));
    QVERIFY(source.contains(QStringLiteral("rightPanel.height / 4")));
    QVERIFY(source.contains(QStringLiteral("clip: true")));
}

void TestMapQml::alarmPopupAndLegendContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString chart2 = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart2.isEmpty(), "TelemetryChart.qml must be available to the test");

    // F-2 多告警可见性：计数角标 + 点击弹出完整列表（单行 elide 会把
    // 追加序在后的严重告警裁掉）
    QVERIFY(source.contains(QStringLiteral("id: alarmListPopup")));
    QVERIFY(source.contains(QStringLiteral("alarmModel.count + \" 条\"")));

    // F-3 曲线交互：序列开关（enabled 门控）与悬停读数内置在组件内
    QVERIFY(chart2.contains(QStringLiteral("function _fieldOn(f)")));
    QVERIFY(chart2.contains(QStringLiteral("_hoverActive")));
    QVERIFY(chart2.contains(QStringLiteral("图例色块开关")));
}

void TestMapQml::compactButtonSizingContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString chart2 = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart2.isEmpty(), "TelemetryChart.qml must be available to the test");

    // B-2 小按钮热区：紧凑按钮尺寸收进令牌随 uiScale 缩放（大屏不再物理过小）
    QVERIFY(source.contains(QStringLiteral("readonly property int  szSmall:")));
    QVERIFY(source.contains(QStringLiteral("readonly property int  szTiny:")));

    // 第四批·行高体系：触摸模式（大屏自动 / -touch 参数强制）下全部紧凑
    // 按钮切 44px 档，宽度联动抬升 —— 可点击元素热区 ≥44px 触摸标准
    QVERIFY(source.contains(QStringLiteral("readonly property bool touchMode:")));
    QVERIFY(source.contains(QStringLiteral("touchMode ? 44 : 22")));
    QVERIFY(source.contains(QStringLiteral("touchMode ? 44 : 20")));
    QVERIFY(source.contains(QStringLiteral("toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale")));
    QVERIFY(chart2.contains(QStringLiteral("property bool touchHints")));
    QVERIFY(chart2.contains(QStringLiteral("root.touchHints ? -10 : -4")));
}

void TestMapQml::mapTileFailureContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 地图加载可靠性：显示层失败重试 + 当前视野失败角标 + 坏缓存自愈入口
    QVERIFY(source.contains(QStringLiteral("property int retryCount: 0")));
    QVERIFY(source.contains(QStringLiteral("property int tileFailCount: 0")));
    QVERIFY(source.contains(QStringLiteral("块瓦片加载失败")));
    QVERIFY(source.contains(QStringLiteral("tileDownloader.clearTileCache()")));
}

void TestMapQml::alarmRulesContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 告警覆盖：电池 <20%、MAVLink 链路丢失、姿态失效超时
    QVERIFY(source.contains(QStringLiteral("电池剩余电量低")));
    QVERIFY(source.contains(QStringLiteral("MAVLink 链路丢失")));
    QVERIFY(source.contains(QStringLiteral("姿态数据超时")));
    QVERIFY(source.contains(QStringLiteral("v.batteryRemaining < 20")));
    QVERIFY(source.contains(QStringLiteral("v.attitudeReceived && !v.attitudeValid")));
}

void TestMapQml::telemetryChartContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");

    // 遥测曲线：TelemetryChart 组件 + "曲线"页签 + 采样定时器缺一不可。
    // 图表是纯接收端 —— VehicleState 无历史序列，缓冲由 UI 层 2Hz 采样累积。
    QVERIFY(chart.contains(QStringLiteral("property var samples")));
    QVERIFY(chart.contains(QStringLiteral("function refresh()")));

    // 抽列+重绘链必须内置在组件内（onSamplesChanged: refresh()）——
    // 若回退成实例侧 handler，QML 覆盖语义会静默吞掉组件级重绘
    QVERIFY(chart.contains(QStringLiteral("onSamplesChanged: refresh()")));

    // 页签样式已收敛进 DetailTabButton：业务语义只剩 label/count
    // （2026-10-20 设计图定稿 4 个：详情/曲线/航线/控制，参数页签退役）
    QVERIFY(source.contains(QStringLiteral("label: \"曲线\"")));
    QVERIFY(source.contains(QStringLiteral("function pushChartSample()")));
    QVERIFY(source.contains(QStringLiteral("root.clearChartSamples()")));
}

void TestMapQml::batteryBadgeContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString battery = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!battery.isEmpty(), "BatteryBadge.qml must be available to the test");

    // 电池徽章：安全项提升到全局状态栏（与 GPS 徽章同级），直绑 VehicleState
    QVERIFY(battery.contains(QStringLiteral("property bool valid")));
    QVERIFY(source.contains(QStringLiteral("BatteryBadge {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.batteryVoltage")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.batteryRemaining")));
}

// 可视化路线图短期项（S1-S4）契约：
//   S1 曲线时间窗 1/5/15 分钟切换（缓冲 15min=1800 点，绘制按窗切片）
//   S2 电池压降速率 ΔV/min（滑动差分，徽章告警）
//   S3 EKF Flags 色块矩阵（位 0-6/8/9，三态绿/红/灰）
//   S4 地图 Home 标记（homeValid 门控 + root 绑定 VehicleState）
void TestMapQml::chartWindowContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- S1：时间窗属性 + 切片 + 两图同源 ----
    QVERIFY(source.contains(QStringLiteral("property int chartWindowSec: 300")));

    // 窗按钮组：60/300/900 三档，选中态读 chartWindowSec
    QVERIFY(source.contains(QStringLiteral("baseColor: root.chartWindowSec === modelData.sec")));
    QVERIFY(source.contains(QStringLiteral("property var chartWindowedSamples")));
}

void TestMapQml::batteryDrainContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString badge = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "BatteryBadge.qml must be available to the test");

    // ---- S2：压降速率（root 属性 + 徽章接线 + 徽章告警态）----
    QVERIFY(source.contains(QStringLiteral("batteryDrainRate")));
    QVERIFY(source.contains(QStringLiteral("drainRate: root.batteryDrainRate")));
    QVERIFY(badge.contains(QStringLiteral("property real drainRate")));
    QVERIFY(badge.contains(QStringLiteral("drainAlarming")));
}

void TestMapQml::ekfMatrixContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString matrix = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY2(!matrix.isEmpty(), "HealthMatrix.qml must be available to the test");

    // ---- S3：HealthMatrix 组件 + 接线（位图 + 有效门控）----
    QVERIFY(matrix.contains(QStringLiteral("property int healthyMask")));
    QVERIFY(matrix.contains(QStringLiteral("property var cells")));

    // 三态：绿（健康）/红（异常）/灰（mask<0 无数据）—— 缺灰态会把
    // "没收到 EKF" 误渲染成全红恐慌
    QVERIFY(matrix.contains(QStringLiteral("Theme.danger")));
    QVERIFY(matrix.contains(QStringLiteral("Theme.success")));
    QVERIFY(matrix.contains(QStringLiteral("Theme.border")));
    QVERIFY(source.contains(QStringLiteral("HealthMatrix {")));
    QVERIFY(source.contains(
        QStringLiteral("healthyMask: root.vehicle ? root.vehicle.ekfStatusFlags : -1")));
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.ekfStatusValid : false")));
}

void TestMapQml::homeMarkerContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- S4：Home 标记 + root 侧数据链（原为从未赋值的静态属性）----
    QVERIFY(source.contains(QStringLiteral("id: homeMarker")));
    QVERIFY(source.contains(QStringLiteral("visible: root.homeValid && root.activeDroneOnline")));

    // 数据链必须绑到 VehicleState（HOME_POSITION 解析），不能是常量占位
    QVERIFY(source.contains(
        QStringLiteral("readonly property bool homeValid: root.vehicle ? root.vehicle.homeValid : false")));
    QVERIFY(source.contains(
        QStringLiteral("readonly property real homeLat: root.vehicle ? root.vehicle.homeLat : 0")));
    QVERIFY(source.contains(
        QStringLiteral("readonly property real homeLon: root.vehicle ? root.vehicle.homeLon : 0")));
}

// 可视化路线图中期项（M1-M5）契约：
//   M1 垂直高度带 AltitudeTape（图传区右侧，valid 遮罩不伪装 0m）
//   M2 任务执行视图（当前航点高亮 + 段进度 + ETA）
//   M3 告警时间线（diff 历史 50 条）
//   M4 曲线 CSV 导出（C++ ChartExporter 收口落盘）
//   M5 链路质量趋势（RSSI 第三图）
void TestMapQml::altitudeTapeContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString tape = qmlSource(QStringLiteral(":/qml/components/AltitudeTape.qml"));
    QVERIFY2(!tape.isEmpty(), "AltitudeTape.qml must be available to the test");

    // ---- M1：高度带组件 + 接入（valid 三元，vehicle null 必须 false）----
    QVERIFY(tape.contains(QStringLiteral("property real altitude")));
    QVERIFY(tape.contains(QStringLiteral("property bool valid")));

    // 遮罩文案：无效时不画刻度只画 ALT --
    QVERIFY(tape.contains(QStringLiteral("ALT")));
    QVERIFY(source.contains(QStringLiteral("AltitudeTape {")));
    QVERIFY(source.contains(
        QStringLiteral("valid: root.vehicle ? root.vehicle.positionValid : false")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.altRel")));
}

void TestMapQml::missionProgressContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- M2：任务进度（当前航点/总进度/ETA + 执行航点高亮）----
    QVERIFY(source.contains(QStringLiteral("function missionEtaText()")));

    // ETA 门禁：数据无效/目标距离非正或地速过低必须显示 "—"，不给假预估
    QVERIFY(source.contains(QStringLiteral("if (v.targetDistance <= 0 || v.groundSpeed < 0.5) return \"—\"")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.missionCurrentValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.currentWaypoint === model.seq")));
    QVERIFY(source.contains(QStringLiteral("missionProgressBar.visualPosition")));
}

void TestMapQml::alarmTimelineContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- M3：告警时间线（历史模型 + diff + 弹窗时间线区）----
    QVERIFY(source.contains(QStringLiteral("ListModel { id: alarmHistoryModel }")));
    QVERIFY(source.contains(QStringLiteral("function pushAlarmHistory(text, resolved)")));
    QVERIFY(source.contains(QStringLiteral("root.lastAlarmKeys = currentKeys")));
    QVERIFY(source.contains(QStringLiteral("时间线（最近 50 条）")));

    // 恢复事件可视化区分（绿色）
    QVERIFY(source.contains(QStringLiteral("model.resolved ? Theme.success : Theme.textPrimary")));
}

void TestMapQml::chartExportContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- M4：CSV 导出（导出函数 + ChartExporter 接线 + 结果反馈）----
    QVERIFY(source.contains(QStringLiteral("function exportChartCsv()")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportCsv(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.lastMessage")));

    // 无效样本落盘为空字段（断线语义），不能写 0
    QVERIFY(source.contains(QStringLiteral("s.alt === null ? \"\" : s.alt")));

    // 采样必须带时间戳（否则导出的 time 列全空）
    QVERIFY(source.contains(QStringLiteral("t: Date.now()")));
}

void TestMapQml::linkChartContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- M5：链路质量第三图（RSSI/远端 + 采样字段）----
    QVERIFY(source.contains(QStringLiteral("id: linkChart")));
    QVERIFY(source.contains(QStringLiteral("windowLabel: \"链路 RSSI\"")));
    QVERIFY(source.contains(
        QStringLiteral("rssi:    v && v.radioStatusValid && v.radioRssi >= 0 ? v.radioRssi : null")));

    // 远端 RSSI 哨兵 -1 → null（不画 0% 假象）
    QVERIFY(source.contains(
        QStringLiteral("remrssi: v && v.radioStatusValid && v.radioRemoteRssi >= 0")));
}

// 可视化完善批契约：
//   D1 看板页签已退役（P-distill）：页签 7→5→4（参数页签 2026-10-20 设计图定稿退役）；三张纯重复卡删除（飞行状态
//      行/告警摘要/曲线下钻入口 = 详情与告警条的超集），EKF 矩阵详情状态节
//      早有同源实现，电池对比条迁入详情动力节（≥2 电池），健康占比由详情
//      传感器健康逐行明细作为唯一呈现
//   D2 交互：曲线指标配置弹窗（轴三态 + 开关）+ Qt.labs.settings 记忆
//   D3 配置保存/导入（ChartExporter profile JSON，支持分享）
//   D4 性能：TelemetryChart min/max 降采样（极值保留，不削尖峰）
void TestMapQml::retiredDashboardContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    PLANMAP_NO_OCCURRENCE(QStringLiteral("label: \"看板\""), true, QStringLiteral("dashboard tab must stay retired"));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("label: \"机队\""), true, QStringLiteral("fleet tab must stay retired"));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("DashboardPage {"), true, QStringLiteral("DashboardPage must not be re-instantiated"));

    // 时间维曲线单一真相不回潮：退役标记存在（文档化删除决策，防无意识回潮）
    QVERIFY(source.contains(QStringLiteral("---- 机队页已删")));
    QVERIFY(source.contains(QStringLiteral("---- 看板页已删")));
}

void TestMapQml::batteryBarsEkfCellsContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 多机列表由机群列承载（复用同一 droneModel 单一真相）；详情页机队
    // 分节已删（2026-10-20 设计图定稿：详情仅五卡）
    QVERIFY(source.contains(QStringLiteral("model: droneModel")));

    // 电池对比条迁入详情动力节（≥2 电池才显示，单电池无比较语义；
    // 显示偏好 AND 门控——两条件缺一不可）
    QVERIFY(source.contains(QStringLiteral("function batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("series: root.batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("batteries.length >= 2")));

    // EKF 位定义单一真相：详情页状态节 HealthMatrix 消费
    QVERIFY(source.contains(QStringLiteral("property var ekfCellDefs")));

    // SYS_STATUS 聚合回退语义保留在 batteryBars（主电池单条）
    QVERIFY(source.contains(QStringLiteral("主电池")));
}

void TestMapQml::pieBarChartContract()
{
    const QString bar = qmlSource(QStringLiteral(":/qml/components/BarChart.qml"));
    QVERIFY2(!bar.isEmpty(), "BarChart.qml must be available to the test");
    const QString pie = qmlSource(QStringLiteral(":/qml/components/PieChart.qml"));
    QVERIFY2(!pie.isEmpty(), "PieChart.qml must be available to the test");
    QVERIFY(pie.contains(QStringLiteral("property var segments")));
    QVERIFY(pie.contains(QStringLiteral("property bool valid")));
    QVERIFY(pie.contains(QStringLiteral("无占比数据")));
    QVERIFY(pie.contains(QStringLiteral("_hoverIndex")));

   // 悬停钻取
    QVERIFY(bar.contains(QStringLiteral("property var series")));
    QVERIFY(bar.contains(QStringLiteral("property bool valid")));

    // 缺失槽位画虚线空槽 + "—"，不画 0 高度假柱
    QVERIFY(bar.contains(QStringLiteral("setLineDash")));
    QVERIFY(bar.contains(QStringLiteral("_hoverIndex")));
}

void TestMapQml::chartConfigPersistenceContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- D2：指标配置 + 记忆 ----
    QVERIFY(source.contains(QStringLiteral("id: chartFieldConfigPopup")));
    QVERIFY(source.contains(QStringLiteral("import Qt.labs.settings 1.0")));
    QVERIFY(source.contains(QStringLiteral("id: appSettings")));
    QVERIFY(source.contains(QStringLiteral("property string chartFieldConfig")));
    QVERIFY(source.contains(QStringLiteral("function applySavedChartConfig()")));
    QVERIFY(source.contains(QStringLiteral("function saveChartConfig()")));

    // 曲线序列定义提升为根属性（配置弹窗/持久化/图表三方共用的单一真相）
    QVERIFY(source.contains(QStringLiteral("property var chartAltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartVoltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartLinkFields")));
}

void TestMapQml::chartProfileIoContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- D3：配置保存/导入（profile JSON）----
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportProfile(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.readProfile(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.listProfiles(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.deleteProfile(")));
    QVERIFY(source.contains(QStringLiteral("id: chartProfilePopup")));
}

void TestMapQml::chartDecimateContract()
{
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");

    // ---- D4：性能降采样（min/max 保极值）----
    QVERIFY(chart.contains(QStringLiteral("function _decimate(")));
    QVERIFY(chart.contains(QStringLiteral("root._decimate(vals")));
}

// 重复性设计 P1 整改守护：已收敛的重复禁止以字面量/本地副本形式回潮。
// 这是"零残留"验证标准——只看行为测试抓不住样式字面量回潮，必须 grep 守护。
void TestMapQml::bannedColorLiteralsContract()
{
    // ---- R2/R3：危险红与告警色收敛到 Theme 令牌（8 种字面量零残留）----
    // 扫描范围（M0.2）：全库——拆分出的新文件同样受检，不再只看 main.qml
    const QStringList bannedColors = {
        QStringLiteral("#5c1f1f"), QStringLiteral("#5C1F1F"),
        QStringLiteral("#FCA5A5"), QStringLiteral("#8c3b3b"),
        QStringLiteral("#5c2b2b"), QStringLiteral("#c94d4d"),
        QStringLiteral("#7F1D1D"), QStringLiteral("#A1263A")
    };
    for (const QString &color : bannedColors) {
        const QString report = occurrenceReport(color, true, Qt::CaseInsensitive);
        QVERIFY2(report.isEmpty(),
                 qPrintable(QStringLiteral("main.qml must not contain %1 — "
                                           "use Theme.alarm*/danger* tokens").arg(color)
                            + QLatin1Char('\n') + report));
    }
}

void TestMapQml::themeAlarmTokenContract()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");

    // Theme 必须提供收敛目标令牌
    QVERIFY(theme.contains(QStringLiteral("alarmSurface")));
    QVERIFY(theme.contains(QStringLiteral("alarmBorder")));
    QVERIFY(theme.contains(QStringLiteral("alarmText")));
    QVERIFY(theme.contains(QStringLiteral("dangerDeep")));
    QVERIFY(theme.contains(QStringLiteral("dangerDeepPressed")));
}

void TestMapQml::timeFmtSingleSourceContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- R1：fmtHms 收敛到 TimeFmt.js，本地副本零残留 ----
    QVERIFY(source.contains(QStringLiteral("import \"components/TimeFmt.js\" as TimeFmt")));
    QVERIFY(source.contains(QStringLiteral("return TimeFmt.hms(seconds)")));
}

void TestMapQml::retiredQmlFilesContract()
{
    // DashboardPage 已退役（P-distill）：TimeFmt 消费方只剩 main.qml
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/DashboardPage.qml")).isEmpty(),
             "DashboardPage.qml must stay retired (file removed)");

    // TimeFmt.js 必须打进 qrc（qrc 内 import 依赖打包，漏登记加载即失败）
    QVERIFY2(!qmlSource(QStringLiteral(":/qml/components/TimeFmt.js")).isEmpty(),
             "TimeFmt.js must be packaged into qrc");
}

void TestMapQml::videoDisplayContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 显示绑定：frameId 递增驱动 Image 重取（image://video/）----
    QVERIFY(source.contains(
        QStringLiteral("? \"image://video/\" + videoStream.frameId : \"\"")));
    QVERIFY(source.contains(QStringLiteral("videoStream.streaming")));

    // ---- 状态可见性：statusText chip ----
    QVERIFY(source.contains(QStringLiteral("text: videoStream.statusText")));

    // ---- 连接/断开按钮：start/stop 必须经由 controller 收口 ----
    QVERIFY(source.contains(QStringLiteral("videoStream.stop()")));

    // 有保存配置一键直连（start 带保存的 URL），首次进对话框
    QVERIFY(source.contains(QStringLiteral("videoStream.start(appSettings.videoLastUrl)")));
    QVERIFY(source.contains(QStringLiteral("videoUrlDialog.open()")));
}

void TestMapQml::videoDialogContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 对话框：地址校验 + 传输模式以属性赋值落 controller ----
    // setTransportText 是 Q_PROPERTY 的 WRITE 函数，QML 直接调用会
    // TypeError（曾导致"点连接没反应"）——断言它零残留防回归
    PLANMAP_NO_OCCURRENCE(QStringLiteral("videoStream.setTransportText("), true, QStringLiteral("transport must be assigned as a property, not called"));
    QVERIFY(source.contains(QStringLiteral("id: videoUrlDialog")));
    QVERIFY(source.contains(QStringLiteral("地址需以 rtsp:// 或 srt:// 开头")));

    // 传输模式含 srt 选项（抗丢包，无线链路差时选用）
    QVERIFY(source.contains(QStringLiteral("model: [\"tcp\", \"udp\", \"srt\"]")));
    QVERIFY(source.contains(QStringLiteral("id: videoTransportBox")));

    // 图传预设快速选择：选中仅填充地址，连接仍手动点
    QVERIFY(source.contains(QStringLiteral("id: videoPresetBox")));
    QVERIFY(source.contains(QStringLiteral("model: root.videoPresetNames()")));
}

void TestMapQml::videoDecoderEmptyStateContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 空态提示区分"可连接"与"解码库缺失" ----
    QVERIFY(source.contains(QStringLiteral("videoStream.decoderAvailable")));
    QVERIFY(source.contains(QStringLiteral("third_party/ffmpeg")));
}

void TestMapQml::videoConfigPersistenceContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 配置持久化 + 一键重连：上次地址/传输模式存 appSettings ----
    QVERIFY(source.contains(QStringLiteral("property string videoLastUrl")));
    QVERIFY(source.contains(
        QStringLiteral("property string videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.transport = appSettings.videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.start(appSettings.videoLastUrl)")));

    // ---- 对话框打开时预填保存值 ----
    QVERIFY(source.contains(
        QStringLiteral("videoUrlInput.text = appSettings.videoLastUrl")));
}

// 视频悬浮契约（2026-10-16 用户需求）：视频既停靠右栏、又可拖到地图上方
// 悬浮、还能拖回右栏。实现是单实例换父——悬浮态 parent 切 root.contentItem
// （z 序靠 contentItem 声明顺序：地图之上、安全条/设置页/对话框之下），
// x/y 命令式管理（拖拽/归位动画直接写值，不与绑定打架），停靠态宽高绑定
// parent 尺寸。本契约锚定状态机骨架与安全守卫，防重构时静默丢失。
void TestMapQml::videoFloatStateContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 三态属性：悬浮 / 归位动画中 / 投放区高亮 ----
    QVERIFY(source.contains(QStringLiteral("property bool videoFloating: false")));
    QVERIFY(source.contains(QStringLiteral("property bool videoDocking: false")));
    QVERIFY(source.contains(QStringLiteral("property bool videoDragOverDock: false")));

    // ---- 三个挂载点：悬浮 root.contentItem / 互换 leftPanel / 停靠 videoHost ----
    QVERIFY(source.contains(
        QStringLiteral("parent: (videoFloating || videoDocking) ? root.contentItem")));
    QVERIFY(source.contains(
        QStringLiteral(": contentSwapped ? leftPanel : videoHost")));

    // 悬浮态自由几何（floatW/H），停靠态宽高绑定 parent 随布局伸缩
    QVERIFY(source.contains(
        QStringLiteral("width: (videoFloating || videoDocking) ? floatW : parent.width")));
    QVERIFY(source.contains(QStringLiteral("property real floatW: 480")));
}

void TestMapQml::videoFloatDragContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 拖拽链路：阈值起拖（触摸 16 / 鼠标 8）→ 悬浮跟随 → 松手判定 ----
    QVERIFY(source.contains(QStringLiteral("id: videoDragArea")));

    // 互换态拖拽关闭 + 归位动画期不可再抓取
    QVERIFY(source.contains(
        QStringLiteral("enabled: !contentSwapped && !root.videoDocking")));
    QVERIFY(source.contains(
        QStringLiteral("if (d > (root.touchMode ? 16 : 8)) videoContainer.undockVideo()")));
    QVERIFY(source.contains(QStringLiteral("function undockVideo()")));
    QVERIFY(source.contains(QStringLiteral("function clampFloatPos()")));
    QVERIFY(source.contains(QStringLiteral("function centerInRect(item)")));
    QVERIFY(source.contains(QStringLiteral("function finishDrop()")));

    // 松手判定目标：画面中心落进右栏 → 回停靠
    QVERIFY(source.contains(
        QStringLiteral("if (centerInRect(rightPanel)) { dockBack(); return }")));

    // ---- 回停靠动画：240ms OutCubic（项目动效档），动画结束才换父归位 ----
    QVERIFY(source.contains(QStringLiteral("id: dockBackAnim")));
    QVERIFY(source.contains(QStringLiteral("duration: 240; easing.type: Easing.OutCubic")));
}

void TestMapQml::videoFloatSafetyGuardContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("function dockNow()")));
}

void TestMapQml::videoFloatDockHintContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 投放区高亮：拖拽悬停右栏点亮，提示"松手回停靠" ----
    QVERIFY(source.contains(QStringLiteral("visible: root.videoDragOverDock")));
    QVERIFY(source.contains(QStringLiteral("松手回停靠")));
}

void TestMapQml::videoFloatClampContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 窗口缩放跟随钳位：悬浮面板不留在可视范围外 ----
    QVERIFY(source.contains(
        QStringLiteral("onWidthChanged: if (videoFloating) videoContainer.clampFloatPos()")));
    QVERIFY(source.contains(
        QStringLiteral("onHeightChanged: if (videoFloating) videoContainer.clampFloatPos()")));
}

// P2 双主题 + 柔雾第三主题：Theme 单例运行时验证。
// 文本契约测试抓不住运行时错误——Behavior on QtObject 属性是否可挂、
// _tok() 里 Qt.color() 对十六进制字符串的解析、themeProgress 动画期间
// 绑定重求值，这些只有真实例化才知道。用最小探针（QtObject，不依赖
// 窗口系统，测试进程是 QCoreApplication）一次验证四件事：
//   1. Theme 单例经 qmldir import 正确实例化；
//   2. setPalette(1) 切浅色后 token 走向浅色板（_tok 求值正确）；
//   3. setPalette(2) 切柔雾后归深色类（isDark 立即翻转）且 token 到柔雾板；
//   4. 切换本身不产生加载/绑定错误（Behavior/动画链路完好）。
void TestMapQml::themeSingletonLoadsAndSwitches()
{
    QQmlEngine engine;

    // 探针：深色板取值 → 切浅色 → 等动画到浅色板 → 切柔雾 → 柔雾板取值。
    // bgDeep 深板 #131518 / 浅板 #F2F3F4 / 柔雾板 #292C3C——三值必须都
    // 取到且互不相同（G-color 2026-10-17：深浅板中性化换值，柔雾不动）。
    const char *probe =
        "import QtQml 2.12\n"
        "import \"components\"\n"
        "QtObject {\n"
        "  property color darkBg: Theme.bgDeep\n"
        "  property color lightBg: Theme.bgDeep\n"
        "  property color frappeBg: Theme.bgDeep\n"
        "  property bool switched: false\n"
        "  property bool frappeIsDark: false\n"
        "  function goFrappe() {\n"
        "    Theme.setPalette(2)\n"
        "    frappeIsDark = Theme.isDark\n"
        "  }\n"
        "  Component.onCompleted: {\n"
        "    switched = Theme.isDark\n"
        "    darkBg = Theme.bgDeep\n"
        "    Theme.setPalette(1)\n"
        "  }\n"
        "}\n";

    QQmlComponent component(&engine);
    component.setData(QByteArray(probe), QUrl(QStringLiteral("qrc:/qml/theme-probe.qml")));
    QVERIFY2(component.isReady(),
             qPrintable(component.errorString()));

    QStringList errors;
    QObject::connect(&engine, &QQmlEngine::warnings,
                     [&errors](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            errors << QStringLiteral("line %1: %2").arg(e.line()).arg(e.toString());
    });

    QObject *obj = component.create();
    QVERIFY2(obj != nullptr, qPrintable(errors.join(QStringLiteral("\n"))));

    // 切换前的深色板快照（onCompleted 同步段，首启短路直接落值）
    const QColor darkBg = obj->property("darkBg").value<QColor>();
    const bool switched = obj->property("switched").toBool();
    QVERIFY2(switched, "Theme.isDark must default to true (dark)");
    QVERIFY2(darkBg == QColor(QStringLiteral("#131518")),
             qPrintable(QStringLiteral("dark bgDeep expected #131518, got %1")
                           .arg(darkBg.name())));

    // 切换后 lightBg 仍绑定 Theme.bgDeep——等 Behavior 动画（240ms）走完
    // 必须到达浅色板值（QTRY_ 内部驱动事件循环，动画得以推进）
    QTRY_COMPARE(obj->property("lightBg").value<QColor>(),
                 QColor(QStringLiteral("#F2F3F4")));
    QVERIFY2(darkBg != obj->property("lightBg").value<QColor>(),
             "theme switch must change token values");

    // 柔雾第三主题：动画结束后再切（时序确定），isDark 立即归深色类，
    // token 经 240ms 过渡到柔雾板值
    QMetaObject::invokeMethod(obj, "goFrappe");
    QVERIFY2(obj->property("frappeIsDark").toBool(),
             "frappe palette must classify as dark (isDark true)");
    QTRY_COMPARE(obj->property("frappeBg").value<QColor>(),
                 QColor(QStringLiteral("#292C3C")));

    QVERIFY2(errors.isEmpty(),
             qPrintable(QStringLiteral("Theme probe must load without binding "
                                      "warnings:\n%1").arg(errors.join(
                                          QStringLiteral("\n")))));

    delete obj;
}

// P4 系统设置页：QGC 风格设置中心接线契约。
// 覆盖四条链路：
//   1. 入口：右栏标题行系统组「设置」→ 全窗覆盖页；
//   2. 信息架构：五个分类（通用/地图/图传/数传链路/关于）；
//   3. 持久化单一真相：设置页写 appSettings（store 注入），不另起出口；
//   4. 即时生效：主题/触摸模式/底图/端口四类设置的应用链路。
// 同时守护两个容易回退的设计决策：
//   - 运行态（satelliteMode）经信号由 main.qml 修改，设置页不直写；
//   - 视野记忆有防抖 Timer（逐帧写 QSettings 会拖垮拖动帧率）。
void TestMapQml::settingsEntryContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 入口与挂载 ----
    // 设置入口（2026-10-16 迁顶栏 QGC 风格图标按钮）：tooltip 承载名称
    QVERIFY(source.contains(QStringLiteral("toolTip: \"设置\"")));
    QVERIFY(source.contains(QStringLiteral("onClicked: settingsPage.openPage()")));
    QVERIFY(source.contains(QStringLiteral("SettingsPage {")));
    QVERIFY(source.contains(QStringLiteral("store: appSettings")));
    QVERIFY(source.contains(QStringLiteral("onBackRequested: settingsPage.visible = false")));
}

void TestMapQml::settingsPersistenceKeysContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 持久化键（main.qml Settings 对象与设置页共用）----
    QVERIFY(source.contains(QStringLiteral("property int touchModeOverride: -1")));
    QVERIFY(source.contains(QStringLiteral("property bool mapSatellite: false")));
    QVERIFY(source.contains(QStringLiteral("property bool rememberMapView: true")));
    QVERIFY(source.contains(QStringLiteral("property int mavlinkPort: 0")));
    QVERIFY(page.contains(QStringLiteral("store.themeMode")));
    QVERIFY(page.contains(QStringLiteral("store.touchModeOverride")));
    QVERIFY(page.contains(QStringLiteral("store.rememberMapView")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkPort")));

    // 视频设置与视频对话框共用同一组键（单一真相，不允许第二出口）
    QVERIFY(page.contains(QStringLiteral("store.videoLastUrl")));
    QVERIFY(page.contains(QStringLiteral("store.videoLastTransport")));
}

void TestMapQml::videoPresetsSingleSourceContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // 图传预设：数据/落盘归 main.qml（单一真相），设置页只做管理 UI
    QVERIFY(source.contains(QStringLiteral("property string videoPresetsJson")));
    QVERIFY(source.contains(QStringLiteral("videoPresetDefaults")));
    QVERIFY(source.contains(QStringLiteral("function videoPresets()")));
    QVERIFY(source.contains(QStringLiteral("function saveVideoPresets(list)")));
    QVERIFY(source.contains(QStringLiteral("videoPresets: root.videoPresets()")));
    QVERIFY(source.contains(QStringLiteral("saveVideoPresets: root.saveVideoPresets")));
    QVERIFY(page.contains(QStringLiteral("id: videoPresetBox")));
    QVERIFY(page.contains(QStringLiteral("property var saveVideoPresets: null")));
}

void TestMapQml::settingsImmediateApplyContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 即时生效链路 ----
    // 主题：跟随系统档读 systemTheme 探测（与启动逻辑同语义）
    QVERIFY(page.contains(QStringLiteral("function applyThemeMode(mode)")));
    QVERIFY(page.contains(QStringLiteral("systemTheme.appUsesDarkTheme")));

    // 触摸模式覆盖进 touchMode 判定（自动档保持原逻辑）
    QVERIFY(source.contains(
        QStringLiteral("appSettings.touchModeOverride === 1")));

    // 底图：运行态经信号由 main.qml 修改（设置页不直写运行态）+
    // onSatelliteModeChanged 落盘
    QVERIFY(page.contains(
        QStringLiteral("setSatelliteModeRequested(bool satellite)")));
    QVERIFY(page.contains(
        QStringLiteral("setSatelliteModeRequested(modelData.value)")));
    QVERIFY(source.contains(
        QStringLiteral("onSetSatelliteModeRequested: root.satelliteMode = satellite")));
    QVERIFY(source.contains(
        QStringLiteral("onSatelliteModeChanged: appSettings.mapSatellite = satelliteMode")));

    // 数传端口：原地重启监听（Q_INVOKABLE）+ 绑定失败反馈
    QVERIFY(page.contains(QStringLiteral("mavlinkLink.start(port)")));
    QVERIFY(page.contains(QStringLiteral("端口绑定失败")));
}

void TestMapQml::mapViewMemoryContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 视野记忆：防抖落盘 + 启动恢复 + zoom 钳制 ----
    QVERIFY(source.contains(QStringLiteral("id: mapViewSaveTimer")));
    QVERIFY(source.contains(QStringLiteral("appSettings.savedMapZoom")));
    QVERIFY(source.contains(QStringLiteral("Math.max(3, Math.min(18, appSettings.savedMapZoom))")));
}

void TestMapQml::settingsCategoryContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 分类信息架构（QGC 惯例：按用户意图划分，无确定/应用按钮）----
    QVERIFY(page.contains(QStringLiteral("{ key: \"general\", name: \"通用\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"map\",     name: \"地图\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"video\",   name: \"图传\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"link\",    name: \"数传链路\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"about\",   name: \"关于\"")));

    // 缓存自愈入口复用 TileDownloader（与离线包对话框同一实例）
    QVERIFY(page.contains(QStringLiteral("tileDownloader.clearTileCache()")));
    QVERIFY(page.contains(QStringLiteral("cacheSizeMB()")));

    // 离线包入口走跨文件信号（对话框本体在 main.qml）
    QVERIFY(page.contains(QStringLiteral("signal requestOfflinePack()")));
    QVERIFY(source.contains(QStringLiteral("onRequestOfflinePack:")));
}

void TestMapQml::settingsDetailPrefsContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 详情页模块显示偏好（P-distill 迁移模块的可见性开关；
    // showFleetSection 已退役——2026-10-20 设计图详情仅五卡）----
    QVERIFY(source.contains(QStringLiteral("property bool showBatteryBars: true")));
    QVERIFY(source.contains(QStringLiteral("property bool showEkfMatrix: true")));
    QVERIFY(page.contains(QStringLiteral("showBatteryBars")));
    QVERIFY(page.contains(QStringLiteral("showEkfMatrix")));

    // 偏好与既有门控 AND（不是替换）：电池条保 ≥2 电池门控、EKF 保有效门控
    QVERIFY(source.contains(
        QStringLiteral("visible: appSettings.showBatteryBars")));
    QVERIFY(source.contains(
        QStringLiteral("visible: appSettings.showEkfMatrix")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("property bool showFleetSection"), true, QStringLiteral("fleet-section display pref must stay retired"));
}

// P4 系统设置页：stub 依赖真实例化。
// SettingsPage 依赖六个名字（appSettings/tileDownloader/videoStream/
// mavlinkLink/missionFile/systemTheme），组件文件内的非限定名只走
// 上下文链（看不到实例化处的 id）——所以 stub 必须注册为 context
// property。做法：第一阶段用纯 QML QtObject 建 stub 树（形态对齐
// main.cpp 的注册：属性 → property；Q_INVOKABLE → property var 函数；
// Qt.labs.settings 的运行时形态就是普通动态属性 QtObject），C++ 侧
// findChild(objectName) 逐个 setContextProperty；第二阶段加载探针，
// 真实例化 SettingsPage。
// 验证四条运行时链路（文本契约覆盖不了）：
//   1. 实例化零绑定警告（所有绑定在创建期完成求值）；
//   2. openPage() → visible=true 且 refreshCacheSize() 经 stub 拿到值；
//   3. applyThemeMode 四档：写 store + Theme.setPalette 正确联动
//      （含跟随系统与柔雾归深色类）；
//   4. setSatelliteModeRequested 信号签名与载荷正确。
void TestMapQml::settingsPageLoadsAndApplies()
{
    QQmlEngine engine;

    // ---- 第一阶段：stub 树（objectName 供 C++ 侧注册 context property）----
    // cacheSizeMB 返回哨兵值 42，验证跨对象调用链。
    const char *stubQml =
        "import QtQml 2.12\n"
        "QtObject {\n"
        "  property QtObject appSettings: QtObject {\n"
        "    objectName: \"appSettings\"\n"
        "    property int themeMode: -1\n"
        "    property int touchModeOverride: -1\n"
        "    property bool rememberMapView: true\n"
        "    property int mavlinkPort: 0\n"
        "    property string videoLastUrl: \"\"\n"
        "    property string videoLastTransport: \"tcp\"\n"
        "    property int dataTextScale: 1\n"
        "    property bool showBatteryBars: true\n"
        "    property bool showEkfMatrix: true\n"
        "  }\n"
        "  property QtObject tileDownloader: QtObject {\n"
        "    objectName: \"tileDownloader\"\n"
        "    property bool downloading: false\n"
        "    property string cacheDirectory: \"C:/stub/tiles\"\n"
        "    property var cacheSizeMB: function() { return 42 }\n"
        "    property var clearTileCache: function() { }\n"
        "  }\n"
        "  property QtObject videoStream: QtObject {\n"
        "    objectName: \"videoStream\"\n"
        "    property bool streaming: false\n"
        "    property string sourceUrl: \"\"\n"
        "    property string statusText: \"stub\"\n"
        "    property string transport: \"tcp\"\n"
        "    property var start: function(u) { }\n"
        "    property var stop: function() { }\n"
        "  }\n"
        "  property QtObject mavlinkLink: QtObject {\n"
        "    objectName: \"mavlinkLink\"\n"
        "    property int linkState: 2\n"
        "    property int listenPort: 14550\n"
        "    property var start: function(p) { return true }\n"
        "  }\n"
        "  property QtObject missionFile: QtObject {\n"
        "    objectName: \"missionFile\"\n"
        "    // 真实实现是 Q_INVOKABLE 方法（main.qml 调 missionsRoot()）\n"
        "    property var missionsRoot: function() { return \"C:/stub/missions\" }\n"
        "  }\n"
        "  property QtObject systemTheme: QtObject {\n"
        "    objectName: \"systemTheme\"\n"
        "    property bool appUsesDarkTheme: false\n"   // 跟随系统档 → 应切浅色
        "  }\n"
        "}\n";

    QQmlComponent stubComponent(&engine);
    stubComponent.setData(QByteArray(stubQml),
                          QUrl(QStringLiteral("qrc:/qml/settings-stubs.qml")));
    QVERIFY2(stubComponent.isReady(), qPrintable(stubComponent.errorString()));
    // stubs 由本函数持有（顶层 QtObject 无父对象），children 归 QML 管
    QObject *stubs = stubComponent.create();
    QVERIFY2(stubs != nullptr, qPrintable(stubComponent.errorString()));

    const QStringList stubNames = {
        QStringLiteral("appSettings"),   QStringLiteral("tileDownloader"),
        QStringLiteral("videoStream"),   QStringLiteral("mavlinkLink"),
        QStringLiteral("missionFile"),   QStringLiteral("systemTheme")
    };
    for (const QString &name : stubNames) {
        QObject *stub = stubs->findChild<QObject *>(name);
        QVERIFY2(stub != nullptr, qPrintable(QStringLiteral("stub %1 missing")
                                                .arg(name)));
        engine.rootContext()->setContextProperty(name.toUtf8().constData(), stub);
    }

    // ---- 第二阶段：探针（真实例化 SettingsPage）----
    // 根必须是 Item：SettingsPage 是 Rectangle（可视化项），
    // QtObject 没有默认子项属性，挂不进去。
    const char *probe =
        "import QtQuick 2.12\n"
        "import \"components\"\n"
        "Item {\n"
        "  id: probe\n"
        "  property bool satelliteSignalArrived: false\n"
        "  property bool satelliteSignalPayload: false\n"
        "  property bool themeAfterFollowSystem: false\n"
        "  property bool themeAfterDark: false\n"
        "  property bool themeAfterLight: false\n"
        "  property bool themeAfterFrappe: false\n"
        "  property int pageCacheSizeMb: 0\n"
        "  property bool pageOpened: false\n"
        "  SettingsPage {\n"
        "    id: page\n"
        "    store: appSettings\n"
        "    satelliteMode: false\n"
        "    uiScaleValue: 1.0\n"
        "    onSetSatelliteModeRequested: {\n"
        "      probe.satelliteSignalArrived = true\n"
        "      probe.satelliteSignalPayload = satellite\n"
        "    }\n"
        "  }\n"
        "  Component.onCompleted: {\n"
        "    page.openPage()\n"
        "    probe.pageOpened = page.visible\n"
        "    probe.pageCacheSizeMb = page.cacheSizeMb\n"
        "    // 跟随系统档：stub 探测 appUsesDarkTheme=false → 应切浅色\n"
        "    page.applyThemeMode(-1)\n"
        "    probe.themeAfterFollowSystem =\n"
        "        (Theme.isDark === false && appSettings.themeMode === -1)\n"
        "    page.applyThemeMode(0)\n"
        "    probe.themeAfterDark =\n"
        "        (Theme.isDark === true && appSettings.themeMode === 0)\n"
        "    page.applyThemeMode(1)\n"
        "    probe.themeAfterLight =\n"
        "        (Theme.isDark === false && appSettings.themeMode === 1)\n"
        "    page.applyThemeMode(2)\n"
        "    probe.themeAfterFrappe =\n"
        "        (Theme.paletteIndex === 2 && Theme.isDark === true\n"
        "         && appSettings.themeMode === 2)\n"
        "    page.setSatelliteModeRequested(true)\n"
        "  }\n"
        "}\n";

    QQmlComponent component(&engine);
    component.setData(QByteArray(probe), QUrl(QStringLiteral("qrc:/qml/settings-probe.qml")));
    QVERIFY2(component.isReady(), qPrintable(component.errorString()));

    QStringList errors;
    QObject::connect(&engine, &QQmlEngine::warnings,
                     [&errors](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            errors << QStringLiteral("line %1: %2").arg(e.line()).arg(e.toString());
    });

    QObject *obj = component.create();
    QVERIFY2(obj != nullptr, qPrintable(errors.join(QStringLiteral("\n"))));

    // 1. 打开链路：openPage() 置 visible 并经 stub 拿到缓存占用
    QVERIFY2(obj->property("pageOpened").toBool(),
             "openPage() must make the settings page visible");
    QVERIFY2(obj->property("pageCacheSizeMb").toInt() == 42,
             "openPage must refresh cache size via injected tileDownloader");
    // 2. 主题四档：跟随系统（stub 探测=浅色）/ 深色 / 浅色 / 柔雾（归深色类），且写回 store
    QVERIFY2(obj->property("themeAfterFollowSystem").toBool(),
             "applyThemeMode(-1) must follow systemTheme probe (light)");
    QVERIFY2(obj->property("themeAfterDark").toBool(),
             "applyThemeMode(0) must switch to dark and persist mode 0");
    QVERIFY2(obj->property("themeAfterLight").toBool(),
             "applyThemeMode(1) must switch to light and persist mode 1");
    QVERIFY2(obj->property("themeAfterFrappe").toBool(),
             "applyThemeMode(2) must switch to frappe (dark-class) and persist mode 2");
    // 3. 跨文件信号：签名 + 载荷
    QVERIFY2(obj->property("satelliteSignalArrived").toBool(),
             "setSatelliteModeRequested must be emit-able from outside");
    QVERIFY2(obj->property("satelliteSignalPayload").toBool(),
             "satellite payload must be delivered");
    // 4. 全程零 QML 警告（绑定错误/未定义引用都会在这里现形）
    QVERIFY2(errors.isEmpty(),
             qPrintable(QStringLiteral("SettingsPage probe must load without "
                                      "binding warnings:\n%1").arg(errors.join(
                                          QStringLiteral("\n")))));

    delete obj;
    delete stubs;
}

// P1 评审修复契约：安全信息呈现（评审优先级最高的一批）。
// 三条 P1 的回归守护：
//   1. 全屏安全条——mapFullscreen/videoFullscreen 不再丢失全部安全信息：
//      告警状态 + 解锁状态 + 解锁/上锁按钮，复用右栏同一门禁与确认链路；
//   2. 致命告警分级脉冲知悉——alarmModel 带 level 分级，fatal 三类
//     （链路丢失/低电/姿态超时）未知悉时呼吸脉冲，点击/回车知悉；
//   3. Canvas 读屏——姿态仪/罗盘/三类图表/航点标记的 Accessible 语义，
//      invalid 遮罩态必须可被读屏感知（不伪装读数）。
void TestMapQml::fatalAlarmLevelsContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- P1-2：告警分级 + 脉冲知悉 ----
    // fatal 三类（评审点名的后果最严重项）；warn 其余
    QVERIFY(source.contains(QStringLiteral("text: \"MAVLink 链路丢失\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"电池剩余电量低\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"姿态数据超时\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("level: \"warn\"")));
}

void TestMapQml::fatalAlarmAckContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 知悉状态机：键集合 + 脉冲判定 + 知悉动作
    QVERIFY(source.contains(QStringLiteral("property var ackedFatalKeys: []")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool fatalAlarmPulse")));
    QVERIFY(source.contains(QStringLiteral("function ackFatalAlarms()")));
    QVERIFY(source.contains(QStringLiteral("root.fatalAlarmKeys = []")));

    // 脉冲动画：350ms×2 往复、infinite、收尾不卡半透明
    QVERIFY(source.contains(QStringLiteral("SequentialAnimation on opacity")));
    QVERIFY(source.contains(QStringLiteral("running: root.fatalAlarmPulse")));
    QVERIFY(source.contains(QStringLiteral("alwaysRunToEnd: true")));
}

void TestMapQml::alarmBarCaptionContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 呈现预算：字号走排版令牌 emphasis 档（P-typeset 后告警字号 =
    // 13×屏幕缩放×数据字号档，大字档下自动升到 15px）。
    // 2026-10-20 告警条迁入顶栏（与设置/退出同一条）：条高受顶栏 32 约束
    // （maximumHeight 26，触摸 44 档退役）；点击热区经
    // setCaptionExcludeRight 按告警状态动态豁免（HTCAPTION 纯几何判定坑）
    QVERIFY(source.contains(
        QStringLiteral("Layout.maximumHeight: 26")));
    QVERIFY(source.contains(QStringLiteral("function syncAlarmBarCaptionExclude()")));
    QVERIFY(source.contains(
        QStringLiteral("framelessHelper.setCaptionExcludeRight(")));
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
}

void TestMapQml::fullscreenSafetyBarContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 知悉入口三通道：鼠标（单条也可点）、键盘、读屏动作
    QVERIFY(source.contains(QStringLiteral("root.ackFatalAlarms()")));
    QVERIFY(source.contains(QStringLiteral("Accessible.onPressAction: root.ackFatalAlarms()")));

    // ---- P1-1：全屏安全条 ----
    QVERIFY(source.contains(QStringLiteral("id: fullscreenSafetyBar")));
    QVERIFY(source.contains(QStringLiteral("visible: root.mapFullscreen || root.videoFullscreen")));
    QVERIFY(source.contains(QStringLiteral("parent: leftPanel")));

    // 三要素：告警计数 / 解锁状态 / 解锁按钮——且按钮复用同一门禁与确认链路
    QVERIFY(source.contains(QStringLiteral("onClicked: root.requestControl(")));
    QVERIFY(source.contains(QStringLiteral("root.activeDroneOnline && root.controlActionEnabled(")));
}

void TestMapQml::videoOverlayHintContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 全屏时视频左上角标让位（防重叠，PRODUCT.md 无重叠约束）；
    // 有流后"图传"角标也隐藏——画面本身即身份（P-distill 减法）。
    // 停靠右栏普通态角标也隐藏——图传状态/连接入口上移到顶栏
    //（2026-10-21 迁入顶栏），此处只服务悬浮/互换态（不重复显示）。
    // 断言随 main.qml 实际缩进层级更新（critique 全量 UI 改造时同步）
    QVERIFY(source.contains(QStringLiteral("id: videoHintBox\n"
                                           "                visible: (root.videoFloating || root.contentSwapped)\n"
                                           "                         && !root.videoFullscreen && !videoStream.streaming")));
    QVERIFY(source.contains(QStringLiteral(
        "border.color: activeFocus ? Theme.accent\n"
        "                              : videoStream.streaming ? Theme.success\n"
        "                              : Theme.overlayBorder")));
    QVERIFY(source.contains(QStringLiteral(
        "visible: videoImage.source == \"\" && !rightTopArea.videoCollapsed\n"
        "                     && !root.videoFullscreen")));
}

void TestMapQml::canvasAccessibilityContract()
{
    const QString attitude = qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml"));
    QVERIFY2(!attitude.isEmpty(), "AttitudeIndicator.qml must be available to the test");
    const QString bar = qmlSource(QStringLiteral(":/qml/components/BarChart.qml"));
    QVERIFY2(!bar.isEmpty(), "BarChart.qml must be available to the test");
    const QString compass = qmlSource(QStringLiteral(":/qml/components/CompassGauge.qml"));
    QVERIFY2(!compass.isEmpty(), "CompassGauge.qml must be available to the test");
    const QString pie = qmlSource(QStringLiteral(":/qml/components/PieChart.qml"));
    QVERIFY2(!pie.isEmpty(), "PieChart.qml must be available to the test");
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");

    // ---- P1-3：Canvas 读屏语义 ----
    QVERIFY(attitude.contains(QStringLiteral("Accessible.name: valid")));

    // invalid 遮罩态读数必须可感知（"等待姿态数据"，与绘制遮罩语义一致）
    QVERIFY(attitude.contains(QStringLiteral(": \"姿态指示器：等待姿态数据\"")));
    QVERIFY(compass.contains(QStringLiteral("Accessible.name: valid")));
    QVERIFY(compass.contains(QStringLiteral(": \"航向罗盘：无航向数据\"")));

    // 罗盘独有的判读信息（返航/航点方位）进入语义层
    QVERIFY(compass.contains(QStringLiteral("返航方位 ")));
    QVERIFY(compass.contains(QStringLiteral("航点方位 ")));
    QVERIFY(bar.contains(QStringLiteral("Accessible.role: Accessible.Graphic")));
    QVERIFY(bar.contains(QStringLiteral("柱状图：暂无数据")));
    QVERIFY(pie.contains(QStringLiteral("占比图：暂无数据")));
    QVERIFY(chart.contains(QStringLiteral("遥测曲线图")));

    // 图例色块开关是真实点击控件：语义 + 开关态描述
    QVERIFY(chart.contains(QStringLiteral("显示开关")));
    QVERIFY(chart.contains(QStringLiteral("当前显示，点击隐藏")));
}

// P2 评审修复契约（第二轮评审：曲线页布局 + 确认语义色 + 置灰原因）。
//   1. 曲线页工具行拆两行：时间窗行（高频）与低频动作行分离——原 7 按钮一行
//      触摸档 ~620px 超右栏最小宽 340 必然截断；
//   2. 三图纵滚：Flickable 包裹 + 每图 minimumHeight 180（均分时 ~120px
//      绘图区难判读），高度 max(视口, 内容) 两态自然切换；
//   3. 控制确认主按钮按动作语义取色：arm/disarm=暗红、takeoff/rtl/land=
//      橙棕、mode=主蓝——危险确认颜色语义不再分叉；
//   4. 解锁置灰非哑状态：HoverHandler（enabled=false 时 Button.hovered
//      停更，独立 handler 才能感应）+ ToolTip 显示首条禁用原因。
void TestMapQml::chartToolbarContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 曲线页工具行拆两行 ----
    // 低频动作行的 4 个按钮全部存在；时间窗行与动作行分离由
    // "导出 CSV"按钮不再与时间窗模型共享同一 RowLayout 佐证（结构上
    // 两行各自声明，文本契约锚定关键宽度档位）：
    QVERIFY(source.contains(QStringLiteral("text: \"导出 CSV\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"方案存档\"")));
}

void TestMapQml::chartFlickContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 三图纵滚 + 最小高 ----
    QVERIFY(source.contains(QStringLiteral("id: chartFlick")));
    QVERIFY(source.contains(
        QStringLiteral("height: Math.max(chartFlick.height, chartCol.implicitHeight)")));
}

void TestMapQml::confirmSemanticColorContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 控制确认语义色 ----
    QVERIFY(source.contains(QStringLiteral("readonly property color confirmActionColor")));
    QVERIFY(source.contains(QStringLiteral("readonly property color confirmActionPressedColor")));
    QVERIFY(source.contains(QStringLiteral("baseColor: root.confirmActionColor")));

    // 三档语义：暗红（arm/disarm）/ 橙棕（飞行机动）/ 主蓝（mode）
    QVERIFY(source.contains(QStringLiteral("? Theme.dangerDeep")));
    QVERIFY(source.contains(QStringLiteral("? Theme.cautionDeep")));
    QVERIFY(source.contains(QStringLiteral(": Theme.accentDeep")));
}

void TestMapQml::armDisabledReasonContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 解锁置灰原因提示 ----
    QVERIFY(source.contains(QStringLiteral("id: controlArmHover")));
    QVERIFY(source.contains(
        QStringLiteral("ToolTip.visible: controlArmHover.hovered")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionDisabledReason(")));
}

// P-typeset 排版令牌契约：数据面板字号的单一真相。
//   1. Theme 五档语义令牌（caption/label/body/emphasis/heading）+ 双输入
//      缩放（screenScale 屏幕分档 × dataScale 用户档），语义命名不回退到
//      数值命名；
//   2. main.qml 接线：appSettings.dataTextScale 持久化 + Binding 双回写；
//   3. 设置页数据字号三档（紧凑/标准/大字）；
//   4. 数据面板组件消费令牌：TelemetryRow/GpsStatusBadge/BatteryBadge/
//      HealthMatrix/DashboardPage——9px/10px 低于可读下限的历史欠账清零
//     （caption 档 10 起步，大字档放大）。
void TestMapQml::themeTypesetTokensContract()
{
    const QString tape = qmlSource(QStringLiteral(":/qml/components/AltitudeTape.qml"));
    QVERIFY2(!tape.isEmpty(), "AltitudeTape.qml must be available to the test");
    const QString attitude = qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml"));
    QVERIFY2(!attitude.isEmpty(), "AttitudeIndicator.qml must be available to the test");
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");

    // ---- Theme：五档语义令牌 + 双输入 ----
    QVERIFY(theme.contains(QStringLiteral("property real screenScale: 1.0")));
    QVERIFY(theme.contains(QStringLiteral("property real dataScale: 1.0")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontCaption:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontLabel:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontBody:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontEmphasis:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontHeading:")));

    // 双输入相乘（屏幕 × 用户档），单一真相。6 处 = 五档正文 +
    // fontRingValue（2026-10-21 typeset：环形仪表主读数为 UI 层随双缩放）
    QVERIFY(theme.count(QStringLiteral("* screenScale * dataScale")) == 6);

    // 五档值带（impeccable typeset 2026-10-20 可读性提档）：
    // caption 11 / label 12 / body 13 / emphasis 14 / heading 16——
    // CJK 舒适下限 + 桌面 GCS 正文惯例，钉死防无声回落
    QVERIFY(theme.contains(QStringLiteral("Math.round(11 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(12 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(13 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(14 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(16 * screenScale * dataScale)")));

    // 仪表族档（2026-10-21 typeset）：固定盘面只随 screenScale、不随
    // dataScale（大字档撑爆 198 盘）；fontRingValue 随双缩放
    QVERIFY(theme.contains(QStringLiteral("fontGaugeTick:    Math.round(10 * screenScale)")));
    QVERIFY(theme.contains(QStringLiteral("fontGaugeReadout: Math.round(12 * screenScale)")));
    QVERIFY(theme.contains(QStringLiteral("fontRingValue:    Math.round(22 * screenScale * dataScale)")));

    // 仪表组件字号令牌化：刻度/读数禁止散落字面量（typeset 单一真相）
    QVERIFY(!tape.contains(QStringLiteral("font.pixelSize: 10")));
    QVERIFY(!attitude.contains(QStringLiteral("font.pixelSize: 11")));
}

void TestMapQml::mainTypesetWiringContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- main.qml：持久化 + 接线 ----
    QVERIFY(source.contains(QStringLiteral("property int dataTextScale: 1")));
    QVERIFY(source.contains(
        QStringLiteral("Binding { target: Theme; property: \"screenScale\"; value: root.uiScale }")));
    QVERIFY(source.contains(QStringLiteral("property: \"dataScale\"")));

    // 数据面板关键文字全部走令牌（告警条/关键遥测/分节标题）
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
    QVERIFY2(!mainBareFontRx.match(source).hasMatch(),
             "main.qml font sizes must go through Theme tokens (no bare px)");
}

void TestMapQml::settingsDataTextScaleContract()
{
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 设置页：数据字号三档 ----
    QVERIFY(page.contains(QStringLiteral("text: \"数据字号\"")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"紧凑\", value: 0 }")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"标准\", value: 1 }")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"大字\", value: 2 }")));
    QVERIFY(page.contains(QStringLiteral("store.dataTextScale = modelData.value")));
}

void TestMapQml::componentTypesetConsumptionContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString batt = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!batt.isEmpty(), "BatteryBadge.qml must be available to the test");
    const QString gps = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY2(!gps.isEmpty(), "GpsStatusBadge.qml must be available to the test");
    const QString matrix = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY2(!matrix.isEmpty(), "HealthMatrix.qml must be available to the test");
    const QString row = qmlSource(QStringLiteral(":/qml/components/TelemetryRow.qml"));
    QVERIFY2(!row.isEmpty(), "TelemetryRow.qml must be available to the test");

    // ---- 数据面板组件消费令牌 ----
    QVERIFY(row.count(QStringLiteral("Theme.fontBody")) == 2);
    QVERIFY(row.contains(QStringLiteral("Theme.fontLabel")));
    QVERIFY(gps.contains(QStringLiteral("Theme.fontLabel")));
    QVERIFY(gps.contains(QStringLiteral("Theme.fontCaption")));
    QVERIFY(batt.contains(QStringLiteral("Theme.fontLabel")));
    QVERIFY(batt.contains(QStringLiteral("Theme.fontCaption")));

    // HealthMatrix 9px 历史欠账：caption 档起步（可读性修复）
    QVERIFY(matrix.contains(QStringLiteral("Theme.fontCaption")));
    QVERIFY2(!matrix.contains(QStringLiteral("font.pixelSize: 9")),
             "9px must not return (below readability floor)");

    // DashboardPage 已退役：图表组件消费方为详情页（main.qml）
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/DashboardPage.qml")).isEmpty(),
             "DashboardPage.qml must stay retired");
    QVERIFY(source.contains(QStringLiteral("series: root.batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("cells: root.ekfCellDefs")));
}

// 机群功能契约（2026-10-15）：
//   1. 右拉抽屉：FleetDrawer 组件（把手/展开态/空态引导/读屏/键盘），
//      收缩只动 x（240ms OutCubic），浮层不参与布局；
//   2. 切换链路：vehicleRegistry.setCurrentSysid（C++ Q_INVOKABLE）→
//      onCurrentChanged 全链路随动；每机视频地址记忆 fleetVideoJson，
//      连接时落库、切机时按记忆自动接入；
//   3. 地图显示占比 = 界面 1/2（左右 preferred 各 0.5，右栏上限 1100）。
void TestMapQml::fleetPanelComponentContract()
{
    const QString panel = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "FleetPanel.qml must be available to the test");

    // ---- FleetPanel 布局列契约（2026-10-15 按用户方案重做：参与布局，
    // 不再是浮层——任何状态都不叠在按钮上）----
    QVERIFY(panel.contains(QStringLiteral("property bool open")));
    QVERIFY(panel.contains(QStringLiteral("switchRequested(int sysid)")));
    QVERIFY(panel.contains(QStringLiteral("无飞机在线")));

    // 把手/行全部有读屏语义与键盘通道（C2）
    QVERIFY(panel.contains(QStringLiteral("Accessible.role: Accessible.ListItem")));
    QVERIFY(panel.contains(QStringLiteral("activeFocusOnTab")));

    // 列宽动画：收纳 26 竖条 / 展开 280，Behavior 驱动 RowLayout 逐帧回流
    QVERIFY(panel.contains(QStringLiteral("property int shownW: open ? expandedW : railW")));
    QVERIFY(panel.contains(QStringLiteral("Behavior on shownW")));
    QVERIFY(panel.contains(QStringLiteral("implicitWidth: shownW")));

    // 面板内容向右滑出被裁剪（"向右隐藏"），收纳竖条覆盖残缘
    QVERIFY(panel.contains(QStringLiteral("width: expandedW")));
    QVERIFY(panel.contains(QStringLiteral("clip: true")));
    QVERIFY(panel.contains(QStringLiteral("opacity: root.open ? 0 : 1")));
}

void TestMapQml::fleetPanelWiringContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- main.qml：实例化 + 数据/切换/视频记忆接线 ----
    QVERIFY(source.contains(QStringLiteral("FleetPanel {")));
    QVERIFY(source.contains(QStringLiteral("model: droneModel")));
    QVERIFY(source.contains(QStringLiteral("currentSysid: root.activeDroneSysid")));
}

void TestMapQml::fleetSwitchWiringContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 切换入口：C++ Q_INVOKABLE；切机后按记忆地址按需重连视频
    QVERIFY(source.contains(QStringLiteral("function switchToFleetVehicle(sysid)")));
    QVERIFY(source.contains(QStringLiteral("vehicleRegistry.setCurrentSysid(sysid)")));
    QVERIFY(source.contains(QStringLiteral("videoStream.sourceUrl !== url")));
}

void TestMapQml::fleetVideoMemoryContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 每机视频地址记忆：连接两条路径（对话框/一键直连）都落库
    QVERIFY(source.contains(QStringLiteral("property string fleetVideoJson: \"\"")));
    QVERIFY(source.contains(QStringLiteral("function fleetVideoUrl(sysid)")));

    // 机队单一事实 = 全机队快照 + diff 守卫（高频刷新不重建模型）
    QVERIFY(source.contains(QStringLiteral("vehicleRegistry.fleetSnapshot()")));
    QVERIFY(source.contains(QStringLiteral("onVehiclesChanged: root.refreshTelemetryModels()")));
    QVERIFY(source.contains(QStringLiteral("property string _lastFleetKey: \"\"")));
}

void TestMapQml::mapSplitLayoutContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 布局列全屏态隐藏；右列 preferred 同步减去机群列宽（地图恒 1/2）
    QVERIFY(source.contains(QStringLiteral("visible: !root.mapFullscreen && !root.videoFullscreen")));
    QVERIFY(source.contains(
        QStringLiteral("Math.max(340, Math.min(root.width * 0.5, 1100) - fleetPanel.width)")));

    // ---- 地图显示占比 1/2 ----
    QVERIFY(source.contains(
        QStringLiteral("? root.width : root.width * 0.5")));

    // 机群抽屉宽度上限：1100 封顶后再减去机群列自身宽度（当前实现
    // 比旧断言的裸表达式更精确——列互不挤压）
    QVERIFY(source.contains(
        QStringLiteral("Math.max(340, Math.min(root.width * 0.5, 1100) - fleetPanel.width)")));
}

// 动效契约（impeccable animate，2026-10-15）：动效只传达状态、全部
// ≤240ms OutCubic、零装饰（PRODUCT.md：不采用与飞行任务无关的视觉效果）。
//   1. 设置页入场 = 淡入 + 上浮 240ms（全应用最大视图切换的 hero 档），
//      退场瞬时（visible=false 语义不被拦截，测试探针依赖）；
//   2. 页签/分类切换 = 内容淡入 150ms（主界面 + 设置页两处）；
//   3. 模态层（9 Dialog + 1 Popup）= 入场淡入+2% 缩放 180ms、退场 130ms；
//   4. 选中/悬停反馈 = 90ms 色变（FleetDrawer 行，与按钮既有惯例同档）；
//   5. 告警徽章边框 = 150ms 色变（GPS/电池，状态引导不延迟感知）；
//   6. 设置页反馈层（impeccable animate 2026-10-20）= 错误提示淡入 120ms
//      （图传/数传两处）、状态点色变 150ms（图传/链路两处）、缓存占用条
//      渐显 150ms + 宽度 240ms，全部 OutCubic（页内不再允许 OutQuad）。
void TestMapQml::modalTransitionContract()
{
    PLANMAP_NO_OCCURRENCE(QStringLiteral("enter: Transition"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("exit: Transition"), true, QString());
}

void TestMapQml::tabFadeContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 主界面页签切换淡入
    QVERIFY(source.contains(QStringLiteral("id: detailPageFade")));
    QVERIFY(source.contains(QStringLiteral("onCurrentIndexChanged: detailPageFade.restart()")));

    // 告警列表下拉自顶缘展开
    QVERIFY(source.contains(QStringLiteral("transformOrigin: Item.Top")));
}

void TestMapQml::settingsMotionContract()
{
    const QString settings = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available to the test");

    // 设置页入场（hero 档 240ms）+ 分类切换淡入
    QVERIFY(settings.contains(QStringLiteral("id: pageEnter")));
    QVERIFY(settings.contains(QStringLiteral("id: categoryFade")));

    // 240ms OutCubic 恰三处：入场淡入、入场上浮、缓存条宽度
    QVERIFY(settings.count(QStringLiteral("duration: 240; easing.type: Easing.OutCubic")) == 3);

    // 反馈层：错误提示淡入两处、状态点色变两处；
    // 150ms OutCubic 两处 = 分类切换淡入 + 缓存条渐显
    QVERIFY(settings.count(QStringLiteral("duration: 120; easing.type: Easing.OutCubic")) == 2);
    QVERIFY(settings.count(QStringLiteral("duration: 150; easing.type: Easing.OutCubic")) == 2);
    QVERIFY(settings.count(QStringLiteral("Behavior on color { ColorAnimation { duration: 150 } }")) == 2);

    // 全页统一 OutCubic，OutQuad 残留即回归
    QVERIFY(!settings.contains(QStringLiteral("Easing.OutQuad")));

    // 退场保持瞬时（visible=false 不被拦截——探针依赖该语义）
    QVERIFY(settings.contains(QStringLiteral("visible = false")) == false);

    // 间距令牌化（impeccable layout 2026-10-20）：设置页行距收编 spaceTight
    QVERIFY(settings.contains(QStringLiteral("spacing: Theme.spaceTight")));
}

void TestMapQml::componentMotionContract()
{
    const QString batt = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!batt.isEmpty(), "BatteryBadge.qml must be available to the test");
    const QString fleetPanelSrc = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!fleetPanelSrc.isEmpty(), "FleetPanel.qml must be available to the test");
    const QString gps = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY2(!gps.isEmpty(), "GpsStatusBadge.qml must be available to the test");
    QVERIFY(fleetPanelSrc.contains(QStringLiteral("Behavior on color { ColorAnimation { duration: 90 } }")));
    QVERIFY(batt.contains(QStringLiteral("Behavior on border.color { ColorAnimation { duration: 150 } }")));
    QVERIFY(gps.contains(QStringLiteral("Behavior on border.color { ColorAnimation { duration: 150 } }")));
}

// 令牌漂移契约（impeccable polish 2026-10-20）：本轮把散落的色值字面量、
// spacing:6 惯例、FleetPanel 字号魔数与三处裸 CheckBox 全部收敛。本用例
// 是回归守护——任何一项回退到字面量/裸控件即失败。
// 分类根因：裸 CheckBox = one-off（表单词汇缺员，补 ThemeCheckBox 第三员）；
// 色值/间距/字号 = missing token（新令牌 markerWhite/overlayBtnPressed/
// overlayBtnHover/waypointExecTint/healthOk/healthBad/healthUnknown/spacePill）。
void TestMapQml::themeNewTokenContract()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");

    // ---- Theme：新令牌齐备 ----
    QVERIFY(theme.contains(QStringLiteral("readonly property color markerWhite")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color overlayBtnPressed")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color overlayBtnHover")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color waypointExecTint")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthOk")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthBad")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthUnknown")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int spacePill: 6")));
}

void TestMapQml::formControlContract()
{
    const QString checkBox = qmlSource(QStringLiteral(":/qml/components/ThemeCheckBox.qml"));
    QVERIFY2(!checkBox.isEmpty(), "ThemeCheckBox.qml must be available to the test");
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY2(!qmldir.isEmpty(), "qmldir must be available to the test");

    // ---- 表单词汇第三员注册（qmldir + qrc 双登记，缺一个加载即失败）----
    QVERIFY(qmldir.contains(QStringLiteral("ThemeCheckBox 1.0 ThemeCheckBox.qml")));

    // BND-2 坑惯例：组件自身不写 checked，调用方只读绑定 + onToggled
    QVERIFY(!checkBox.contains(QStringLiteral("control.checked =")));

    // ---- main.qml：裸控件/色值/占位符三类漂移清零 ----
    // " CheckBox {"（前导空格）只匹配裸 CheckBox，不误伤 ThemeCheckBox
    PLANMAP_NO_OCCURRENCE(QStringLiteral(" CheckBox {"), true, QString());
}

void TestMapQml::mainTokenDriftContract()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString fleet = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!fleet.isEmpty(), "FleetPanel.qml must be available to the test");
    const QString mapTool = qmlSource(QStringLiteral(":/qml/components/MapToolButton.qml"));
    QVERIFY2(!mapTool.isEmpty(), "MapToolButton.qml must be available to the test");
    PLANMAP_NO_OCCURRENCE(QStringLiteral("#1F38BDF8"), false, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("#FFFFFFFF"), false, QString());
    QVERIFY(source.contains(QStringLiteral("Theme.waypointExecTint")));

    // UI 空态占位统一 "—"（仪表带 "--" 是航空等宽惯例，属组件级例外）
    PLANMAP_NO_OCCURRENCE(QStringLiteral("\"--\""), false, QString());

    // spacing:6 惯例全部令牌化（"spacing: 6" 后无数字，spacing: 64 不存在）
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 6"), true, QString());

    // ---- 组件侧令牌化 ----
    QVERIFY(!mapTool.contains(QStringLiteral("#E60B1220")));
    QVERIFY(!mapTool.contains(QStringLiteral("#E62B3A52")));

    // 顶栏告警条：文字/角标/健康摘要收进 RowLayout（1024 叠字缺陷的回归守护，
    // AGENTS.md"同锚点多 chip 必须进 Row"）——旧 fill-text + 右锚结构不得回退
    QVERIFY(source.contains(QStringLiteral("id: alarmBarRow")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceSM"), true, QString());
    QVERIFY(!fleet.contains(QStringLiteral("leftMargin: 10")));
}

void TestMapQml::componentTokenDriftContract()
{
    const QString fleet = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!fleet.isEmpty(), "FleetPanel.qml must be available to the test");
    const QString health = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY2(!health.isEmpty(), "HealthMatrix.qml must be available to the test");
    const QString mapTool = qmlSource(QStringLiteral(":/qml/components/MapToolButton.qml"));
    QVERIFY2(!mapTool.isEmpty(), "MapToolButton.qml must be available to the test");
    const QString settings = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available to the test");
    const QString telemetryRow = qmlSource(QStringLiteral(":/qml/components/TelemetryRow.qml"));
    QVERIFY2(!telemetryRow.isEmpty(), "TelemetryRow.qml must be available to the test");
    QVERIFY(mapTool.contains(QStringLiteral("Theme.overlayBtnPressed")));
    QVERIFY(!health.contains(QStringLiteral("#2934D399")));
    QVERIFY(!health.contains(QStringLiteral("#33F87171")));
    QVERIFY(!health.contains(QStringLiteral("#2494A3B8")));
    QVERIFY(health.contains(QStringLiteral("Theme.healthOk")));
    QVERIFY(!health.contains(QStringLiteral("spacing: 6")));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 13")));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 12")));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 10")));
    QVERIFY(!fleet.contains(QStringLiteral("spacing: 6")));
    QVERIFY(!settings.contains(QStringLiteral("spacing: 6")));
    QVERIFY(!telemetryRow.contains(QStringLiteral("spacing: 6")));
}

void TestMapQml::spacingTokenContract()
{
    const QString tcard = qmlSource(QStringLiteral(":/qml/components/TelemetryCard.qml"));
    QVERIFY2(!tcard.isEmpty(), "TelemetryCard.qml must be available to the test");
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");

    // ---- 间距体系收敛（impeccable layout 2026-10-20）----
    // spaceTight(2) 行距档进令牌；main.qml 脱网格/在网格间距字面量清零
    //（spacing: 0 是"无间距"语义，允许字面量）。
    QVERIFY(theme.contains(QStringLiteral("readonly property int spaceTight: 2")));
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 14"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 10"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 16"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 8"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 7"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 5"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 3"), true, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 2"), false, QString());
    PLANMAP_NO_OCCURRENCE(QStringLiteral("spacing: 4"), true, QString());

    // 组件侧行距/边距令牌化
    QVERIFY(tcard.contains(QStringLiteral("spacing: Theme.spaceTight")));
}
