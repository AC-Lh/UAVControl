pragma Singleton
import QtQuick

// 设计令牌单一来源：颜色（浅色/深色两套）、字体、字号、间距、尺寸、动效。
// 页面与组件只引用 Theme.*；切换主题只需修改 Theme.dark。
QtObject {
    id: root

    // true = 深色主题，false = 浅色主题（默认）
    property bool dark: false

    // ---------- 浅色工业主题 ----------
    readonly property QtObject lightTokens: QtObject {
        readonly property color bg: "#edf1f5"
        readonly property color surface: "#fcfdfe"
        readonly property color surfaceAlt: "#f4f7fa"
        readonly property color surfaceHover: "#e8eff6"
        readonly property color rowAlt: "#f7f9fb"
        readonly property color rowHover: "#edf3fa"
        readonly property color line: "#d2dbe5"
        readonly property color lineSoft: "#e3e9f0"
        readonly property color controlBorder: "#c2ccd8"
        readonly property color controlBorderHover: "#9eafc2"
        readonly property color text: "#1b2733"
        readonly property color textDim: "#4a5a6a"
        readonly property color textMuted: "#627282"
        readonly property color accent: "#1f5fa8"
        readonly property color accentFocus: "#8ab4e8"
        readonly property color accentHover: "#184e8c"
        readonly property color accentPressed: "#163f72"
        readonly property color accentText: "#fcfdfe"
        readonly property color accentSoft: "#e4eef8"
        readonly property color success: "#1f7a4d"
        readonly property color successSoft: "#e8f4ee"
        readonly property color warning: "#a15c00"
        readonly property color warningSoft: "#fbf1e2"
        readonly property color danger: "#b42318"
        readonly property color dangerSoft: "#fbeceb"
        readonly property color topBarBg: "#1c2733"
        readonly property color topBarSurface: "#27343f"
        readonly property color topBarText: "#eef3f8"
        readonly property color topBarDim: "#a9b8c7"
        readonly property color topBarLine: "#3d4c5c"
        readonly property color topBarOnline: "#5fbf8f"
        readonly property color topBarOffline: "#e57373"
        readonly property color topBarOfflineText: "#f3b4ae"
        readonly property color terminalBg: "#111820"
        readonly property color terminalText: "#d7e0e8"
        readonly property color terminalDim: "#7d8d9b"
        readonly property string chartCpu: "#1f5fa8"
        readonly property string chartMem: "#a15c00"
        readonly property string chartNetDown: "#1f7a4d"
        readonly property string chartNetUp: "#8a5cc8"
        readonly property string chartGrid: "#dfe6ed"
        readonly property string chartAxis: "#627282"
    }

    // ---------- 深色工业主题 ----------
    readonly property QtObject darkTokens: QtObject {
        readonly property color bg: "#121820"
        readonly property color surface: "#1a222c"
        readonly property color surfaceAlt: "#151c24"
        readonly property color surfaceHover: "#223040"
        readonly property color rowAlt: "#1d2631"
        readonly property color rowHover: "#243344"
        readonly property color line: "#33414f"
        readonly property color lineSoft: "#26323e"
        readonly property color controlBorder: "#3d4c5b"
        readonly property color controlBorderHover: "#526579"
        readonly property color text: "#e6edf4"
        readonly property color textDim: "#aebccb"
        readonly property color textMuted: "#8d9dae"
        readonly property color accent: "#4c8fd8"
        readonly property color accentFocus: "#8ab4e8"
        readonly property color accentHover: "#62a3e8"
        readonly property color accentPressed: "#3a78b8"
        readonly property color accentText: "#0e141b"
        readonly property color accentSoft: "#1e3349"
        readonly property color success: "#4cc38a"
        readonly property color successSoft: "#173326"
        readonly property color warning: "#e0a44a"
        readonly property color warningSoft: "#3a2c16"
        readonly property color danger: "#e57373"
        readonly property color dangerSoft: "#3a1f1f"
        readonly property color topBarBg: "#0e141b"
        readonly property color topBarSurface: "#1b2632"
        readonly property color topBarText: "#e6edf4"
        readonly property color topBarDim: "#9fb0c2"
        readonly property color topBarLine: "#2c3a48"
        readonly property color topBarOnline: "#5fbf8f"
        readonly property color topBarOffline: "#e57373"
        readonly property color topBarOfflineText: "#f3b4ae"
        readonly property color terminalBg: "#0b1016"
        readonly property color terminalText: "#d7e0e8"
        readonly property color terminalDim: "#7d8d9b"
        readonly property string chartCpu: "#4c8fd8"
        readonly property string chartMem: "#e0a44a"
        readonly property string chartNetDown: "#4cc38a"
        readonly property string chartNetUp: "#c98ae0"
        readonly property string chartGrid: "#26323e"
        readonly property string chartAxis: "#8d9dae"
    }

    // ---------- 语义颜色（随主题切换） ----------
    readonly property color bg: dark ? darkTokens.bg : lightTokens.bg
    readonly property color surface: dark ? darkTokens.surface : lightTokens.surface
    readonly property color surfaceAlt: dark ? darkTokens.surfaceAlt : lightTokens.surfaceAlt
    readonly property color surfaceHover: dark ? darkTokens.surfaceHover : lightTokens.surfaceHover
    readonly property color rowAlt: dark ? darkTokens.rowAlt : lightTokens.rowAlt
    readonly property color rowHover: dark ? darkTokens.rowHover : lightTokens.rowHover
    readonly property color line: dark ? darkTokens.line : lightTokens.line
    readonly property color lineSoft: dark ? darkTokens.lineSoft : lightTokens.lineSoft
    readonly property color controlBorder: dark ? darkTokens.controlBorder : lightTokens.controlBorder
    readonly property color controlBorderHover: dark ? darkTokens.controlBorderHover : lightTokens.controlBorderHover
    readonly property color text: dark ? darkTokens.text : lightTokens.text
    readonly property color textDim: dark ? darkTokens.textDim : lightTokens.textDim
    readonly property color textMuted: dark ? darkTokens.textMuted : lightTokens.textMuted
    readonly property color accent: dark ? darkTokens.accent : lightTokens.accent
    readonly property color accentFocus: dark ? darkTokens.accentFocus : lightTokens.accentFocus
    readonly property color accentHover: dark ? darkTokens.accentHover : lightTokens.accentHover
    readonly property color accentPressed: dark ? darkTokens.accentPressed : lightTokens.accentPressed
    readonly property color accentText: dark ? darkTokens.accentText : lightTokens.accentText
    readonly property color accentSoft: dark ? darkTokens.accentSoft : lightTokens.accentSoft
    readonly property color success: dark ? darkTokens.success : lightTokens.success
    readonly property color successSoft: dark ? darkTokens.successSoft : lightTokens.successSoft
    readonly property color warning: dark ? darkTokens.warning : lightTokens.warning
    readonly property color warningSoft: dark ? darkTokens.warningSoft : lightTokens.warningSoft
    readonly property color danger: dark ? darkTokens.danger : lightTokens.danger
    readonly property color dangerSoft: dark ? darkTokens.dangerSoft : lightTokens.dangerSoft
    readonly property color topBarBg: dark ? darkTokens.topBarBg : lightTokens.topBarBg
    readonly property color topBarSurface: dark ? darkTokens.topBarSurface : lightTokens.topBarSurface
    readonly property color topBarText: dark ? darkTokens.topBarText : lightTokens.topBarText
    readonly property color topBarDim: dark ? darkTokens.topBarDim : lightTokens.topBarDim
    readonly property color topBarLine: dark ? darkTokens.topBarLine : lightTokens.topBarLine
    readonly property color topBarOnline: dark ? darkTokens.topBarOnline : lightTokens.topBarOnline
    readonly property color topBarOffline: dark ? darkTokens.topBarOffline : lightTokens.topBarOffline
    readonly property color topBarOfflineText: dark ? darkTokens.topBarOfflineText : lightTokens.topBarOfflineText
    readonly property color terminalBg: dark ? darkTokens.terminalBg : lightTokens.terminalBg
    readonly property color terminalText: dark ? darkTokens.terminalText : lightTokens.terminalText
    readonly property color terminalDim: dark ? darkTokens.terminalDim : lightTokens.terminalDim
    readonly property string chartCpu: dark ? darkTokens.chartCpu : lightTokens.chartCpu
    readonly property string chartMem: dark ? darkTokens.chartMem : lightTokens.chartMem
    readonly property string chartNetDown: dark ? darkTokens.chartNetDown : lightTokens.chartNetDown
    readonly property string chartNetUp: dark ? darkTokens.chartNetUp : lightTokens.chartNetUp
    readonly property string chartGrid: dark ? darkTokens.chartGrid : lightTokens.chartGrid
    readonly property string chartAxis: dark ? darkTokens.chartAxis : lightTokens.chartAxis

    // ---------- 字体 ----------
    readonly property string fontUi: "Microsoft YaHei UI"
    readonly property string fontMono: "Consolas"

    // ---------- 字号阶梯 ----------
    readonly property int fontMicro: 12
    readonly property int fontSmall: 13
    readonly property int fontBody: 14
    readonly property int fontSubtitle: 15
    readonly property int fontCardTitle: 16
    readonly property int fontSection: 18
    readonly property int fontTitle: 22
    readonly property int fontMetric: 22

    // ---------- 间距（4px 基准） ----------
    readonly property int space1: 4
    readonly property int space2: 8
    readonly property int space3: 12
    readonly property int space4: 16
    readonly property int space6: 24

    // ---------- 控件与布局尺寸 ----------
    readonly property int controlHeightSm: 28
    readonly property int controlHeight: 34
    readonly property int controlHeightLg: 38
    readonly property int controlHeightXl: 42
    readonly property int topBarHeight: 52
    readonly property int sideBarWidth: 196
    readonly property int statusBarHeight: 30
    readonly property int panelHeaderHeight: 38
    readonly property int tableHeaderHeight: 30
    readonly property int rowHeightCompact: 30
    readonly property int rowHeight: 34
    readonly property int rowHeightRelaxed: 38
    readonly property int pageHeaderHeight: 38
    readonly property int formGroupHeight: 34
    readonly property int formFieldHeight: 46
    readonly property int formLabelWidth: 170
    readonly property int inlineLabelWidth: 84
    readonly property int inlineLabelWidthWide: 104
    readonly property int configEditorMinHeight: 140
    readonly property int badgeHeight: 24
    readonly property int diffRowHeight: 22
    readonly property int configPanelMinWidth: 360
    readonly property int configPanelMaxWidth: 480
    readonly property real configPanelWidthRatio: 0.34
    readonly property int subPanelMinHeight: 180
    readonly property int subPanelMaxHeight: 280
    readonly property real subPanelHeightRatio: 0.28
    readonly property int radiusSm: 6
    readonly property int radiusMd: 8
    readonly property int radiusLg: 12
    readonly property int radiusPill: 999

    // ---------- 动效 ----------
    readonly property int motionFast: 120
    readonly property int motionNormal: 200
}
