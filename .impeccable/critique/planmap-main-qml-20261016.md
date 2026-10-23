# PlanMap 布局 Critique 快照

- 目标: PlanMap/qml/main.qml + components/（顶栏系统按钮迁移、右栏标题行解散、窗口分辨率档之后）
- 日期: 2026-10-16
- 总分: 31/40（Nielsen 10 项：4/3/4/3/3/2/3/3/4/2）
- 认知负荷: 3/8 中危
- 反模式扫描: 7 规则命中 26 项，其中疑似误报 9 项（告警条色条、航点行色条、链路红字、地图白环等已裁决豁免/体系缺口）

## 优先问题
1. [P1] ActionButton 无 disabled 视觉分支（ActionButton.qml:49-62）——禁用的解锁/返航/降落仍满饱和，双源一致确认
2. [P1] 热区矛盾：设置页承诺 44px，飞行按钮 32px / 全屏安全条 28px / 重试 24px
3. [P2] 59 处 font.pixelSize 走 Math.round(N*uiScale) 绕过 Theme 字号 token，不吃 dataScale——大字档设置对航点表/控制页/曲线页文字无效
4. [P2] 地图工具列 6 个 Unicode glyph 按钮（⌖◉⇄⊟⊞）可识别性差，建议按 TopBarIconButton 惯例 Canvas 重绘
5. [P2] 视觉词汇收编：视频区自绘按钮（第五种按钮）+ 13 处透明衍生色未注册 Theme（HealthMatrix/MapToolButton/BarChart/TelemetryChart）

## 豁免裁决
- main.qml:1521 告警条 4px 色条：文档化豁免（对比度论证完整）
- main.qml:2676 航点行 3px 竖条：色盲冗余编码，建议统一 4px 词汇
- main.qml:1315 链路红字：行动号召语义，非违规
- 地图标记白环 4 处：压影像惯例，建议 Theme 增加 overlayWhite token 收编
