import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// ============ 离线包（瓦片预下载）对话框 ============
// 把当前地图中心周边 radiusKm 范围、zoomMin..zoomMax 的瓦片
// 预下载进磁盘缓存。完成后该区域断网可浏览（根治空白块）。
// 下载中不关窗也能继续（最小化即可），关闭按钮只在空闲/完成后可点。
//
// 2026-12-14 自 main.qml 拆出（main.qml 巨石拆分第二批）。参数
//（半径/细节级别/图层/完成标记）仍归 main.qml 持久化，本组件经 host
// 读写；tileDownloader 是 C++ 上下文属性，直接可用。
Dialog {
    id: offlinePackDialog

    // main.qml 根对象：offlinePack* 参数、mapCenter* 与 touchMode
    property var host: null
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property real uiScale: host ? host.uiScale : 1.0

    anchors.centerIn: parent
    modal: true
    visible: false
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    padding: 16
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusCard
        border.width: 1
        border.color: Theme.borderStrong
    }

    ColumnLayout {
        implicitWidth: 360
        spacing: Theme.spaceMD

        Text { text: "离线地图包"
               font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
               Layout.fillWidth: true }
        Text {
            text: "将当前地图中心周边区域预下载到本地缓存，"
                  + "完成后断网也能正常浏览。下载时长取决于区域大小与网络。"
            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        // U10（2026-12-15）：TileDownloader 的瓦片地址硬编码高德（autonavi），
        // 与当前图源无关。不说清楚，用户会以为"下完包 Google 卫星也能离线"，
        // 断网后地图空白却找不到原因。
        Text {
            Layout.fillWidth: true
            visible: host && host.mapProvider !== "gaode"
            text: "当前图源为 " + (host ? host.mapSourceName : "") + "："
                  + "离线包只预下载高德（路网/卫星）瓦片，下完本图源断网仍会空白。"
                  + "需要离线看图请先把图源切回高德。"
            font.pixelSize: Theme.fontLabel
            color: Theme.warning
            wrapMode: Text.WordWrap
        }

        // 半径
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            Text { text: "覆盖半径"; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary }
            ActionButton {
                text: "−"; implicitHeight: offlinePackDialog.touchMode
                                         ? 44 : Math.round(24 * offlinePackDialog.uiScale)
                Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                enabled: !tileDownloader.downloading
                         && host && host.offlinePackRadiusKm > 1
                onClicked: { host.offlinePackDone = false; host.offlinePackRadiusKm-- }
            }
            Text {
                text: host ? host.offlinePackRadiusKm + " km" : ""
                font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
                Layout.preferredWidth: offlinePackDialog.touchMode
                                       ? 76 : Math.round(56 * offlinePackDialog.uiScale)
                horizontalAlignment: Text.AlignHCenter
            }
            ActionButton {
                text: "+"; implicitHeight: offlinePackDialog.touchMode
                                         ? 44 : Math.round(24 * offlinePackDialog.uiScale)
                Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                enabled: !tileDownloader.downloading
                         && host && host.offlinePackRadiusKm < 30
                onClicked: { host.offlinePackDone = false; host.offlinePackRadiusKm++ }
            }
            Item { Layout.fillWidth: true }
        }

        // 最大缩放级别（zoomMin 自动 = zoomMax-3）
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            Text { text: "细节级别"; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary }
            ActionButton {
                text: "−"; implicitHeight: offlinePackDialog.touchMode
                                         ? 44 : Math.round(24 * offlinePackDialog.uiScale)
                Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                enabled: !tileDownloader.downloading
                         && host && host.offlinePackZoomMax > 12
                onClicked: { host.offlinePackDone = false; host.offlinePackZoomMax-- }
            }
            Text {
                text: host ? "z " + host.offlinePackZoomMin + " – " + host.offlinePackZoomMax
                           : "z —"
                font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
                // "z 12 – 18" 9 字符 Consolas 在 1.4 档字号下需 ~90px
                Layout.preferredWidth: Math.round(70 * offlinePackDialog.uiScale)
                horizontalAlignment: Text.AlignHCenter
            }
            ActionButton {
                text: "+"; implicitHeight: offlinePackDialog.touchMode
                                         ? 44 : Math.round(24 * offlinePackDialog.uiScale)
                Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                enabled: !tileDownloader.downloading
                         && host && host.offlinePackZoomMax < 18
                onClicked: { host.offlinePackDone = false; host.offlinePackZoomMax++ }
            }
            Item { Layout.fillWidth: true }
        }

        // 图层选择
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceLG
            ThemeCheckBox {
                text: "高德路网"
                checked: host ? host.offlinePackRoadmap : false
                enabled: !tileDownloader.downloading
                onToggled: host.offlinePackRoadmap = checked
            }
            ThemeCheckBox {
                text: "高德卫星"
                checked: host ? host.offlinePackSatellite : false
                enabled: !tileDownloader.downloading
                onToggled: host.offlinePackSatellite = checked
            }
            Item { Layout.fillWidth: true }
        }

        // 预估 + 进度
        Text {
            Layout.fillWidth: true
            visible: !tileDownloader.downloading
            text: {
                if (!host) return ""
                var layers = (host.offlinePackRoadmap ? 1 : 0)
                             + (host.offlinePackSatellite ? 1 : 0)
                if (layers === 0) return "请至少选择一个图层"
                var n = tileDownloader.estimateCount(
                            host.mapCenterLat, host.mapCenterLon,
                            host.offlinePackZoomMin, host.offlinePackZoomMax,
                            host.offlinePackRadiusKm) * layers
                return "预计 " + n + " 张瓦片 · 约 "
                       + Math.round(n * 0.06) + " MB"
            }
            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ProgressBar {
                id: offlinePackBar
                Layout.fillWidth: true
                visible: tileDownloader.downloading
                from: 0; to: Math.max(1, tileDownloader.total)
                value: tileDownloader.done
            }
            Text {
                visible: tileDownloader.downloading
                text: tileDownloader.done + " / " + tileDownloader.total
                      + (tileDownloader.failed > 0
                         ? "（失败 " + tileDownloader.failed + "）" : "")
                font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
            }
            Text {
                visible: !tileDownloader.downloading
                         && host && host.offlinePackDone
                text: tileDownloader.failed > 0
                      ? "完成，" + tileDownloader.failed + " 张失败（可重跑补齐）"
                      : "离线包已就绪 — 该区域断网可浏览"
                font.pixelSize: Theme.fontLabel
                color: tileDownloader.failed > 0 ? Theme.warning : Theme.success
                Layout.fillWidth: true
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceMD
            Item { Layout.fillWidth: true }
            ActionButton {
                text: tileDownloader.downloading ? "取消" : "关闭"
                implicitHeight: 30
                Layout.preferredWidth: 88
                font.pixelSize: Theme.fontBody
                baseColor: Theme.border
                onClicked: {
                    if (tileDownloader.downloading) tileDownloader.cancel()
                    offlinePackDialog.close()
                }
            }
            ActionButton {
                text: tileDownloader.downloading ? "下载中…" : "开始下载"
                implicitHeight: 30
                Layout.preferredWidth: 110
                font.pixelSize: Theme.fontBody
                baseColor: Theme.accentDeep; pressedColor: Theme.accent
                enabled: !tileDownloader.downloading && host
                         && (host.offlinePackRoadmap || host.offlinePackSatellite)
                onClicked: {
                    host.offlinePackDone = false
                    tileDownloader.start(host.mapCenterLat, host.mapCenterLon,
                                         host.offlinePackZoomMin,
                                         host.offlinePackZoomMax,
                                         host.offlinePackRadiusKm,
                                         host.offlinePackRoadmap,
                                         host.offlinePackSatellite)
                }
            }
        }

        // 清空瓦片缓存：坏缓存（限流期被缓存的 200+错误页）在 PreferCache
        // 策略下命中即用、不重下，这是唯一的自愈入口。下载中禁用（clear 会打断
        // 进行中的缓存写入）。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "清空瓦片缓存"
                implicitHeight: 30
                Layout.preferredWidth: 130
                font.pixelSize: Theme.fontBody
                baseColor: Theme.dangerDeep; pressedColor: Theme.dangerDeepPressed
                enabled: !tileDownloader.downloading
                onClicked: {
                    tileDownloader.clearTileCache()
                    host.offlinePackDone = false
                }
            }
            Text {
                text: "修复地图局部空白（会清掉已缓存的全部瓦片）"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
        }
    }

    // 下载完成提示（隐式语法：Qt 5.12）
    Connections {
        target: tileDownloader
        onFinished: {
            if (!cancelled && offlinePackDialog.host)
                offlinePackDialog.host.offlinePackDone = true
        }
    }
}
