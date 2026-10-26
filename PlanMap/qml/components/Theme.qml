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
//   深色 · 东京夜靛蓝分层（2026-10-24 用户定稿：石墨中性灰被评"不好"，
//        三候选真实换板对比后选 Tokyo Night 家族——靛蓝底 + 靛蓝染白文字，
//        与仪表族蓝天/青锚点同谱。四层"越抬越亮 + 下陷"约定沿用 G-layer
//        （层 + 线造层次，非光效）。沿革：slate 蓝灰→中性深灰（G-color
//        2026-10-17）→仪表族蓝灰（H-slate 2026-10-23 早）→石墨中性灰
//        （G-graphite 同日）→石墨工程分层（G-layer 同日）→东京夜靛蓝分层
//        （本次）；PFD/仪表球固定军标族不跟——天地色/盘面是行业编码，
//        见下方行业编码例外）；
//   浅色 · 日间暖沙分层（暖砂底延续：bgDeep 深沙=窗口、surface 浅沙=
//        面板、surfaceRaised 纯白=抬起组件、fieldBg 内嵌下陷；语义色与
//        深板同族各取深浅一档，切换不断族；全部对 surface ≥4.5:1）；
//   柔雾 · Catppuccin Frappé（catppuccin.com/palette）：蓝紫灰基调低对比
//        暗色板（文字对 surface ~6:1，全案最低），G-layer 保持不动——低刺激
//        方向是刻意选择，其 mantle/base/surface0 阶梯天然满足四层约定。
//
// 色彩体系规范（P3 收敛 + G-color 沿用：企业级工具类应用的专业调性）：
//   · 主色系 1 种 —— 蓝（中蓝族）：accent 深板 #5198D4 / 浅板 #175E9B，
//     与柔雾 blue 同为蓝族；accent/selection/accentDeep/surfacePressed/
//     markerBlue/mapRoute/info 全部同族，禁再引入第二种主色；
//   · 辅助色系 ≤3 种 —— 绿（success 族）/ 琥珀暖警示族（warning、
//     trackOrange、hudGold、hudWarning、cautionDeep 同族）/ 红（danger、
//     alarm 族）；
//   · 中性灰阶承担一切背景/文字/边框，不计入色系；
//   · 渐变限档（G-layer 2026-10-23）—— 全库唯一允许的渐变是 chrome 头部
//     条的同族微渐变（chromeGradTop→chromeGradBottom，明度差 ~1.1:1，
//     近乎不可察，只为让顶栏"沉"下去）；主按钮/药丸/卡片/语义色一律
//     平色，按压反馈走 surfacePressed 色变。装饰性渐变/发光不得回归；
//   · 行业编码例外 —— 姿态仪天地纯色（hudSky/hudGround/hudHorizonGreen）
//     与青色锚点 hudCyan 是 PFD 信息编码配色而非装饰，固定不随主题；
//     盘面结构件（原 hudPanel/hudBezel/hudPrimary/hudMinor）自 2026-10-24
//     用户决策起由 gaugePanel/gaugeBezel/gaugeTickPri/gaugeTickSec 四令牌
//     承担、随主题翻转（立体感内缘光线用 #AARRGGBB 半透明叠层，非渐变）；
//   · 禁止新增游离色（青/紫/品红等与上述色系无关的颜色一律不收）。
//
// 对比度备忘（WCAG，深色对 surface #1A1B26 / 浅色对 surface #F7F3EC /
// 柔雾对 surface #303446；深板东京夜 2026-10-24 全案复算，浅板沿用
// G-layer 2026-10-23 复算值，柔雾板沿用 G-graphite 前复算值）：
//   textPrimary 10.6 / 15.0 / 6.1    textSecondary 5.7 / 6.9 / 4.5
//   success 9.4 / 5.5 / 5.4          danger 6.5 / 5.3 / 4.8
//   accent 6.8 / 6.1 / 4.1(图形档)   info 10.0 / 6.1 / 5.7
//   alarmText（对各自 alarmSurface）7.7 / 6.4 / 6.3
//   按钮底白字：accentDeep 6.7 / dangerDeep 6.9 / successDeep 5.1 /
//   warningDeep 5.4 / cautionDeep 5.2；accentForeground 对 accent 7.1
// 层次三件套实测（G-layer 层次感的证据）：层阶 surface/bgDeep 1.10/1.18、
//   surfaceRaised/surface 1.22/1.11（浅板白抬起）、surface/fieldBg 1.09/1.09
//   （下陷）；结构线 border 1.27/1.68、borderStrong 1.91/3.11。
//   暗色下层间填充对比天然只有 1.1~1.4，靠线与抬升/下陷约定共同表达层次。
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
    // 42 个随主题 token 键三板逐键一致（缺键 = undefined 赋 color =
    // 绑定警告，Component.onCompleted 自检兜底）。柔雾板个别档位是
    // Frappé 原值的 WCAG 校验修正，见头注释对比度备忘。
    // 注意必须用 property var：Qt 5.12 文档级不允许裸 var 语句
    //（"JavaScript declaration outside Script element"，运行时实测）。
    readonly property var _palettes: [
        // 0 深色(东京夜靛蓝分层 · 2026-10-24 用户定稿：石墨中性灰被评"不好"
        //    ——三候选真实换板截图对比（A 东京夜/B Nord/C Radix 石墨+高纯蓝）
        //    后用户选 A。四层约定不动，中性底从零色相石墨换为 Tokyo Night
        //    靛蓝家族（夜/暴风两档底 + 全系靛蓝染白文字），层间台阶与语义
        //    色全案对比度复算见头注释备忘；accent 族同步换 #7AA2F7 主蓝
        //    （与仪表族蓝天/青锚点同谱）。B 落选：青蓝与 Aurora 语义色过淡；
        //    C 落选：观感变化太小。语义平色、层+线表达层次等 G-layer 规矩沿用。
        {
            bgDeep: "#111117", surface: "#1A1B26", surfaceRaised: "#262B40",
            selection: "#292E42", overlay: "#CC111117",
            border: "#292E42", borderStrong: "#414868",
            textPrimary: "#C0CAF5", textSoft: "#A9B1D6", textSecondary: "#8B93BE",
            accent: "#7AA2F7", accentBright: "#8FB5FB", accentDeep: "#3D59A1",
            accentForeground: "#111117",
            success: "#9ECE6A", warning: "#E0AF68", danger: "#F7768E", info: "#7DCFFF",
            violet: "#BB9AF7",
            alarmSurface: "#33222C", alarmBorder: "#7A3B52", alarmText: "#F0A6B4",
            dangerDeep: "#8C4356", dangerDeepPressed: "#C25E75",
            successSurface: "#283A34", alarmEdge: "#5A3344",
            fieldBg: "#12121A", surfacePressed: "#39476B",
            successDeep: "#3A7A55", successDeepPressed: "#5CA377",
            warningDeep: "#7E6815", warningDeepPressed: "#C2A24E",
            cautionDeep: "#9E5C22", cautionDeepPressed: "#C68445",
            chartBg: "#D91A1B26", chartGrid: "#298B93BE", chartGuide: "#8C8B93BE",
            chartSecondary: "#8B93BE", gaugeRing: "#8B93BE",
            gaugePanel: "#151827", gaugeBezel: "#3B4261",
            gaugeTickPri: "#C0CAF5", gaugeTickSec: "#8B93BE",
            healthOk: "#299ECE6A", healthBad: "#33F7768E", healthUnknown: "#248B93BE",
            chromeGradTop: "#15151B", chromeGradBottom: "#111117"
        },
        // 1 浅色(日间暖沙分层 · G-layer 2026-10-23：四层约定在浅板的形态是
        //    "越抬越亮"——深沙窗口/浅沙面板/纯白抬起组件/暖灰下陷输入框；
        //    结构线 border 提到可辨档（对 surface 1.68）。语义色与深板同族
        //    各取深浅一档，对 surface 全部 ≥4.5)
        {
            bgDeep: "#E7E1D5", surface: "#F7F3EC", surfaceRaised: "#FFFFFF",
            selection: "#DCE8F2", overlay: "#B3FFFFFF",
            border: "#C8BDAC", borderStrong: "#96887A",
            textPrimary: "#211E19", textSoft: "#443E35", textSecondary: "#5A5247",
            accent: "#175E9B", accentBright: "#124C7C", accentDeep: "#0E5F93",
            accentForeground: "#FFFFFF",
            success: "#256F47", warning: "#7A5700", danger: "#AC4225", info: "#175E9B",
            violet: "#7C3AED",
            alarmSurface: "#FAE6D8", alarmBorder: "#D69E82", alarmText: "#94301A",
            dangerDeep: "#AC4225", dangerDeepPressed: "#8C351D",
            successSurface: "#E2F2E6", alarmEdge: "#8C351D",
            fieldBg: "#EEE9E0", surfacePressed: "#A9C6DE",
            successDeep: "#256F47", successDeepPressed: "#1D5738",
            warningDeep: "#7A5700", warningDeepPressed: "#5F4400",
            cautionDeep: "#A65914", cautionDeepPressed: "#874710",
            chartBg: "#F2FFFFFF", chartGrid: "#2E5A5247", chartGuide: "#8C5A5247",
            chartSecondary: "#5A5247", gaugeRing: "#5A5247",
            gaugePanel: "#FFFFFF", gaugeBezel: "#C8BDAC",
            gaugeTickPri: "#211E19", gaugeTickSec: "#5A5247",
            healthOk: "#29256F47", healthBad: "#33AC4225", healthUnknown: "#245A5247",
            chromeGradTop: "#EFE9DE", chromeGradBottom: "#E7E1D5"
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
            violet: "#CA9EE6",
            alarmSurface: "#4E2A34", alarmBorder: "#8F4A52", alarmText: "#F2A5AB",
            dangerDeep: "#A64350", dangerDeepPressed: "#C25A67",
            successSurface: "#2A3630", alarmEdge: "#5A3038",
            fieldBg: "#2A2E3E", surfacePressed: "#4A5578",
            successDeep: "#4E7A40", successDeepPressed: "#669457",
            warningDeep: "#8A6225", warningDeepPressed: "#A57834",
            cautionDeep: "#96591F", cautionDeepPressed: "#B06E2C",
            chartBg: "#D9292C3C", chartGrid: "#29A5ADCB", chartGuide: "#8CA5ADCB",
            chartSecondary: "#9FA6C4", gaugeRing: "#A5ADCB",
            gaugePanel: "#262A3B", gaugeBezel: "#51576D",
            gaugeTickPri: "#C6D0F5", gaugeTickSec: "#ABB2D1",
            healthOk: "#29A6D189", healthBad: "#33F2A5AB", healthUnknown: "#24ABB2D1",
            // chrome 头部微渐变：柔雾既有色值不动，仅按 G-layer 渐变限档
            // 新增同族微渐变对（mantle→crust 档，明度差 ~1.1:1）
            chromeGradTop: "#2F3243", chromeGradBottom: "#292C3C"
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
    readonly property color surfaceRaised: _tok("surfaceRaised") // 悬浮块/选中药丸/嵌套卡（G-layer 四层之③"组件层"：越抬越亮，对 surface 1.35/1.11——浅板纯白抬起；输入框走 fieldBg 反向下陷）
    readonly property color selection: _tok("selection")   // 列表选中行/可飞行边框
    readonly property color overlay: _tok("overlay")       // 玻璃角标底（随主题的叠层用）
    // chrome 头部微渐变对（G-layer 2026-10-23 渐变限档：全库唯一允许的
    // 渐变，仅顶栏/设置页头部使用，明度差 ~1.1:1 近乎不可察——只为让
    // chrome 层"沉"下去；其余控件一律平色，按压反馈走 surfacePressed）
    readonly property color chromeGradTop: _tok("chromeGradTop")
    readonly property color chromeGradBottom: _tok("chromeGradBottom")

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
    // accent 底上的前景：深色/柔雾主题 accent 是亮蓝须配深字（对比 6.3/6.0），
    // 浅色主题 accent 是深蓝配白字（6.1）。QML 属性名不能以 on 开头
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
    // 分节身份色（2026-10-20 设计图：详情链路卡状态点用紫，与
    // accent/success/warning/info 同档降饱和，三主题下小色点可辨）
    readonly property color violet: _tok("violet")

    // ---- 健康矩阵低透明底（impeccable polish 2026-10-20 令牌化）----
    // HealthMatrix 原三档底是 Tailwind 游离色（#34D399/#F87171/#94A3B8），
    // 与项目 success/danger/textSecondary 不同族——收敛为各板语义色的
    // 低透明档（alpha 沿用原 0x29/0x33/0x24，色相回归本板）。
    readonly property color healthOk: _tok("healthOk")
    readonly property color healthBad: _tok("healthBad")
    readonly property color healthUnknown: _tok("healthUnknown")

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
    readonly property color markerBlue: "#0369A1"     // 地图航点标记底（2px 白环 + 白字保辨识；G-color 后与 accentDeep #0F6FA3 同档近值）
    readonly property color trackOrange: "#F59E0B"    // 已飞轨迹（琥珀警示族；与蓝色规划航线区分）
    // 图表辅助序列（远端 RSSI 等第二序列）：中性灰蓝，与主蓝序列靠图例
    // 文字与悬停浮签区分——此前是紫色，属游离色系（P3 移除）。
    readonly property color chartSecondary: _tok("chartSecondary")
    readonly property color mapRoute: "#38BDF8"       // 地图航线/罗盘航点标记（主蓝族亮档；G-color 后 accent 降档不再同值，压影像保可读；QGC 航线惯例）
    // 执行中航点行底色（航点列表 UI 用）：mapRoute 的 0x1F 低透明档——
    // 与地图"当前执行段"同色族，列表与地图一眼对应（impeccable polish 令牌化）
    readonly property color waypointExecTint: "#1F38BDF8"
    readonly property color overlayDark: "#66000000"  // 视频/地图角标黑玻璃底（航空 HUD 惯例）
    readonly property color overlayText: "#E8F5E9"    // 视频/地图角标浅绿文字（HUD 惯例）
    readonly property color overlayBorder: "#475569"  // 地图工具按钮描边（压影像固定）
    readonly property color overlayForeground: "#F1F5F9" // 地图工具按钮字形（压影像固定）
    // 地图工具按钮暗玻璃三态中的按下/悬停底（impeccable polish 令牌化：
    // 原 MapToolButton 内联两枚字面量；与 overlayBorder 同属压影像固定组）
    readonly property color overlayBtnPressed: "#E60B1220"
    readonly property color overlayBtnHover: "#E62B3A52"
    // 识别色块描边：顶栏当前飞机色块与航线文件对话框共用（压在任意
    // 主题底色上的深描边，让操作员识别色块边界清晰——固定不随主题）
    readonly property color markerEdge: "#101010"
    // 地图机标白环/白描边/标签白字（impeccable polish 令牌化：原 main.qml
    // 散落 4 处 "#FFFFFFFF"；航空惯例——识别色压在任意影像上靠白环立边界，
    // 固定不随主题）
    readonly property color markerWhite: "#FFFFFF"

    // ---- 仪表 ----
    // 仪表外圈：深色与 bgDeep/surface 对比约 7/6；浅色对 bgDeep 约 5（≥3 图形标准）。
    // RingGauge 空轨道用其实档（全不透明，对 bgDeep 三主题 ~6:1，
    // 2026-10-22 空环与背景同色问题两轮提比后定稿）。
    readonly property color gaugeRing: _tok("gaugeRing")
    // ---- 仪表盘面（2026-10-24 用户决策主题化：DronePFD/CompassGauge 的
    // 盘面底/描边/刻度随主题翻转——深/柔雾=凹陷暗井、浅=白色仪表面）----
    // gaugePanel 盘面底；gaugeBezel 盘缘描边；gaugeTickPri 主刻度/读数；
    // gaugeTickSec 次刻度/标签/无效占位。
    // 仍固定不随主题的行业编码：hudSky/hudGround/hudHorizonGreen（天地）、
    // hudNeedle 三件（罗盘红箭头）、hudGold（机身参考）、hudWarning（ADI
    // 俯仰限位）、hudPointerDark（亮天滚转指针）、hudCyan（ADI 指针/读数
    // 框描边——压在固定天地色上）。库内备用组件（AttitudeIndicator/
    // SpeedTape/AltitudeTape/竖条族）仍消费 hud* 旧令牌不动。
    readonly property color gaugePanel: _tok("gaugePanel")
    readonly property color gaugeBezel: _tok("gaugeBezel")
    readonly property color gaugeTickPri: _tok("gaugeTickPri")
    readonly property color gaugeTickSec: _tok("gaugeTickSec")
    // 仪表"等待数据"遮罩（随仪表球的暗玻璃固定，不随 UI 主题翻转）
    readonly property color hudMask: "#CC111827"
    readonly property color hudMaskText: "#94A3B8"

    // ---- 航空仪表色板（姿态仪/罗盘专用，Canvas 内绘制，固定不随主题）----
    // 去装饰化（P3）：此前是霓虹青 #00E5FF + 刻度发光 + 玻璃拟态高光/暗角
    // ——典型的"AI 生成感"装饰堆料，与真实航电相悖。本批参考真实
    // PFD/HSI 惯例回归工程朴素：白/灰刻度、零发光、纯色盘面。
    // hudPrimary 亮灰白：刻度/指针/地平线（真 PFD 刻度惯例，对暗盘 ~12:1）；
    // hudMinor 次灰：次级刻度（辅助图形，2026-10-22 用户反馈"刻度看不清"
    // 二次提亮 #8C97A6→#A5B1C0，对暗盘 ~4.6:1→~6.5:1，主/次层级仍保留）；
    // hudGold 琥珀黄：机身参考符号（军标惯例色，固定中心最不能丢的元素）；
    // hudWarning 橙：±30° 俯仰限位、横滚 >60° 超限告警（与项目黄/红语义区分）；
    // hudSky/hudGround/hudHorizonGreen：姿态仪天地纯色（2026-10-21 用户
    // 参考图定稿换版：QGC 风格纯色天蓝/橙地 + 绿色地平线带——弃用旧四档
    // 渐变令牌，对齐"禁止渐变"硬约束；天地色是信息编码非装饰，固定不随
    // UI 主题）；hudPointerDark：滚转指针深蓝（亮蓝天空上的锚点，旧青色
    // 在亮底糊掉——2026-10-21 随纯色换版）；
    // hudCyan 青：ADI 中央滚转指针与 PITCH 读数框描边（蓝族亮档，
    // "当前值在此"的视线锚点，同样固定）；
    // hudPanel 深蓝灰盘（2026-10-16 配色优化：近黑盘贴近黑右栏背景糊成
    // 一团，提亮并偏向青蓝——与天空色同族、与背景拉开层次）；
    // hudBezel 外壳描边（同步提亮一档，保证盘面与背景的边界可读）；
    // hudMinor 次级刻度（两轮提亮，暗盘上 ≥6:1）。
    readonly property color hudPrimary: "#E8EDF2"
    readonly property color hudGold:    "#FFC53D"
    readonly property color hudWarning: "#FFA24D"
    readonly property color hudMinor:   "#A5B1C0"
    readonly property color hudSky:         "#42B9FF"
    readonly property color hudGround:      "#F95706"
    readonly property color hudHorizonGreen:"#27D14A"
    readonly property color hudPointerDark: "#0B3A5E"
    readonly property color hudCyan:        "#38BDF8"
    readonly property color hudPanel:   "#141E28"
    readonly property color hudBezel:   "#5A6B80"
    // 电平三色（2026-10-21 竖条统一暗玻璃族新增）：电池/链路等"量级分档"
    // 仪表在暗玻璃盘上的档位色——取深板 success/warning/danger 同档值固定
    //（仪表族不随 UI 主题，浅色主题下亮底配暗盘族会翻转割裂）
    readonly property color hudLevelOk:   "#3DAE68"
    readonly property color hudLevelWarn: "#E0A800"
    readonly property color hudLevelLow:  "#E0603F"
    // 导航罗盘红色航向箭头（2026-10-22 DroneCompass 参考件换版新增）：
    // 黑盘白字红箭头形态中"当前航向所指"的信息编码——导航罗盘惯例的
    // 高饱和双瓣红（受光/背光两瓣 + 中央脊线高光），非告警语义；红族
    // 固定不随 UI 主题（与 hudSky/hudGround 同性质）。
    readonly property color hudNeedle:      "#F33128"   // 箭头受光瓣（亮红）
    readonly property color hudNeedleDeep:  "#B01D16"   // 箭头背光瓣（暗红）
    readonly property color hudNeedleRidge: "#FFD9D4"   // 箭头中央脊线高光

    // ---- 圆角 ----
    readonly property int radiusCard: 10              // 面板/卡片/对话框
    readonly property int radiusControl: 8            // 按钮/输入框/工具按钮
    readonly property int radiusChip: 11              // 药丸徽章（高 22 的一半取整）

    // ---- 间距体系（4pt 网格；布局优化的单一真相，禁止散落字面量）----
    // XS=微调（图标与文字间）/ SM=角标与紧凑行 / MD=模块内行距与标准边距
    // LG=区块间与对话框内边距
    // 卡内文字行距/列表行缝的紧凑档（impeccable layout 2026-10-20：
    // 全库 8 处 "spacing: 2/1" 收编；与 spacePill 同为 4pt 网格的命名例外）
    readonly property int spaceTight: 2
    readonly property int spaceXS: 4
    readonly property int spaceSM: 8
    readonly property int spaceMD: 12
    readonly property int spaceLG: 16
    readonly property int spaceXL: 24                  // 分节间距（页内节律的"疏"档）
    // 药丸/小控件组的密集间隙（全库 34 处惯例值；4pt 网格外的刻意紧凑档，
    // 收进令牌杜绝再散落——impeccable polish 2026-10-20）
    readonly property int spacePill: 6

    // ---- 字体家族令牌（G-typeset：市面 GCS 惯例 = 界面 sans + 遥测等宽）----
    // QGC / Auterion Mission Control / DJI Pilot 2 的遥测读数一律等宽或
    // tabular 数字——飞行数据逐帧刷新，比例数字会引起读数横向抖动、
    // 小数点错位难以扫读。两个家族此前散落 30+ 处字面量（"Consolas" 直写
    // 22 处 + 仪表组件各持一份平台分支副本 5 份），收敛到单一真相：
    //   fontFamilyMono —— 遥测数值/航点表/时间戳等一切数据载体；
    //                      平台感知分支与原仪表组件副本一致
    //                      （Windows Consolas / macOS Menlo / 其他
    //                      DejaVu Sans Mono，均为系统内置，零分发负担）；
    //   fontFamilyUi   —— 界面正文/标签/按钮（Controls 2 子控件经
    //                      ApplicationWindow.font 继承，中文按字形回退
    //                      到微软雅黑）。本应用仅部署 Windows，固定
    //                      "Segoe UI"。
    // Canvas 消费注意：ctx.font = "10px " + Theme.fontFamilyMono 依然成立
    //（字符串拼接不受令牌化影响）。
    readonly property string fontFamilyMono:
        Qt.platform.os === "windows" ? "Consolas"
      : Qt.platform.os === "osx"    ? "Menlo"
      : "DejaVu Sans Mono"
    readonly property string fontFamilyUi: "Segoe UI"

    // ---- 排版阶梯（P-typeset：语义命名，非数值命名）----
    // 数据面板五档（impeccable typeset 2026-10-20 可读性提档）：
    //   caption 11 / label 12 / body 13 / emphasis 14 / heading 16。
    // 原 10/11/12/13/14 对中文（CJK 舒适下限 ~11-12）整体偏低且级差 1px
    // 层级对比弱；现正文 13px 对齐桌面 GCS 主流（QGC/Auterion），
    // heading 16 拉开档（步率 1.08-1.14，product register 区间内）。
    // 紧凑档（0.9）回到旧尺寸带、大字档（1.15）到 15/18——三档语义不变。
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
    readonly property int fontCaption:  Math.round(11 * screenScale * dataScale)
    readonly property int fontLabel:    Math.round(12 * screenScale * dataScale)
    readonly property int fontBody:     Math.round(13 * screenScale * dataScale)
    readonly property int fontEmphasis: Math.round(14 * screenScale * dataScale)
    readonly property int fontHeading:  Math.round(16 * screenScale * dataScale)
    // 特殊载体字号（不进五档正文体系，但同样随屏幕缩放）：
    //   fontMapPin —— 地图航点序号 / Home 标记内的单字符
    //   fontIcon   —— 视频全屏切换等单字形图标按钮
    readonly property int fontMapPin: Math.round(9 * screenScale)
    readonly property int fontIcon:   Math.round(18 * screenScale)
    // 仪表族字号（2026-10-21 typeset：仪表盘为固定几何暗玻璃盘，只随
    // screenScale 缩放、不随 dataScale——大字档会撑爆 198 盘面；与
    // fontMapPin/fontIcon 同惯例。此前 SpeedTape/AltitudeTape/罗盘/竖条
    // 散落 9/10/12px 字面量不缩放，同排组件与 ZoneBarGauge 的双缩放档
    // 行为不一致——全部归档到此）
    readonly property int fontGaugeTick:    Math.round(10 * screenScale)            // 仪表刻度数字/小标
    readonly property int fontGaugeReadout: Math.round(12 * screenScale)            // 仪表读数/标签
    readonly property int fontRingValue:    Math.round(22 * screenScale * dataScale) // 环形仪表主读数（UI 层随双缩放）
}
