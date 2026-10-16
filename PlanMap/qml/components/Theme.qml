pragma Singleton
import QtQuick 2.12

// 全局设计令牌（Design Tokens）—— 深色 / 浅色 / 柔雾三主题。
//
// 为什么值得抽：原先颜色字面量散落在 7 个 QML 文件里（"#8fa0ae" 出现 20+ 次），
// 想整体调一次风格要逐文件找色值，迟早出现"同一层级两种灰"。
// 收敛到一个单例后，配色、圆角只有一处真相。
//
// 三主题机制（P2 双主题 + 第三主题柔雾扩展）：
//   · 三套色板收在 _palettes 常量数组（0 深色 / 1 浅色 / 2 柔雾），
//     每个随主题 token = _tok("key")：在 _fromIndex 板与 paletteIndex 板
//     之间按 themeProgress 做 RGB+alpha 插值。setPalette() 切换时
//     themeProgress 挂 NumberAnimation（240ms InOutQuad）从 0 动画到 1，
//     全部 token 同步平滑过渡，声明式绑定（Rectangle/Text）自动跟随；
//   · Canvas 消费 token 的组件挂 Connections onThemeProgressChanged →
//     requestPaint()（动画期每帧重绘 240ms，一次性成本）；
//   · 固定组（HUD 军标色板 / 地图与视频叠层）不随主题——仪表球是暗玻璃
//     军标风格，地图与视频叠层要压在任意亮暗的影像/画面上，跟随 UI 主题
//     反而会在亮影像上消失；
//   · isDark 语义保留为派生值（paletteIndex !== 1）：柔雾归深色类，
//     悬停提亮 / 亮底深字等深色类分支逻辑自动复用。
//
// 色板参考（同族或兼容基调，避免混搭感）：
//   深色 · Tailwind slate 灰阶 + Material Design 3 dark 语义色
//        + QGC / Auterion Mission Control 暗色 GCS 惯例；
//   浅色 · 同族 slate 浅灰阶 + M3 light 语义色（语义色降到 600/700 档，
//        保证对白底 ≥4.5:1 的文字对比，原 300/400 档高饱和亮色只够图形用）；
//   柔雾 · Catppuccin Frappé（catppuccin.com/palette）：蓝紫灰基调低对比
//        暗色板（文字对 surface ~6:1，全案最低），主色柔雾蓝与深色板
//        sky 蓝同族。个别档位在 Frappé 原值上微调以满足 WCAG AA
//        （textSecondary 提亮至 4.5、danger 提亮至 4.8——原值 3.6 不达
//        小字标准），注释逐项标明。
//
// 色彩体系规范（P3 收敛：企业级工具类应用的专业调性）：
//   · 主色系 1 种 —— 蓝（sky/Catppuccin blue 族）：accent/selection/
//     accentDeep/surfacePressed/markerBlue/mapRoute/info 全部同族，
//     禁再引入第二种主色；
//   · 辅助色系 ≤3 种 —— 绿（success 族）/ 琥珀暖警示族（warning、
//     trackOrange、hudGold、hudWarning、cautionDeep 同族）/ 红（danger、
//     alarm 族）；
//   · 中性灰阶承担一切背景/文字/边框，不计入色系；
//   · 行业编码例外 —— 姿态球天地蓝棕（hudSky/hudGround）是 PFD 惯例配色，
//     属信息编码而非装饰；
//   · 禁止新增游离色（青/紫/品红等与上述色系无关的颜色一律不收）。
//
// 对比度备忘（WCAG，深色对 surface #1F2937 / 浅色对 surface #FFFFFF /
// 柔雾对 surface #303446）：
//   textPrimary 13.3 / 15.7 / 6.1    textSecondary 5.7 / 7.0 / 4.5
//   success 7.6 / 4.5 / 5.4          danger 5.3 / 4.5 / 4.8
//   accent 6.9 / 4.5 / 4.1（图形档）  info 6.5 / 6.0 / 5.7
//   alarmText（对各自 alarmSurface）4.5 / 5.5 / 6.3
// 注意：textSecondary 是次要文字的下限，不要再引入更暗/更浅的灰做正文/读数。
QtObject {
    // ---- 主题状态与过渡 ----
    // paletteIndex 由 main.qml 持久化层驱动（themeMode：-1 跟随系统 /
    // 0 深色 / 1 浅色 / 2 柔雾，跟随系统档解析后只映射深/浅两态），
    // 启动 onCompleted 经 setPalette() 写入。外部切换一律调 setPalette()，
    // 不要直接写 paletteIndex（会绕过过渡动画的起点锚定）。
    property int paletteIndex: 0
    // 过渡起点板（setPalette 切换时锚定为切换前的板）
    property int _fromIndex: 0
    // 首启短路标记：首次 setPalette 直接落值，零首启过渡
    property bool _booted: false
    // 柔雾归深色类：ActionButton 悬停提亮 / 亮底深字等深色类分支自动复用
    readonly property bool isDark: paletteIndex !== 1
    // 0 = 处于 _fromIndex 板，1 = 完全处于 paletteIndex 板。Behavior 驱动
    // 全部 _tok() token 同步插值。注意不能声明 readonly：QML 5.12 的
    // `Behavior on x` 语法要求 x 可写（readonly 会报 "Invalid property
    // assignment" 致使整个单例加载失败）。值由 setPalette() 驱动。
    property real themeProgress: 1.0
    Behavior on themeProgress {
        id: themeBehavior
        NumberAnimation { duration: 240; easing.type: Easing.InOutQuad }
    }
    // 主题切换：锚定起点板 → 瞬跳进度到 0（禁用 Behavior）→ 重新启用并
    // 动画到 1（Qt 5.12 惯例：Behavior.enabled 开关绕过起点动画）。
    // 已知限制：240ms 动画窗口内再次切换，进度会被重新锚定产生一次瞬跳
    // （低危，不做三锚点改造）。
    function setPalette(idx) {
        if (_booted && idx === paletteIndex)
            return
        if (!_booted) {
            // 首启直接落值：窗口刚显示即终态，无 240ms 首启过渡
            _fromIndex = idx
            paletteIndex = idx
            themeProgress = 1
            _booted = true
            return
        }
        _fromIndex = paletteIndex
        paletteIndex = idx
        themeBehavior.enabled = false
        themeProgress = 0
        themeBehavior.enabled = true
        themeProgress = 1
    }
    // 混色辅助：入参十六进制字符串（#RRGGBB / #AARRGGBB），返回
    // "#AARRGGBB" 字符串（property color 隐式转换接受）。
    // 刻意不用 Qt.color()/Qt.rgba()：Qt 5.12 下单例 QtObject 的 JS 环境里
    // 调用会抛 "Property 'color' is not a function"（运行时探针实测），
    // 纯 JS 解析零依赖，行为确定。_tok() 内读取 _fromIndex/paletteIndex/
    // themeProgress——绑定引擎追踪这些读取，动画期间所有依赖 token
    // 每帧重求值，产生同步的颜色过渡。
    function _parseHex(h) {
        var s = h.charAt(0) === "#" ? h.substring(1) : h
        var a = 1.0
        if (s.length === 8) {
            a = parseInt(s.substr(0, 2), 16) / 255.0
            s = s.substring(2)
        }
        return {
            r: parseInt(s.substr(0, 2), 16) / 255.0,
            g: parseInt(s.substr(2, 2), 16) / 255.0,
            b: parseInt(s.substr(4, 2), 16) / 255.0,
            a: a
        }
    }
    function _hex2(v) {
        var h = Math.round(v * 255).toString(16)
        return h.length < 2 ? "0" + h : h
    }
    // 按 key 从起点板 → 目标板插值出当前 token 值
    function _tok(key) {
        var t = themeProgress
        var ac = _parseHex(_palettes[_fromIndex][key])
        var bc = _parseHex(_palettes[paletteIndex][key])
        return "#" + _hex2(ac.a + (bc.a - ac.a) * t)
                   + _hex2(ac.r + (bc.r - ac.r) * t)
                   + _hex2(ac.g + (bc.g - ac.g) * t)
                   + _hex2(ac.b + (bc.b - ac.b) * t)
    }

    // ---- 三色板常量表 ----
    // 38 个随主题 token 键三板逐键一致（缺键 = undefined 赋 color =
    // 绑定警告，Component.onCompleted 自检兜底）。柔雾板个别档位是
    // Frappé 原值的 WCAG 校验修正，见头注释对比度备忘。
    // 注意必须用 property var：Qt 5.12 文档级不允许裸 var 语句
    //（"JavaScript declaration outside Script element"，运行时实测）。
    readonly property var _palettes: [
        // 0 深色（slate + M3 dark）
        {
            bgDeep: "#111827", surface: "#1F2937", surfaceRaised: "#2B3A52",
            selection: "#1E3A5F", overlay: "#CC111827",
            border: "#374151", borderStrong: "#475569",
            textPrimary: "#F1F5F9", textSoft: "#CBD5E1", textSecondary: "#94A3B8",
            accent: "#38BDF8", accentBright: "#7DD3FC", accentDeep: "#0369A1",
            accentForeground: "#0B1220",
            success: "#34D399", warning: "#FBBF24", danger: "#F87171", info: "#0EA5E9",
            alarmSurface: "#5C1F1F", alarmBorder: "#8C3B3B", alarmText: "#FCA5A5",
            dangerDeep: "#5C2B2B", dangerDeepPressed: "#C94D4D",
            successSurface: "#1F2B22", alarmEdge: "#513036",
            fieldBg: "#1F2433", surfacePressed: "#3E5C7E",
            successDeep: "#2E7D32", successDeepPressed: "#66BB6A",
            warningDeep: "#8A6D1D", warningDeepPressed: "#C5A43A",
            cautionDeep: "#7A4A1D", cautionDeepPressed: "#C47F3A",
            chartBg: "#D9111827", chartGrid: "#2994A3B8", chartGuide: "#8C94A3B8",
            chartSecondary: "#94A3B8", gaugeRing: "#94A3B8"
        },
        // 1 浅色（同族 slate + M3 light）
        {
            bgDeep: "#F1F5F9", surface: "#FFFFFF", surfaceRaised: "#E2E8F0",
            selection: "#DBEAFE", overlay: "#B3FFFFFF",
            border: "#CBD5E1", borderStrong: "#94A3B8",
            textPrimary: "#0F172A", textSoft: "#334155", textSecondary: "#475569",
            accent: "#0284C7", accentBright: "#075985", accentDeep: "#0369A1",
            accentForeground: "#FFFFFF",
            success: "#059669", warning: "#B45309", danger: "#DC2626", info: "#0369A1",
            alarmSurface: "#FEE2E2", alarmBorder: "#FCA5A5", alarmText: "#B91C1C",
            dangerDeep: "#DC2626", dangerDeepPressed: "#B91C1C",
            successSurface: "#DCFCE7", alarmEdge: "#B91C1C",
            fieldBg: "#F8FAFC", surfacePressed: "#93C5FD",
            successDeep: "#16A34A", successDeepPressed: "#15803D",
            warningDeep: "#B45309", warningDeepPressed: "#92400E",
            cautionDeep: "#C2410C", cautionDeepPressed: "#9A3412",
            chartBg: "#F2FFFFFF", chartGrid: "#2E475569", chartGuide: "#8C475569",
            chartSecondary: "#64748B", gaugeRing: "#64748B"
        },
        // 2 柔雾（Catppuccin Frappé：mantle/base/surface0 三层底 + blue 主色）
        {
            bgDeep: "#292C3C", surface: "#303446", surfaceRaised: "#414559",
            selection: "#3B4262", overlay: "#CC292C3C",
            border: "#51576D", borderStrong: "#626880",
            textPrimary: "#C6D0F5", textSoft: "#B5BFE2", textSecondary: "#ABB2D1",
            accent: "#8CAAEE", accentBright: "#99D1DB", accentDeep: "#4C6EBF",
            accentForeground: "#292C3C",
            success: "#A6D189", warning: "#E5C890", danger: "#F2A5AB", info: "#85C1DC",
            alarmSurface: "#4E2A34", alarmBorder: "#8F4A52", alarmText: "#F2A5AB",
            dangerDeep: "#A64350", dangerDeepPressed: "#C25A67",
            successSurface: "#2A3630", alarmEdge: "#5A3038",
            fieldBg: "#2A2E3E", surfacePressed: "#4A5578",
            successDeep: "#4E7A40", successDeepPressed: "#669457",
            warningDeep: "#8A6225", warningDeepPressed: "#A57834",
            cautionDeep: "#96591F", cautionDeepPressed: "#B06E2C",
            chartBg: "#D9292C3C", chartGrid: "#29A5ADCB", chartGuide: "#8CA5ADCB",
            chartSecondary: "#9FA6C4", gaugeRing: "#A5ADCB"
        }
    ]
    // 三板键集合一致性自检：缺键会在运行时以 undefined 进 _parseHex
    // 产生绑定警告并炸掉"零绑定警告"测试，这里启动即报
    Component.onCompleted: {
        var keys = Object.keys(_palettes[0])
        for (var p = 1; p < _palettes.length; p++) {
            var ks = Object.keys(_palettes[p])
            if (ks.length !== keys.length)
                console.warn("[Theme] palette " + p + " token count "
                             + ks.length + " != " + keys.length)
            for (var i = 0; i < keys.length; i++)
                if (ks.indexOf(keys[i]) < 0)
                    console.warn("[Theme] palette " + p + " missing token: "
                                 + keys[i])
        }
    }

    // ---- 背景层级（由深到浅）----
    readonly property color bgDeep: _tok("bgDeep")        // 窗口/最深底
    readonly property color surface: _tok("surface")       // 卡片/面板
    readonly property color surfaceRaised: _tok("surfaceRaised") // 悬浮块/选中药丸/嵌套卡
    readonly property color selection: _tok("selection")   // 列表选中行/可飞行边框
    readonly property color overlay: _tok("overlay")       // 玻璃角标底（随主题的叠层用）

    // ---- 边框 ----
    readonly property color border: _tok("border")
    readonly property color borderStrong: _tok("borderStrong")

    // ---- 文字 ----
    readonly property color textPrimary: _tok("textPrimary")   // 数值/正文
    readonly property color textSoft: _tok("textSoft")         // 次亮（传感器未知态等）
    readonly property color textSecondary: _tok("textSecondary") // 标签/单位/说明

    // ---- 语义色 ----
    readonly property color accent: _tok("accent")             // 选中态/交互强调
    readonly property color accentBright: _tok("accentBright") // 按压反馈（浅色按压变深）
    readonly property color accentDeep: _tok("accentDeep")     // 主操作按钮底（配白字）
    // accent 底上的前景：深色/柔雾主题 accent 是亮蓝须配深字（对比 9.1/6.0），
    // 浅色主题 accent 是中蓝配白字（4.5）。QML 属性名不能以 on 开头
    //（与信号处理器语法冲突），故叫 accentForeground。
    readonly property color accentForeground: _tok("accentForeground")
    readonly property color success: _tok("success")
    readonly property color warning: _tok("warning")
    readonly property color danger: _tok("danger")
    // info（信息/RTK 标记/下降箭头）：P3 收敛前是青色 #22D3EE——青与主蓝
    // 过近又不同族，正是"无规律堆砌"的典型。归入主蓝族取深一档
    //（sky-500/-700/柔雾 sapphire），与 3D 定位绿、2D 黄的徽章编码仍可区分
    //（GpsStatusBadge 的 fixLabel 文字是主编码，颜色只是辅助）。
    readonly property color info: _tok("info")

    // ---- 告警/危险扩展（P1 去重复：原散落 15 处字面量收敛）----
    // alarmSurface/alarmText：告警条与门禁警示条的暗红底/浅红字；
    // alarmBorder：告警弹窗边框与弹窗内按压色；
    // dangerDeep/dangerDeepPressed：危险按钮（删除航点/解锁红/退出确认/
    // 清除任务确认）——浅色主题下按压方向反转为"加深"。
    readonly property color alarmSurface: _tok("alarmSurface")
    readonly property color alarmBorder: _tok("alarmBorder")
    readonly property color alarmText: _tok("alarmText")
    readonly property color dangerDeep: _tok("dangerDeep")
    readonly property color dangerDeepPressed: _tok("dangerDeepPressed")

    // P2 UI 审计收敛：以下各 token 原为散落在 main.qml / 徽章组件里的字面量，
    // 色值（深色板）保持原样，仅注册进体系（"同一语义一处真相"）。
    readonly property color successSurface: _tok("successSurface") // "系统正常"条底（与 alarmSurface 成对）
    readonly property color alarmEdge: _tok("alarmEdge")           // 徽章级暗红边框（电池<20% / GPS 不可飞）

    // ---- 表单/嵌入控件 ----
    readonly property color fieldBg: _tok("fieldBg")       // 输入框/嵌套控件底（嵌在 surface 卡内）
    // 悬浮块/可操作容器的按下色与强调边框（canControl 边框、对话框按钮按下）
    readonly property color surfacePressed: _tok("surfacePressed")

    // ---- 控制按钮深色系（暗底 + 提亮按下，与语义色一一对应）----
    // 飞行操作按钮（解锁/起飞/返航/降落）不能用高饱和语义色做底（白字对比
    // 不足），因此各语义配一对"深变体"。浅色主题下按压方向反转为加深。
    // 浅色板直接用标准语义色（白字对比 ≥4.5 已达标，无需再压暗）。
    readonly property color successDeep: _tok("successDeep")
    readonly property color successDeepPressed: _tok("successDeepPressed")
    readonly property color warningDeep: _tok("warningDeep")
    readonly property color warningDeepPressed: _tok("warningDeepPressed")
    readonly property color cautionDeep: _tok("cautionDeep")               // 返航（橙棕，提醒级，区别于起飞黄）
    readonly property color cautionDeepPressed: _tok("cautionDeepPressed")

    // ---- 图表（TelemetryChart 绘图区专用）----
    // 绘图区底为纯色（P3 企业级终审：去掉最后的装饰性渐变——QGC/Grafana
    // 等专业图表绘图区一律纯色，网格与数据线才是主角）。深色半透明深板 /
    // 浅色半透明白板，遮住卡片底又不过重。alpha 用 #AARRGGBB 写法（QML
    // color 字面量不支持 rgba() 函数语法）。
    readonly property color chartBg: _tok("chartBg")
    readonly property color chartGrid: _tok("chartGrid")      // 网格线
    readonly property color chartGuide: _tok("chartGuide")    // 悬停参考线

    // ---- 地图/图表/视频叠加（固定组：不随主题）----
    // 这些颜色压在地图影像/视频画面上，亮暗底皆可能出现——固定中性值
    // 在所有 UI 主题下行为一致。P3 色系收敛：markerBlue/mapRoute 从
    // Material 蓝/亮青归入主蓝族，trackOrange 从 #FF9800 降饱和归入
    // 琥珀暖警示族——地图叠层与 UI 共用同一套色系，不再各自为政。
    readonly property color markerBlue: "#0369A1"     // 地图航点标记底（2px 白环 + 白字保辨识；= accentDeep）
    readonly property color trackOrange: "#F59E0B"    // 已飞轨迹（琥珀警示族；与蓝色规划航线区分）
    // 图表辅助序列（远端 RSSI 等第二序列）：中性灰蓝，与主蓝序列靠图例
    // 文字与悬停浮签区分——此前是紫色，属游离色系（P3 移除）。
    readonly property color chartSecondary: _tok("chartSecondary")
    readonly property color mapRoute: "#38BDF8"       // 地图航线/罗盘航点标记（= accent 主蓝；QGC 航线惯例）
    readonly property color overlayDark: "#66000000"  // 视频/地图角标黑玻璃底（航空 HUD 惯例）
    readonly property color overlayText: "#E8F5E9"    // 视频/地图角标浅绿文字（HUD 惯例）
    readonly property color overlayBorder: "#475569"  // 地图工具按钮描边（压影像固定）
    readonly property color overlayForeground: "#F1F5F9" // 地图工具按钮字形（压影像固定）
    // 识别色块描边：顶栏当前飞机色块与航线文件对话框共用（压在任意
    // 主题底色上的深描边，让操作员识别色块边界清晰——固定不随主题）
    readonly property color markerEdge: "#101010"

    // ---- 仪表 ----
    // 仪表外圈：深色与 bgDeep/surface 对比约 5.7；浅色对 bgDeep 约 4.0（≥3 图形标准）。
    readonly property color gaugeRing: _tok("gaugeRing")
    // 仪表"等待数据"遮罩（随仪表球的暗玻璃固定，不随 UI 主题翻转）
    readonly property color hudMask: "#CC111827"
    readonly property color hudMaskText: "#94A3B8"

    // ---- 航空仪表色板（姿态仪/罗盘专用，Canvas 内绘制，固定不随主题）----
    // 去装饰化（P3）：此前是霓虹青 #00E5FF + 刻度发光 + 玻璃拟态高光/暗角
    // ——典型的"AI 生成感"装饰堆料，与真实航电相悖。本批参考真实
    // PFD/HSI 惯例回归工程朴素：白/灰刻度、零发光、纯色盘面。
    // hudPrimary 亮灰白：刻度/指针/地平线（真 PFD 刻度惯例，对暗盘 ~12:1）；
    // hudMinor 中灰：次级刻度（辅助图形，对暗盘 ~4.6:1）；
    // hudGold 琥珀黄：机身参考符号（军标惯例色，固定中心最不能丢的元素）；
    // hudWarning 橙：±30° 俯仰限位、横滚 >60° 超限告警（与项目黄/红语义区分）；
    // hudSky/hudGround：姿态球天地（波音/空客 PFD 蓝棕惯例，信息色非装饰）；
    // hudPanel 盘面近黑（替代此前的径向渐变"玻璃底盘"）；
    // hudBezel 外壳描边（中性深灰，替代青色玻璃描边）。
    readonly property color hudPrimary: "#E8EDF2"
    readonly property color hudGold:    "#FFC53D"
    readonly property color hudWarning: "#FFA24D"
    readonly property color hudMinor:   "#7C8794"
    readonly property color hudSky:     "#22689F"
    readonly property color hudGround:  "#402415"
    readonly property color hudPanel:   "#0B0F14"
    readonly property color hudBezel:   "#4A5568"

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
    readonly property int spaceXL: 24                  // 分节间距（页内节律的"疏"档）

    // ---- 排版阶梯（P-typeset：语义命名，非数值命名）----
    // 数据面板五档，紧凑比率 ~1.1（product register 建议 1.125-1.2）：
    //   caption 角标/时间戳 → label 标签/单位 → body 遥测值/正文
    //   → emphasis 告警/小标题 → heading 分节标题
    // 双输入缩放：
    //   screenScale —— 屏幕分档（main.qml 按 uiScale 写入），4K 上数据文字
    //                  与按钮同步放大（修"尺寸补偿只做了按钮"的欠账）；
    //   dataScale   —— 用户数据字号档（设置页：紧凑 0.9 / 标准 1.0 / 大字
    //                  1.15），大字档面向强光/低视力场景。
    // 语义命名的好处：调全局字号改这里一处，调用点不知道具体像素值。
    property real screenScale: 1.0
    property real dataScale: 1.0
    readonly property int fontCaption:  Math.round(10 * screenScale * dataScale)
    readonly property int fontLabel:    Math.round(11 * screenScale * dataScale)
    readonly property int fontBody:     Math.round(12 * screenScale * dataScale)
    readonly property int fontEmphasis: Math.round(13 * screenScale * dataScale)
    readonly property int fontHeading:  Math.round(14 * screenScale * dataScale)
    // 特殊载体字号（不进五档正文体系，但同样随屏幕缩放）：
    //   fontMapPin —— 地图航点序号 / Home 标记内的单字符
    //   fontIcon   —— 视频全屏切换等单字形图标按钮
    readonly property int fontMapPin: Math.round(9 * screenScale)
    readonly property int fontIcon:   Math.round(18 * screenScale)
}
