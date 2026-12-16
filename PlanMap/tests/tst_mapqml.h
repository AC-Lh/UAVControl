#pragma once

#include <QObject>

class TestMapQml : public QObject
{
    Q_OBJECT

private slots:
    void vehicleMarkerContractIsPresent();
    void flightControlUiContractIsPresent();
    void confirmedModeIsDistinctFromRequestedMode();
    void telemetryDataBindingsContractIsPresent();
    void instrumentValidityContractIsPresent();
    void detailPaneLayoutContractIsPresent();
    void visualizationShortTermContractsPresent();
    void visualizationMidTermContractsPresent();
    // 可视化完善批：看板页（占比/对比/状态聚合）+ 交互自定义 + 降采样
    void visualizationDashboardContractsPresent();
    // 重复性设计 P1 整改守护：色值/格式化收敛后禁止回退到字面量
    void duplicateDesignGuardsContract();
    // M5 图传：RTSP 链路 QML 接线契约（绑定/按钮/对话框/空态提示）
    void videoStreamContractIsPresent();
    // 视频悬浮契约（2026-10-16）：右栏停靠 ⇄ 地图悬浮 ⇄ 拖回停靠——
    // 单实例换父（videoHost/leftPanel/contentItem 三挂载点）、阈值起拖、
    // 松手命中判定、回停靠动画、互换/全屏归位守卫、投放区高亮。
    void videoFloatContractIsPresent();
    // P2 双主题：Theme 单例运行时验证（实例化 + 切换 + 插值）。
    // 文本契约测试抓不住运行时错误（Behavior on QtObject、Qt.color()
    // 解析、mix() 绑定求值），这里用最小探针真加载一次。
    void themeSingletonLoadsAndSwitches();
    // P4 系统设置页：QGC 风格设置中心的接线契约
    //（入口/分类/持久化共用 store/即时生效链路/跨文件信号）。
    void settingsPageContractIsPresent();
    // P4 系统设置页：stub 依赖真实例化（打开/缓存读取/主题应用/信号）。
    // 文本契约验证不了绑定求值与函数体（stub 注入、跨对象调用、
    // Theme 联动），这里用最小探针真加载一次。
    void settingsPageLoadsAndApplies();
    // P1 评审修复契约：安全信息呈现。全屏安全条 / 致命告警分级脉冲知悉 /
    // Canvas 仪表与图表读屏语义——三类 P1 的回归守护。
    void p1SafetyPresentationContractIsPresent();
    // P2 评审修复契约：曲线页工具行拆行 + 三图纵滚最小高 + 控制确认语义色
    // + 解锁置灰原因提示——第二轮评审修复的回归守护。
    void p2UxPolishContractIsPresent();
    // P-typeset 排版令牌契约：Theme 语义字号五档 + 双输入缩放接线 +
    // 数据字号设置档 + 数据面板组件全面消费令牌——字号体系不回退到魔数。
    void typesetTokenContractIsPresent();
    // 单机形态契约：多机 UI/状态/持久化（机群面板、机队模型、切机入口、
    // 每机视频记忆、按机任务目录）不得回潮；当前飞机走单一 currentVehicle，
    // 航线任务在 missions/ 单目录。
    void singleVehicleContractIsPresent();
    // 航线下载门禁（2026-12-16）：下载走只读路径不受 SITL 开关限制，
    // 上传按钮消费 blockReason 显示置灰原因；清除/设当前航点仍走上传门禁。
    void missionDownloadGateContractIsPresent();
    // 全局 Delete/Backspace 守卫：无输入焦点、无弹层才允许删航点。
    void deleteShortcutGuardContractIsPresent();
    // 动效契约（impeccable animate，product 语域）：动效只传达状态
    // （层切换淡入 / 模态开合 / 选中反馈 / 告警色变），全部 ≤240ms
    // OutCubic，无装饰动画（PRODUCT.md 反参照）。
    void motionContractIsPresent();
    // 令牌漂移契约（impeccable polish 2026-10-20）：色值/间距/字号字面量
    // 与裸表单控件清零回归守护——机标白环、执行航点底、地图按钮暗玻璃、
    // 健康矩阵三档底全部走 Theme 令牌；spacing:6 惯例收进 spacePill；
    // 表单词汇 ThemeField/ThemeComboBox/ThemeCheckBox 三员齐备，UI 空态占位统一 "—"。
    void tokenDriftContractIsPresent();
};
