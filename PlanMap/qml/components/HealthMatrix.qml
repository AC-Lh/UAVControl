import QtQuick 2.12
import QtQuick.Layouts 1.12

// EKF/健康位图矩阵（S3）：把整型健康位图解码成色块网格。
//
// 为什么值得做：EKF_STATUS_REPORT.flags 是 22 位估计器健康位图，原先
// 显示成 "正常 (0x0210)"——操作员要人脑解码十六进制才能知道哪个估计器
// 异常。色块矩阵把"哪一路坏"变成 1 秒定位。
//
// 数据契约：cells 项 { label, bit }，bit 为 healthyMask 中的位号，
// 缺省按数组下标（bit0 = cells[0]）。三态显示：
//   位 = 1         绿（健康）
//   位 = 0         红（异常）
//   mask < 0       灰（无数据，未知）
// cells 由调用方提供标签与位号——MAVLink EKF_STATUS_FLAGS 里
// bit7(CONST_POS_MODE) 是模式指示而非健康位，调用方应跳过。
Item {
    id: root
    implicitHeight: root.valid ? cellGrid.implicitHeight : noDataLabel.implicitHeight

    property int healthyMask: -1          // <0 = 无数据（全部灰）
    property bool valid: true
    property var cells: []                // [{ label: "姿态", bit: 0 }, ...]
    // 视觉规格：块 54×24（容纳 5 字标签）、标签 9px
    readonly property int cellW: 54
    readonly property int cellH: 24

    // 列数按可用宽度自适应（3~5 列）
    readonly property int columns: Math.max(3, Math.min(5, Math.floor(width / (cellW + 6))))
    // 注：Grid 是声明式渲染，healthyMask/valid 变化经绑定自动更新，
    // 不需要（也没有）requestPaint —— 写了会在 EKF 数据首帧触发 TypeError

    Text {
        id: noDataLabel
        visible: !root.valid
        text: "无 EKF 数据"
        font.pixelSize: 11
        color: Theme.textSecondary
    }

    Grid {
        id: cellGrid
        visible: root.valid
        columns: root.columns
        spacing: 6

        Repeater {
            model: root.cells
            Item {
                width: root.cellW; height: root.cellH + 12

                // 位号：显式 bit 字段优先，缺省按下标
                readonly property int bit:
                    typeof modelData.bit === "number" ? modelData.bit : index
                // 三态：-1/负数 mask = 无数据（灰），否则按位判定
                readonly property int state:
                    root.healthyMask < 0 ? 2
                    : ((root.healthyMask & (1 << bit)) !== 0 ? 0 : 1)

                Rectangle {
                    id: block
                    width: root.cellW; height: root.cellH
                    radius: 4
                    // 半透明底用 #AARRGGBB——QML color 不支持 rgba() 函数语法，
                    // 写 rgba() 运行时静默转换失败，色块直接画不出来
                    color: state === 0 ? "#2934D399"      // success 低透明底
                         : state === 1 ? "#33F87171"      // danger 低透明底
                         : "#2494A3B8"                    // 未知灰低透明底
                    border.width: 1
                    border.color: state === 0 ? Theme.success
                                : state === 1 ? Theme.danger
                                : Theme.border
                }
                Text {
                    anchors.centerIn: block
                    text: modelData.label
                    // 排版令牌（P-typeset）：原 9px 低于可读下限，caption 档
                    // 10px 起步且随大字档放大（强光可读）
                    font.pixelSize: Theme.fontCaption
                    color: state === 0 ? Theme.success
                         : state === 1 ? Theme.danger
                         : Theme.textSecondary
                }
            }
        }
    }
}
