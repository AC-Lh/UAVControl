import QtQuick
import "."

// 任务管理器风格性能曲线卡：网格背景 + 曲线 + 渐变填充 + 当前值大字。
// 数据由外部注入（values/values2 为数字序列，旧→新，null 表示缺测断点）；本组件只负责绘制，
// 不关心业务字段。没有任何有效采样时显示"等待数据"空态，不伪造曲线。
Rectangle {
    id: root

    property string title: ""
    property var values: []
    property var values2: []
    property string legend1: ""
    property string legend2: ""
    property color lineColor: Theme.accent
    property color lineColor2: Theme.danger
    property real maxVal: 100
    property bool autoMax: false
    property string currentText: ""
    property string axisSuffix: "%"
    property string caption: ""
    property bool noData: true

    radius: Theme.radiusSm
    color: Theme.rowAlt
    border.color: Theme.lineSoft
    border.width: 1

    function hasNumbers(data) {
        if (!data)
            return false;
        for (var i = 0; i < data.length; i++) {
            var v = data[i];
            if (v !== null && v !== undefined && v !== "" && !isNaN(Number(v)))
                return true;
        }
        return false;
    }

    function refreshData() {
        root.noData = !root.hasNumbers(root.values) && !root.hasNumbers(root.values2);
        canvas.requestPaint();
    }

    Component.onCompleted: refreshData()
    onValuesChanged: refreshData()
    onValues2Changed: refreshData()
    onLineColorChanged: canvas.requestPaint()
    onLineColor2Changed: canvas.requestPaint()
    onMaxValChanged: canvas.requestPaint()
    onAutoMaxChanged: canvas.requestPaint()
    onCaptionChanged: canvas.requestPaint()

    // 量程取整到刻度友好值（网络速率自适应用）
    function niceMax(peak) {
        var v = Math.max(1, peak * 1.25);
        var mag = Math.pow(10, Math.floor(Math.log(v) / Math.LN10));
        var m = v / mag;
        var n = m <= 1 ? 1 : (m <= 2 ? 2 : (m <= 4 ? 4 : (m <= 8 ? 8 : 10)));
        return n * mag;
    }

    Text {
        id: titleText
        x: 10
        y: 8
        text: root.title
        color: Theme.textDim
        font.pixelSize: Theme.fontSmall
        font.weight: Font.DemiBold
    }

    Row {
        id: legendRow
        anchors.left: titleText.right
        anchors.leftMargin: 10
        anchors.verticalCenter: titleText.verticalCenter
        spacing: 5
        visible: root.legend1 !== ""

        Rectangle { width: 12; height: 2; color: root.lineColor; anchors.verticalCenter: parent.verticalCenter }
        Text { text: root.legend1; color: Theme.textMuted; font.pixelSize: Theme.fontMicro }
        Rectangle { visible: root.legend2 !== ""; width: 12; height: 2; color: root.lineColor2; anchors.verticalCenter: parent.verticalCenter }
        Text { visible: root.legend2 !== ""; text: root.legend2; color: Theme.textMuted; font.pixelSize: Theme.fontMicro }
    }

    Text {
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: titleText.verticalCenter
        text: root.currentText
        color: root.noData ? Theme.textMuted : Theme.text
        font.pixelSize: Theme.fontCardTitle
        font.bold: true
        font.family: Theme.fontMono
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        anchors.topMargin: 28
        anchors.bottomMargin: 6

        onPaint: {
            var ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            var left = 40;
            var top = 4;
            var right = 4;
            var bottom = 16;
            var pw = Math.max(1, width - left - right);
            var ph = Math.max(1, height - top - bottom);

            var peak = 0;
            if (root.autoMax) {
                for (var s = 0; s < root.values.length; s++)
                    peak = Math.max(peak, Number(root.values[s]) || 0);
                for (var s2 = 0; s2 < root.values2.length; s2++)
                    peak = Math.max(peak, Number(root.values2[s2]) || 0);
            }
            var scale = root.autoMax ? root.niceMax(peak) : root.maxVal;

            // 网格：横 4 条 + 竖 8 条
            ctx.font = Theme.fontMicro + "px " + Theme.fontMono;
            ctx.fillStyle = Theme.chartAxis;
            ctx.strokeStyle = Theme.chartGrid;
            ctx.lineWidth = 1;
            for (var gy = 0; gy <= 4; gy++) {
                var y = top + ph * gy / 4;
                ctx.beginPath();
                ctx.moveTo(left, y);
                ctx.lineTo(left + pw, y);
                ctx.stroke();
                var label = (scale * (4 - gy) / 4);
                label = label >= 1000 ? (label / 1000).toFixed(label >= 10000 ? 0 : 1) + "k" : label.toFixed(scale <= 10 ? 1 : 0);
                ctx.fillText(label + root.axisSuffix, 2, y + 3);
            }
            for (var gx = 0; gx <= 8; gx++) {
                var x = left + pw * gx / 8;
                ctx.beginPath();
                ctx.moveTo(x, top);
                ctx.lineTo(x, top + ph);
                ctx.stroke();
            }

            if (root.noData)
                return;

            // 绘制一条序列：null/非数字处断开，不跨缺口连线
            function plotSeries(data, color, withFill) {
                if (!data || data.length === 0)
                    return;
                var pts = [];
                function flush() {
                    if (pts.length >= 2) {
                        if (withFill) {
                            ctx.beginPath();
                            ctx.moveTo(pts[0].x, pts[0].y);
                            for (var a = 1; a < pts.length; a++)
                                ctx.lineTo(pts[a].x, pts[a].y);
                            ctx.lineTo(pts[pts.length - 1].x, top + ph);
                            ctx.lineTo(pts[0].x, top + ph);
                            ctx.closePath();
                            var grad = ctx.createLinearGradient(0, top, 0, top + ph);
                            grad.addColorStop(0, Qt.rgba(color.r, color.g, color.b, 0.32));
                            grad.addColorStop(1, Qt.rgba(color.r, color.g, color.b, 0.04));
                            ctx.fillStyle = grad;
                            ctx.fill();
                        }
                        ctx.beginPath();
                        ctx.moveTo(pts[0].x, pts[0].y);
                        for (var b = 1; b < pts.length; b++)
                            ctx.lineTo(pts[b].x, pts[b].y);
                        ctx.strokeStyle = color;
                        ctx.lineWidth = 2;
                        ctx.stroke();
                    } else if (pts.length === 1) {
                        ctx.beginPath();
                        ctx.arc(pts[0].x, pts[0].y, 2, 0, Math.PI * 2);
                        ctx.fillStyle = color;
                        ctx.fill();
                    }
                    pts = [];
                }
                for (var i = 0; i < data.length; i++) {
                    var raw = data[i];
                    if (raw === null || raw === undefined || raw === "" || isNaN(Number(raw))) {
                        flush();
                        continue;
                    }
                    var px = left + pw * i / Math.max(1, data.length - 1);
                    var py = top + ph - Math.max(0, Math.min(1, Number(raw) / scale)) * ph;
                    pts.push({ x: px, y: py });
                }
                flush();
            }

            plotSeries(root.values, root.lineColor, true);
            plotSeries(root.values2, root.lineColor2, false);

            if (root.caption !== "") {
                ctx.fillStyle = Theme.chartAxis;
                ctx.fillText(root.caption, left, height - 2);
            }
        }
    }

    Text {
        anchors.centerIn: canvas
        visible: root.noData
        text: "等待数据"
        color: Theme.textMuted
        font.pixelSize: Theme.fontSmall
    }
}
