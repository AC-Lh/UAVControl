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
    // 机群功能契约：右拉抽屉（把手/列表/空态/读屏）+ 每机视频地址记忆
    // + 切换链路（setCurrentSysid → currentChanged 全链路随动）
    // + 地图显示占比 1/2。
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
    // 多机地图契约（2026-10-27）：地图显示全机队（其他机小标记，位置无效
    // 不伪装）+ 单击切机链路（switchToFleetVehicle）+ 多机识别色板
    //（Theme.droneColor 单一真相，三处同源）+ 航线单层纯色（2026-11-11）。
    void fleetMapMarkersContractIsPresent();
    // 航线双线与多机同屏契约（2026-10-31；2026-11-11 单层纯色化）：飞控任务线
    // 快照（上传/下载成功沿 + 清除任务挂起标记 + 切机清空）+ 他机草稿航线
    //（在线机过滤、识别色实线、文件只读）+ 图例接线。
    void missionRoutesContractIsPresent();
    // 坐标基准契约（2026-11-04）：高德瓦片 GCJ-02 ↔ 业务数据 WGS84。
    // 投影边界必须转换（机标/航点/航线/轨迹/取点），否则国内系统性偏移
    // 数百米。含 Coords.js 运行时探针（正向值/逆解回归/境外恒等）。
    void mapCoordDatumContractIsPresent();
    // 链路页"多链路总览"契约（2026-11-11 路线 B 实况）：LinkPanel 只读
    // 总览卡（状态/主徽标/当前机绑定标识/收丢包）+ main.qml 快照接线
    //（linksSnapshot 指纹 diff + 1s 节流，页签可见门控）+ C++ 绑定查询
    //（linkIdForSysid 由 tst_vehicleregistry 覆盖）。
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
    // 电量分档单一真相契约（2026-11-06）：Theme.batteryTierColor 是唯一判据，
    // 徽章/电池卡/电机页/预检全部消费它，禁止再散落 20/50 字面量。
    void batteryTierSingleTruthContractIsPresent();
    // 多机任务分配契约（2026-11-12）：航线页入口 + 多选目标对话框 +
    // uploadMissionFor 串行队列 + fleetMissionUploaded 收口 + 当前机
    // 上传快照门控（不能给 A 机下发却点亮 B 机飞控线）。
    void fleetTaskAssignContractIsPresent();
    // 侦察区域 / 目标点契约（2026-11-12 需求 4 收尾）：地图工具互斥 +
    // WGS84 取点 + 蛇形覆盖航线生成 + 预览画布 + 统一走任务分配队列。
    void reconTargetContractIsPresent();
    // 离线包按当前图源下载契约（2026-11-12 瓦片缓存修复）：图源家族接线
    //（gaode/google/bing；天地图/OSM 已删除）+ URL 工厂两处逐字符一致。
    void offlinePackSourceContractIsPresent();
};
