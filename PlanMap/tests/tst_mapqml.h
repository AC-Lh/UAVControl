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
    // G1/G4/G5 可用性契约（2026-12-03）：主界面图传预设快切（纯动作）+
    // 顶栏视觉状态 chip（点击聚焦控制区）+ 图传画面质量角标常显。
    void videoQuickSwitchContractIsPresent();
    // P2 双主题：Theme 单例运行时验证（实例化 + 切换 + 插值）。
    // 文本契约测试抓不住运行时错误（Behavior on QtObject、Qt.color()
    // 解析、mix() 绑定求值），这里用最小探针真加载一次。
    void themeSingletonLoadsAndSwitches();
    // P4 系统设置页：QGC 风格设置中心的接线契约
    //（入口/分类/持久化共用 store/即时生效链路/跨文件信号）。
    void settingsPageContractIsPresent();
    // 设置页去 AI 模板感五步走契约：选中态对比度/表单控件类型/骨架/文案/分类去重
    void settingsVisualDeAiContractIsPresent();
    // P4 系统设置页：stub 依赖真实例化（打开/缓存读取/主题应用/信号）。
    // 文本契约验证不了绑定求值与函数体（stub 注入、跨对象调用、
    // Theme 联动），这里用最小探针真加载一次。
    void settingsPageLoadsAndApplies();
    // ARCH-02：新组件运行时探针（属性/信号/方法真实存在，替代纯文本断言）
    void newComponentsRuntimeProbe();
    // CQ-2：告警行构建逻辑真实例化（AlarmModel.js 的顺序/级别/边界）
    void alarmModelRuntimeProbe();
    // UX-ER-04：参数写入软校验 + 批量回执（类型域/名称规则/回执状态）
    void paramRangeReceiptContractIsPresent();
    // UX-MI-04 + UX-EM-04：关键读数变化闪 + 可配声音提示（默认仅致命）
    void alarmFeedbackContractIsPresent();
    // P1 评审修复契约：安全信息呈现。全屏安全条 / 致命告警分级脉冲知悉 /
    // Canvas 仪表与图表读屏语义——三类 P1 的回归守护。
    void p1SafetyPresentationContractIsPresent();
    // 引导操作契约（2026-11-28）：地图指点飞行 / ROI 选点 / 控制栏引导组 /
    // 虚拟摇杆——全部经 requestControl 门禁或控制确认勾选，且位置目标
    // 不走 DO_REPOSITION（ArduPilot 长命令形态会被拒）。
    void guidedOpsContractIsPresent();
    // 遥控器接入契约（2026-11-30）：手柄/RC 发射机与虚拟摇杆共用同一个
    // 10Hz MANUAL_CONTROL 发送器与同一条门禁；遥控器接管时摇杆盘只做回显；
    // 轴映射可配并持久化；返航入槽改走标准 RTL（阶段 RETURN_RTL）。
    void rcInputContractIsPresent();
    // 操作入口收敛契约（2026-11-30）：RTL/LAND 每个动作在控制栏只留一个
    // 主入口（应急组）+ 全屏安全条一个可达入口；常用模式快钮不再重复 RTL；
    // 视觉演示路径改名「视觉自检」，正式入槽入口唯一 =「返航入槽」。
    void controlEntryPointContractIsPresent();
    // P2 评审修复契约：曲线页工具行拆行 + 三图纵滚最小高 + 控制确认语义色
    // + 解锁置灰原因提示——第二轮评审修复的回归守护。
    void p2UxPolishContractIsPresent();
    // P-typeset 排版令牌契约：Theme 语义字号五档 + 双输入缩放接线 +
    // 数据字号设置档 + 数据面板组件全面消费令牌——字号体系不回退到魔数。
    void typesetTokenContractIsPresent();
    // 机群内容退役契约（2026-11-12 恒单机化）：机群 UI 防复活（组件/模型/
    // 轮询/呼号零命中）+ 保留项守护（每机视频记忆 / 地图占比 / 快捷键分类）
    void fleetDrawerContractIsPresent();
    // 动效契约（impeccable animate，product 语域）：动效只传达状态
    // （层切换淡入 / 模态开合 / 选中反馈 / 告警色变），全部 ≤240ms
    // OutCubic，无装饰动画（PRODUCT.md 反参照）。
    void motionContractIsPresent();
    // 令牌漂移契约（impeccable polish 2026-10-20）：色值/间距/字号字面量
    // 与裸表单控件清零回归守护——机标白环、执行航点底、地图按钮暗玻璃、
    // 健康矩阵三档底全部走 Theme 令牌；spacing:6 惯例收进 spacePill；
    // 表单词汇 ThemeField/ThemeComboBox/ThemeCheckBox 三员齐备，UI 空态占位统一 "—"。
    void tokenDriftContractIsPresent();
    // 动力页签契约（2026-10-22 参考件 DroneMotorPanel 移植）：页签接线 +
    // MotorPanel 数据绑定（真实状态优先：分字段 valid，缺失显示 "—"）
    // + revision 显式刷新模式（QVariantList 不建绑定依赖）。
    void motorPanelContractIsPresent();
    // 链路页签契约（2026-10-22 参考件 DroneLink 移植）：页签接线 +
    // LinkPanel 数据绑定（RADIO_STATUS 组）+ 不伪装 dBm/延迟/带宽 +
    // 罗盘融合 PFD 行（航向与姿态同一视线，窄栏 560 断点）。
    void linkPanelContractIsPresent();
    // 电池图形组件契约（2026-10-22 参考件 DroneBattery 移植）：详情动力卡
    // 节首图形化电量——分档阈值与 BatteryBadge/低电告警同源（50/20）、
    // 合规改造守护（Window 演示件/模拟驱动/游离色不回流）、valid 遮罩
    // 不伪装读数、读屏语义、main.qml 节首实例接线。
    void droneBatteryContractIsPresent();
    // 机体振动契约（2026-10-23 L3：VIBRATION 消费）：曲线第四图实例与
    // 采样字段（无效存 null 断线）、图选择行第四钮、详情行接线、
    // CSV 导出列、配置弹窗分组——数据链路不静默丢失。
    void vibrationTelemetryContractIsPresent();
    // 机标与识别色契约（2026-11-12 恒单机化收缩）：当前机识别色 +
    // 单层纯色航线 + Theme 识别色板单一真相 + 他机标记层防复活。
    void fleetMapMarkersContractIsPresent();
    // 航线双线契约（2026-10-31；2026-11-11 单层纯色化；2026-11-12 恒单机
    // 化收缩）：飞控任务线快照沿 + 本地草稿线 + 他机层防复活 + 图例。
    void missionRoutesContractIsPresent();
    // 坐标基准契约（2026-11-04）：高德瓦片 GCJ-02 ↔ 业务数据 WGS84。
    // 投影边界必须转换（机标/航点/航线/轨迹/取点），否则国内系统性偏移
    // 数百米。含 Coords.js 运行时探针（正向值/逆解回归/境外恒等）。
    void mapCoordDatumContractIsPresent();
    // 链路页契约（2026-11-12 恒单机化收缩）：单链路状态行 + 两张信号环卡
    // +"监听中"文案锚；多链路总览卡/快照接线防复活。
    void linkOverviewContractIsPresent();
    // P0 操作增强契约（2026-11-04）：起飞前检查卡 / Esc 逐层退出 /
    // 上传后切 AUTO 引导 / 传输失败重试 / 全屏安全条 RTL·LAND 快钮。
    void p0OperationsContractIsPresent();
    // P1 操作增强契约（2026-11-04）：航点撤销重做 / 中点插入 / 选中居中 /
    // 下载差异预览 / 机群复制航线 / QGC .plan 互操作 / F·S·Ctrl+S 快捷键 /
    // 控制页模式快钮。
    void p1OperationsContractIsPresent();
    // QGC 式地图模式契约（2026-11-05）：多底图源（mapSource + 基准分支
    // tileIsGcj 入口 + URL 工厂）/ 地图旋转（mapRotation + 旋转容器 +
    // 标记层内嵌旋转）/ 手势（PinchArea 捏合 + 双击缩放 + 单击延时派发）/
    // 测距工具 + 比例尺 / 工具按钮 checkable 三态。
    void mapModesContractIsPresent();
    // 设置页 P0 完善契约（2026-11-06）：飞控参数备份/恢复（导出·恢复·仅显示
    // 已修改）+ 录像容量预算/目录/清理 + 呼号离线可编辑（合并列表）。
    void settingsBackupAndStorageContractIsPresent();
    // 着陆监控契约（2026-11-06）：低空读数卡 + 硬着陆致命告警 + 接地收尾摘要
    // + 中止降落快钮 + 全屏安全条读数。
    void landingMonitorContractIsPresent();
    // 控制区信息/操作分区 + 飞控报错汉化（2026-11-27 用户决策）：
    // 信息卡只读 / 操作卡只放按钮（宽窗左右、窄窗操作在上）；STATUSTEXT
    // 经 scripts/StatustextCn.js 单一词典汉化，未命中保留英文原文。
    void controlZoneSplitContractIsPresent();
    // 顶栏安全检测徽章 + 告警胶囊（2026-11-27 用户决策）：起飞前检查以
    // 图标+计数常驻顶栏（点击弹完整清单），告警只在异常时出现。
    void topBarSafetyBadgeContractIsPresent();
    // 消息中心（2026-11-27 用户需求）：顶栏图标 + 未读角标 + 下拉面板，
    // 告警/飞控消息/操作结果同源；原告警时间线并入统一事件流。
    void messageCenterContractIsPresent();
    // 去 AI 味视觉契约（2026-11-27 用户决策）：圆角三档收敛（6/4/4，去药丸）、
    // chrome 微渐变删除改平色、全库零渐变。
    void deAiChromeContractIsPresent();
    // 电量分档单一真相契约（2026-11-06）：Theme.batteryTierColor 是唯一判据，
    // 徽章/电池卡/电机页/预检全部消费它，禁止再散落 20/50 字面量。
    void batteryTierSingleTruthContractIsPresent();
    // 单机模式契约（2026-11-12 feature/single-uav）：appSettings 开关
    // 默认开启 + 机群列/他机机标/他机轨迹航线/他机任务轮询/图例/机群
    // 设置分类全部门控 + 设置页开关写回；多机分支（feature/dev）不受影响。
    void singleUavModeContractIsPresent();
    // ThemeComboBox 弹层高度契约（2026-12-28）：高度必须由 count 显式推导，
    // 禁止由 ListView.contentHeight 反推导致单行自锁（目标模式只露出 1 项）。
    void themeComboBoxPopupHeightContract();
};
