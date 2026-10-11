pragma Singleton
import QtQuick 2.12

// 全局设计令牌（Design Tokens）。
//
// 为什么值得抽：原先颜色字面量散落在 7 个 QML 文件里（"#8fa0ae" 出现 20+ 次），
// 想整体调一次风格要逐文件找色值，迟早出现"同一层级两种灰"。
// 收敛到一个单例后，配色、圆角只有一处真相。
//
// 色板参考（现代化改版的三个来源）：
//  · Tailwind slate 灰阶 —— 中性偏冷的暗底层次（bgDeep→surface→surfaceRaised），
//    替换原先偏紫的 #2d2d44 系；
//  · Material Design 3 dark —— 语义色（success/warning/danger）与
//    "强调底色配深色文字"的按钮模式（accent 底上白字对比只有 2.1，深字 9.1）；
//  · QGC / Auterion Mission Control —— 暗色 GCS 惯例：仪表环亮灰、
//    地图角标用半透明玻璃底、状态色只做辅助编码。
//
// 对比度备忘（WCAG，对 surface #1F2937 计算）：
//   textPrimary 13.3 / textSecondary 5.7 / success 7.6 / danger 5.3 / accent 6.9
// 注意：textSecondary 是次要文字的下限，不要再引入更暗的灰做正文/读数。
QtObject {
    // ---- 背景层级（由深到浅）----
    readonly property color bgDeep: "#111827"         // 窗口/最深底
    readonly property color surface: "#1F2937"        // 卡片/面板
    readonly property color surfaceRaised: "#2B3A52"  // 悬浮块/选中药丸/嵌套卡
    readonly property color selection: "#1E3A5F"      // 列表选中行/可飞行边框
    readonly property color overlay: "#CC111827"      // 地图角标玻璃底

    // ---- 边框 ----
    readonly property color border: "#374151"
    readonly property color borderStrong: "#475569"

    // ---- 文字 ----
    readonly property color textPrimary: "#F1F5F9"    // 数值/正文
    readonly property color textSoft: "#CBD5E1"       // 次亮（传感器未知态等）
    readonly property color textSecondary: "#94A3B8"  // 标签/单位/说明

    // ---- 语义色 ----
    readonly property color accent: "#38BDF8"         // 选中态/交互强调
    readonly property color accentBright: "#7DD3FC"   // 按压反馈
    readonly property color accentDeep: "#0369A1"     // 主操作按钮底（配白字）
    readonly property color success: "#34D399"
    readonly property color warning: "#FBBF24"
    readonly property color danger: "#F87171"
    readonly property color info: "#22D3EE"           // 航线/RTK 标记

    // ---- 仪表 ----
    // 仪表外圈：与 bgDeep/surface 的对比约 5.7，比旧 #909090（4.19）更清楚。
    readonly property color gaugeRing: "#94A3B8"

    // ---- 航空 HUD 军标色板（姿态仪/罗盘专用，Canvas 内绘制）----
    // hudPrimary 青绿主色：刻度/地平线/航向窗，对玻璃暗底对比约 10:1；
    // hudGold 金色：W 形机身参考符号（固定中心，最不能丢的元素）；
    // hudWarning 橙：±30° 俯仰限位、横滚 >60° 超限告警（与项目黄/红语义区分）；
    // hudMinor 暗青：次级刻度（辅助图形，对暗底约 3.4:1）；
    // hudSky/hudGround：姿态球天地，分离约 3.4:1（接近旧版 3.62 的结论）。
    readonly property color hudPrimary: "#00E5FF"
    readonly property color hudGold:    "#FFD166"
    readonly property color hudWarning: "#FFA24D"
    readonly property color hudMinor:   "#4E93A8"
    readonly property color hudSky:     "#22689F"
    readonly property color hudGround:  "#402415"

    // ---- 圆角 ----
    readonly property int radiusCard: 10              // 面板/卡片/对话框
    readonly property int radiusControl: 8            // 按钮/输入框/工具按钮
    readonly property int radiusChip: 11              // 药丸徽章（高 22 的一半取整）

    // ---- 间距体系（4pt 网格；布局优化的单一真相，禁止散落字面量）----
    // XS=微调（图标与文字间）/ SM=角标与紧凑行 / MD=模块内行距与标准边距
    // LG=区块间与对话框内边距
    readonly property int spaceXS: 4
    readonly property int spaceSM: 8
    readonly property int spaceMD: 12
    readonly property int spaceLG: 16
}
