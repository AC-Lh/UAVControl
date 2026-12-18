import QtQuick 2.12
import QtQuick.Layouts 1.12
import "../components"

// 链路页：数据链路遥测（2026-12-16 B2 自 main.qml 拆出至 views/）
//（2026-10-22 参考件 DroneLink.qml 移植 + 合规改造）。
// 数据源：RADIO_STATUS（本地/远端 RSSI 0~254、TX 缓冲、
// 噪声、接收错误、FEC 修复）+ MAVLink 链路状态。参考件
// 的 dBm/延迟/带宽/频段无数据源，一律不显示（真实状态
// 优先）；RSSI 归一算法与顶栏徽章同一真相（*100/254）。
// 2026-11-18 去滚动：单卡直挂直览。
// host 注入（main.qml 根对象）：vehicle 与恒单机链路聚合状态；
// videoStream / linkManager 是 C++ 上下文属性，组件内直用。
ColumnLayout {
    id: linkCol

    property var host: null
    readonly property var vehicle: host ? host.vehicle : null
    readonly property bool activeDroneOnline: host ? host.activeDroneOnline : false
    readonly property string activeDroneLink: host ? host.activeDroneLink : ""
    // 快照名用 mavlinkLinkList 而非 mavlinkLinks——LinkPanel 自有同名属性，
    // 同名快照会让 mavlinkLinks: mavlinkLinks 变成自引用绑定环（冒烟实测）
    readonly property var mavlinkLinkList: host ? host.mavlinkLinks : []

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: Theme.spaceMD

    LinkPanel {
        Layout.fillWidth: true
        radioValid: vehicle
                    ? vehicle.radioStatusValid : false
        rssiRaw: vehicle
                 ? vehicle.radioRssi : -1
        remoteRssiRaw: vehicle
                       ? vehicle.radioRemoteRssi : -1
        txbufPercent: vehicle
                      ? vehicle.radioTxBuffer : -1
        noiseRaw: vehicle
                  ? vehicle.radioNoise : -1
        rxErrors: vehicle
                  ? vehicle.radioRxErrors : 0
        fixedErrors: vehicle
                     ? vehicle.radioFixedErrors : 0
        linkUp: activeDroneOnline
        linkStateText: activeDroneLink
        // 多链路总览卡已随恒单机化删除（2026-11-12）
        // 链路统计（2026-12-03）：MAVLink 快照 + 图传指标
        mavlinkLinks: mavlinkLinkList
        videoStreaming: videoStream.streaming
        videoStatus: videoStream.statusText
        videoUrl: videoStream.sourceUrl
        videoTransport: videoStream.transport
        videoBitrateKbps: videoStream.bitrateKbps
        videoLossPct: videoStream.packetLossPercent
        videoJitterMs: videoStream.jitterMs
        videoDecodeFps: videoStream.decodeFps
        videoRtpActive: videoStream.rtpActive
        videoLatencyMeasuredMs: videoStream.latencyMs
        mavlinkRttMs: linkManager.rttMs
    }
}
