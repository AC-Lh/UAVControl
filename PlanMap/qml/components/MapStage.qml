import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 地图舞台（2026-12-14 自 main.qml 拆出，巨石拆分第九批）：
// 瓦片画面与自建引擎的显示层 / 手势（拖拽平移、PinchArea 缩放、双击） /
// 航点与测量点标记 / 飞机图标与跟随 / 引导点与 ROI 吸附圈 / 比例尺与指北 /
// 左侧工具列（图层、互换、全屏、测量、航线、RC 轴面板等）。
//
// 「地图状态」不在本组件：坐标系（mapX/mapY/mapZoom/mapRotation）、图层、
// 跟随、航线与测量模型、RC 轴配置全部在 main.qml 根对象（host），
// 因为视频舞台、顶栏、设置页与 C++ 侧都要读写；组件只是显示与手势入口。
// 换父（contentSwapped 时整块换到右栏第一行）写在 main.qml 实例化处。

Item {
    id: mapContainer

    // ---- 拆分注入（2026-12-14 第九批：自 main.qml 拆出）----
    // 地图状态与指针换算（mapX/mapY/mapZoom/mapRotation/mapLayer/followVehicle/
    // 航线与测量点模型/RC 轴面板/引导与 ROI 吸附等 68 个成员）全部挂在 main.qml
    // 根对象上；本组件不出现 main.qml 的 root id，一律经 host 读写。
    property var host: null
    // 换父目标（contentSwapped 时换到右栏第一行）写在 main.qml 实例化处——
    // rightTopArea / leftPanel 都是主文件 id，组件看不到。
    // 视图状态本地快照：host 注入前兜 false/1.0，注入后实时跟随。
    // 注意 contentSwapped / mapFullscreen 有写入（工具列切换按钮），
    // 写一律经 host.xxx = …，快照只读，避免双源。
    readonly property bool contentSwapped: host ? host.contentSwapped : false
    readonly property bool videoFullscreen: host ? host.videoFullscreen : false
    readonly property bool mapFullscreen: host ? host.mapFullscreen : false
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property real uiScale: host ? host.uiScale : 1.0
    // 航线模型（main.qml 的 ListModel id：missionModel，跨组件不可见）
    property var missionModelRef: null
    // 视频舞台实例 id（main.qml 的 videoContainer）：工具列的「全屏前瞬时归位」守卫
    property var videoStage: null

    // 退出收口（main.qml beginShutdown 调用）：三个 Timer 随本组件迁出主文件，
    // 跨文件 id 不可见 —— 由组件自己停，禁止在 main.qml 里写裸 id。
    function stopTransientTimers() {
        mapClickTimer.stop()
        lineRepaintTimer.stop()
        stickTimer.stop()
    }

    visible: !videoFullscreen || !contentSwapped
    anchors.fill: parent
    clip: true

    // ============ 手势层：捏合 + 平移 / 缩放 / 单击取点 ============
    // 声明顺序很关键：手势层必须在旋转层与标记层之前（z 序更低），
    // 否则它会盖住标记，航点根本点不中 —— 原来就是反的，标记形同装饰。
    // PinchArea 包住 MouseArea：双指捏合/平移/拧转归 PinchArea，
    // 单指与鼠标事件穿透给 MouseArea（QGC 手势语义）。
    PinchArea {
        id: mapPinch
        anchors.fill: parent
        // 捏合缩放走整数步进（瓦片引擎按整数 zoom 铺网格）：累积 log2
        // 步差，跨过 0.8 档走一次锚定缩放 —— 0.8 是"跟手"与"抖动"折中。
        property real zoomAccum: 0
        onPinchStarted: {
            zoomAccum = 0
            // 双指上手 = 进入手势浏览，退出跟随（同拖图语义）
            if (host.followVehicle) host.followVehicle = false
        }
        onPinchUpdated: {
            // 1) 双指平移：屏幕向量按 mapRotation 反旋转回地图空间
            var pdx = pinch.center.x - pinch.previousCenter.x
            var pdy = pinch.center.y - pinch.previousCenter.y
            if (pdx !== 0 || pdy !== 0) {
                if (host.followVehicle) host.followVehicle = false
                var pth = host.mapRotation * Math.PI / 180.0
                var pc = Math.cos(pth), ps = Math.sin(pth)
                var pmdx = pdx * pc + pdy * ps
                var pmdy = -pdx * ps + pdy * pc
                mapCenterLon = pixelXToLng(lngToPixelX(mapCenterLon, mapZoom) - pmdx, mapZoom)
                mapCenterLat = pixelYToLat(latToPixelY(mapCenterLat, mapZoom) - pmdy, mapZoom)
            }
            // 2) 拧转旋转：手动拧图退出"跟随机头"（互斥语义同拖图退出跟随）
            var dRot = pinch.rotation - pinch.previousRotation
            if (Math.abs(dRot) > 0.05) {
                if (host.mapLockHeading) host.mapLockHeading = false
                host.mapRotation = host.normAngle(host.mapRotation + dRot)
            }
            // 3) 捏合缩放：锚定双指中点，整数步进
            if (pinch.previousScale > 0)
                zoomAccum += Math.log2(pinch.scale / pinch.previousScale)
            if (Math.abs(zoomAccum) >= 0.8) {
                var step = zoomAccum > 0 ? 1 : -1
                zoomAccum -= step
                host.zoomAtScreenPoint(host.mapZoom + step,
                                       pinch.center.x, pinch.center.y)
            }
        }

        MouseArea {
            id: mapInput
            anchors.fill: parent
            hoverEnabled: true
            // EF-05：左键取点/拖拽，右键弹上下文菜单
            acceptedButtons: Qt.LeftButton | Qt.RightButton

            // 单击与拖拽靠位移阈值区分。没有阈值的话手一抖就成了平移，
            // 永远点不出航点；反过来，阈值太大又会让小幅平移失效。
            readonly property int clickSlop: 4
            property real pressX: 0
            property real pressY: 0
            property bool dragMoved: false
            property real dragStartCenterLon: 0
            property real dragStartCenterLat: 0
            // 单击延时派发（双击缩放与单击取点区分，QGC 同款）：单击
            // 松手先挂起 260ms，双击到达则取消 —— 否则双击缩放会连出
            // 两个航点。取点有 260ms 延迟，远低于可感知操作阈值。
            property point pendingClick: Qt.point(0, 0)
            Timer {
                id: mapClickTimer
                interval: 260
                repeat: false
                onTriggered: {
                    if (host.measureMode) {
                        // 测距取点必须落 WGS84（与航线模型同一基准语义）
                        var mw = host.containerToWgsPoint(mapInput.pendingClick.x,
                                                         mapInput.pendingClick.y)
                        host.addMeasurePointAt(mw[0], mw[1])
                    } else if (host.guidedClickMode) {
                        // 指点飞行取点：同样必须落 WGS84（位置目标报文
                        // 是 WGS84 坐标系，喂瓦片基准会偏数百米）
                        var gw = host.containerToWgsPoint(mapInput.pendingClick.x,
                                                         mapInput.pendingClick.y)
                        host.guidedClickMode = false
                        host.requestGuidedTarget(gw[0], gw[1])
                    } else if (host.roiPickMode) {
                        var rw = host.containerToWgsPoint(mapInput.pendingClick.x,
                                                         mapInput.pendingClick.y)
                        host.roiPickMode = false
                        host.requestRoiPoint(rw[0], rw[1])
                    } else if (host.waypointEditMode) {
                        // 取点必须落 WGS84：missionModelRef 要上传给飞控
                        var aw = host.containerToWgsPoint(mapInput.pendingClick.x,
                                                         mapInput.pendingClick.y)
                        host.addWaypointAt(aw[0], aw[1])
                    } else
                        host.selectedWaypoint = -1    // 空白处单击 = 取消选中
                }
            }

            onPressed: {
                if (mouse.button === Qt.RightButton) {
                    pressX = mouse.x; pressY = mouse.y
                    dragMoved = false
                    return
                }
                pressX = mouse.x; pressY = mouse.y
                dragMoved = false
                dragStartCenterLon = mapCenterLon
                dragStartCenterLat = mapCenterLat
            }
            onPositionChanged: {
                if (mouse.buttons & Qt.RightButton) return
                // 容器像素 → 真实坐标（WGS84）：坐标读数与后续取点都必须是
                // 真实基准，不能把瓦片空间的经纬度露给业务层
                var cw = host.containerToWgsPoint(mouse.x, mouse.y)
                cursorLat = cw[0]
                cursorLon = cw[1]
                if (!pressed) return
                if (!dragMoved && (Math.abs(mouse.x - pressX) > clickSlop
                                || Math.abs(mouse.y - pressY) > clickSlop)) {
                    dragMoved = true
                    // 手动拖图 = 用户要自由浏览，立即退出跟随（按钮态同步回落）
                    if (host.followVehicle) host.followVehicle = false
                }
                if (!dragMoved) return
                // 平移向量按 mapRotation 反旋转回地图空间：旋转态下拖图
                // 依然"1:1 跟手"（屏幕位移 = 地图位移的刚体旋转）
                var dth = host.mapRotation * Math.PI / 180.0
                var dc = Math.cos(dth), ds = Math.sin(dth)
                var mdx = (mouse.x - pressX) * dc + (mouse.y - pressY) * ds
                var mdy = -(mouse.x - pressX) * ds + (mouse.y - pressY) * dc
                mapCenterLon = pixelXToLng(lngToPixelX(dragStartCenterLon, mapZoom) - mdx, mapZoom)
                mapCenterLat = pixelYToLat(latToPixelY(dragStartCenterLat, mapZoom) - mdy, mapZoom)
            }
            onReleased: {
                if (mouse.button === Qt.RightButton) {
                    var rw = host.containerToWgsPoint(mouse.x, mouse.y)
                    mapContextMenu.showAt(mouse.x, mouse.y, rw[0], rw[1])
                    return
                }
                if (dragMoved) return
                pendingClick = Qt.point(mouse.x, mouse.y)
                mapClickTimer.restart()
            }
            onDoubleClicked: {
                if (mouse.button === Qt.RightButton) return
                mapClickTimer.stop()   // 双击到达，取消挂起的单击取点
                host.zoomAtScreenPoint(mapZoom + 1, mouse.x, mouse.y)
            }
            onWheel: {
                // 注意：onWheel 的作用域里没有 `mouse`，形参是 `wheel`。
                // 原代码写 mouse.x / mouse.y 是未定义引用，导致「以光标为锚点缩放」
                // 从未真正生效（缩放锚点落在 undefined）。这类错误只在用户滚动滚轮时
                // 才报出来，静态检查看不见。
                var delta = wheel.angleDelta.y > 0 ? 1 : -1
                host.zoomAtScreenPoint(mapZoom + delta, wheel.x, wheel.y)
                var aw = host.containerToWgsPoint(wheel.x, wheel.y)
                cursorLat = aw[0]; cursorLon = aw[1]
            }
        }

        // EF-05：地图右键上下文菜单已拆入 components/MapContextMenu.qml
        //（2026-12-14）：定位点与 showAt 留在组件内，动作回调 host。
        MapContextMenu {
            id: mapContextMenu
            // 本组件根属性就叫 host，`host: host` 的 RHS 解析到子对象自身
            //（自引用绑定环）；必须限定到根 id。
            host: mapContainer.host
        }
    }

    // ============ 旋转层（瓦片 + 航线画布，QGC 式地图旋转）============
    // 瓦片层与航线画布整体挂在 mapRotation 下（绕中心刚体旋转）；标记层
    // 不进来——标记 x/y 由 mapPoint 内嵌旋转矩阵直接算屏幕坐标，避免
    // 大批量 Item 变换。容器边长取视口对角线 + 余量：任何旋转角下四角
    // 都被瓦片覆盖；超出视口的瓦片由 delegate 的 inView 门控不请求。
    Item {
        id: mapRotator
        x: (mapContainer.width - width) / 2
        y: (mapContainer.height - height) / 2
        width: Math.ceil(Math.sqrt(mapContainer.width * mapContainer.width
                                   + mapContainer.height * mapContainer.height)) + 64
        height: width
        rotation: host.mapRotation
        transformOrigin: Item.Center
        // 回正动画只用于"指北复位"（状态切换 ≤240ms 预算）；跟随机头时
        // 航向 5Hz 连续小幅更新，动画反而滞后遥测 —— 按模式关断。
        Behavior on rotation {
            enabled: !host.mapLockHeading && !Theme.reduceMotion
            NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
        }

    // ============ 瓦片层：固定网格 + 整数键 ============
    // 原实现的 model 是 JS 数组绑定、经 getTileParams() 读到 mapCenterLat/Lon，
    // 于是**每次鼠标移动**都生成新数组 → 整个 model 重置 → 全部 delegate 销毁重建
    // → 所有 Image 重新请求。1600×900 视口约 42 个 delegate、约 10 MB 纹理 churn。
    //
    // 改为：model 只依赖整数属性 tx0/ty0/nx/ny —— 它们只在平移跨过 256px 瓦片边界时
    // 才变化。于是平移过程中只有 delegate 的 x/y 重新求值，model 不重建。
    //
    // 注意边界情形：跨过瓦片边界时 tx0 会 +1，所有 delegate 的 realTx 随之改变，
    // source 会整体重解析一次。但那时用到的 URL 绝大多数已在 QQuickPixmapCache 里，
    // 是缓存命中而非重新下载。收益在于：这件事从「每次鼠标移动」降到「每 256px 一次」。
    Item {
        id: tileLayer
        anchors.fill: parent
        clip: true

        readonly property int  maxN: Math.pow(2, mapZoom)
        readonly property real cxPx: lngToPixelX(mapCenterLon, mapZoom)
        readonly property real cyPx: latToPixelY(mapCenterLat, mapZoom)
        // 四周各多铺 1 块，避免一跨边界就露白边
        readonly property int  tx0:  Math.floor((cxPx - width  / 2) / tileSize) - 1
        readonly property int  ty0:  Math.floor((cyPx - height / 2) / tileSize) - 1
        // 视口跨瓦片边界 = 重新铺瓦片：失败计数语义是"当前视野内"，
        // 此时清零重统计（否则滑出视野的失败会让角标永久停留）
        onTx0Changed: host.tileFailCount = 0
        onTy0Changed: host.tileFailCount = 0
        onNxChanged: host.tileFailCount = 0
        onNyChanged: host.tileFailCount = 0   // 原缺：竖向 resize 跨瓦片边界不重置，与横向不对称
        readonly property int  nx:   Math.ceil(width  / tileSize) + 3
        readonly property int  ny:   Math.ceil(height / tileSize) + 3

        Repeater {
            // 整数 model：不会因平移而重建
            model: tileLayer.nx * tileLayer.ny

            delegate: Image {
                id: img
                // Qt 5.12 没有 required property（5.15+ 才有），用隐式 index 反算瓦片坐标
                readonly property int tx: tileLayer.tx0 + (index % tileLayer.nx)
                readonly property int ty: tileLayer.ty0 + Math.floor(index / tileLayer.nx)
                // 注意必须限定 tileLayer. —— QML 作用域只含「本对象 + 组件根对象 + 全局 id」，
                // 不含中间祖先（tileLayer 是祖先）。漏了限定就会 ReferenceError。
                readonly property int realTx: ((tx % tileLayer.maxN) + tileLayer.maxN) % tileLayer.maxN
                // 世界之外的行（极区之外）不请求：置空 source，而不是只改 visible ——
                // 不可见的 Image 仍会发起请求并污染 QQuickPixmapCache。
                // 这同时修掉了原来 realTy 被钳制导致顶行瓦片重复平铺的问题。
                readonly property bool inWorld: ty >= 0 && ty < tileLayer.maxN
                // 旋转层覆盖门控：瓦片中心偏移经 mapRotation 正旋转得屏幕
                // 偏移，落在视口外（含 1 块余量）的瓦片不请求 —— 旋转层
                // 尺寸是视口对角线，无门控时请求量约为视口的 2.3 倍。
                readonly property real _ox: tx * tileSize - tileLayer.cxPx + tileSize / 2
                readonly property real _oy: ty * tileSize - tileLayer.cyPx + tileSize / 2
                readonly property bool inView: {
                    var vth = host.mapRotation * Math.PI / 180.0
                    var vc = Math.cos(vth), vs = Math.sin(vth)
                    var vsx = _ox * vc - _oy * vs
                    var vsy = _ox * vs + _oy * vc
                    return Math.abs(vsx) < mapContainer.width / 2 + tileSize
                        && Math.abs(vsy) < mapContainer.height / 2 + tileSize
                }
                // 加载失败重试（F-修复）：Image onError 后不会自动重发，
                // 未缓存瓦片的瞬时网络故障会一直空白到 delegate 重建。
                // 重试 = 置空 source 再还原（强制重新请求），最多 2 次。
                // 2026-11-10 修：重试必须走声明绑定 —— 原实现直接给
                // img.source 赋值，命令式赋值会永久打断 source 绑定，
                // 某图源整屏失败后切回别的源，delegate 不再跟随 tileUrl
                // （地图空白、失败角标停在旧值）。retrying 参与 source
                // 绑定：true → 置空丢掉错误态，false → 重新求值发请求。
                property int retryCount: 0
                property bool retrying: false
                // 同一瓦片多次重试只计一次失败：角标文案是"块瓦片"，
                // 不能按请求次数虚增
                property bool failCounted: false
                onTileUrlChanged: {
                    retryCount = 0
                    failCounted = false
                }
                // URL 经 tileSourceUrl（多底图源单一真相，2026-11-05）：
                // 高德路网/卫星 GCJ-02、OSM WGS84，瓦片坐标已在各自基准空间。
                readonly property string tileUrl: host.tileSourceUrl(realTx, ty, mapZoom)

                width: tileSize; height: tileSize
                x: tx * tileSize - tileLayer.cxPx + tileLayer.width  / 2
                y: ty * tileSize - tileLayer.cyPx + tileLayer.height / 2

                // URL 里绝不能含 cache-buster，否则会直接废掉 QQuickPixmapCache 的复用
                source: (!inWorld || !inView || retrying) ? "" : tileUrl

                asynchronous: true
                cache: true
                smooth: false
                fillMode: Image.Stretch

                onStatusChanged: {
                    if (status === Image.Error) {
                        if (!failCounted) {
                            failCounted = true
                            host.tileFailCount++
                        }
                        if (retryCount < 2) {
                            retryCount++
                            retryTimer.interval = 800 * retryCount
                            retryTimer.restart()
                        }
                    } else if (status === Image.Ready) {
                        retryCount = 0
                        failCounted = false
                    }
                }
                Timer {
                    id: retryTimer
                    repeat: false
                    onTriggered: {
                        img.retrying = true
                        retryRestoreTimer.restart()
                    }
                }
                // 置空只是一瞬间：下一拍放开，绑定重新求值 tileUrl 发请求
                Timer {
                    id: retryRestoreTimer
                    interval: 60
                    repeat: false
                    onTriggered: img.retrying = false
                }
            }
        }
    }

    // ============ 航线（画在标记之下；挂在旋转层内）============
    // 画布坐标系是"未旋转的地图空间"（mapPointUnrotated），旋转由容器
    // mapRotator 的 rotation 变换承担 —— 画布内容不得再叠一次旋转。
    Canvas {
        id: lineCanvas
        anchors.fill: parent
        // 航线/轨迹斜线抗锯齿（Canvas 默认关闭）：30fps 封顶下 CPU 成本
        // 可控；不开时 2px 内线在斜段呈明显阶梯（卫星影像上尤其扎眼）
        antialiasing: true

        property int _trigger: 0
        Connections {
            target: host
            // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
            onMapCenterLatChanged:    lineCanvas._trigger++
            onMapCenterLonChanged:    lineCanvas._trigger++
            onMapZoomChanged:         lineCanvas._trigger++
            onMissionRevisionChanged: lineCanvas._trigger++
            // 飞控任务线（2026-10-31 双线；他机航线层已随恒单机化删除）。
            // handler 必须写 onFcRouteRevChanged 形式（去下划线、首字母
            // 大写）——"on_ 下划线保留 + 后续大写"的拼写在 Qt 5.12 加载
            // 即失败（qmlscene 实证 non-existent property，命名归一化对
            // 下划线开头属性不稳定，见 AGENTS 第 6 节）
            onFcRouteRevChanged:     lineCanvas._trigger++
            // 测距工具（QGC 式）：加点/清点经 measureRev 驱动重绘
            onMeasureRevChanged:     lineCanvas._trigger++
            // 切机沿（评审中-1）：轨迹画的是当前机 flightTrail，切机后
            // 若新机 trail 为空且不再变化，旧机轨迹会无限期残留并被误读
            // 为当前机轨迹——切机必须触发一次重绘清场
            onVehicleChanged:         lineCanvas._trigger++
        }
        // 飞行轨迹：飞机位置历史沿（解锁沿自动清空，VehicleState 维护）
        Connections {
            target: host.vehicle
            ignoreUnknownSignals: true
            onTrailChanged: lineCanvas._trigger++
        }

        // 合并重绘：平移/缩放时视口变化是高频的，但整屏 Canvas 重新栅格化 + 纹理上传
        // 很贵（1600×900 约 2-4ms CPU + 约 3.8MB 上传；若按 60Hz 顶着就是 228MB/s）。
        // 这里用 33ms 单次定时器把重绘频率封顶到约 30fps。
        Timer {
            id: lineRepaintTimer
            interval: 33
            repeat: false
            onTriggered: {
                // 无内容不重绘（S-34）：空画布 30fps 重栅格化 + 纹理上传
                // 是纯开销（画布按视口对角线分配，面积约为视口 2.5 倍）
                var trail = host.vehicle ? host.vehicle.flightTrail : null
                var hasTrail = trail && trail.length > 1
                if (hasTrail || missionModelRef.count >= 2
                        || host.measureRev > 0 || host.fcRouteRev > 0
                        || (host.vehicle && host.vehicle.positionValid))
                    lineCanvas.requestPaint()
            }
        }
        on_TriggerChanged: lineRepaintTimer.restart()

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            // ---- 飞行轨迹（末端衔接机位，2026-10-29 完善）----
            // 先画轨迹再画航线：航线是"计划"，视觉层级在已飞事实之上。
            // 橙色单层 3px（2026-11-11 用户决策：双层描边退役——双层
            // 当初为压卫星影像可读性引入，实测单层 3px 圆角圆帽在卫星
            // 底图上同样清晰，且多线同屏时无黑边更简洁，颜色即身份）。
            // 末端补一点连到当前机实时位置：最后一个 trail 采样点与
            // 当前位之间隔着一个采样周期（~250ms）的位移，不补则飞行中
            // 轨迹总"断"在机标后方一截。
            var trail = (host.vehicle && host.vehicle.flightTrail)
                        ? host.vehicle.flightTrail : []
            var trailPts = []
            for (var t = 0; t < trail.length; ++t) {
                var tp = trail[t]
                // WGS84 → 瓦片基准 → 画布像素（mapPointUnrotated 一步到位；
                // 画布在旋转层内，禁止用带旋转的 mapPoint 双重旋转）
                var tpp = host.mapPointUnrotated(tp.lat, tp.lon)
                trailPts.push(tpp)
            }
            if (host.vehicle && host.vehicle.positionValid) {
                trailPts.push(host.mapPointUnrotated(host.vehicle.lat, host.vehicle.lon))
            }
            if (trailPts.length > 1) {
                ctx.lineJoin = "round"
                ctx.lineCap = "round"
                ctx.beginPath()
                for (var p = 0; p < trailPts.length; ++p) {
                    if (p === 0) ctx.moveTo(trailPts[p][0], trailPts[p][1])
                    else ctx.lineTo(trailPts[p][0], trailPts[p][1])
                }
                ctx.strokeStyle = Theme.trackOrange
                ctx.lineWidth = 3
                ctx.stroke()
            }

            // ---- 规划航线（单层纯色）----
            // 2026-11-11 用户决策：双层描边（2026-10-27 选型）退役——
            // 航线/轨迹全线单层纯色，颜色即身份，去黑边保持简洁。
            // 他机草稿/飞控任务线已随恒单机化删除（2026-11-12）。

            // ---- 飞控任务线（绿实线 = 上次上传/下载时刻的飞控实况）----
            // 画在草稿线之下：两线重合时只见草稿蓝线（= 一致），草稿
            // 再编辑后蓝线移走，绿线原位露出 = "未上传的修改"一目了然。
            if (host._fcRoute.length > 1) {
                ctx.lineJoin = "round"
                ctx.lineCap = "round"
                ctx.beginPath()
                for (var f = 0; f < host._fcRoute.length; ++f) {
                    var fw = host._fcRoute[f]
                    var fpp = host.mapPointUnrotated(fw.lat, fw.lon)
                    if (f === 0) ctx.moveTo(fpp[0], fpp[1])
                    else ctx.lineTo(fpp[0], fpp[1])
                }
                ctx.strokeStyle = Theme.success
                ctx.lineWidth = 3
                ctx.stroke()
            }

            // ---- 测距工具（QGC 式，画在任务线之前、早退之上）----
            // 琥珀虚线 + 白描边顶点 + 段标注（距离 + 真北方位角）。
            // 虚线 = "分析叠加，不是任务线"（2026-11-11 航线全线实线化
            // 后，虚线是测距独有语义）。标注白字加暗晕，压任意底图可读。
            // 必须在 mission 早退之前：无任务（count<2）时测距线照画。
            var mrev = host.measureRev
            if (host.measurePoints.length > 0) {
                ctx.lineJoin = "round"
                ctx.lineCap = "round"
                ctx.setLineDash([8, 5])
                ctx.beginPath()
                var mpts = []
                for (var mi = 0; mi < host.measurePoints.length; ++mi) {
                    var mp0 = host.measurePoints[mi]
                    var mpx = host.mapPointUnrotated(mp0.lat, mp0.lon)
                    mpts.push(mpx)
                    if (mi === 0) ctx.moveTo(mpx[0], mpx[1]); else ctx.lineTo(mpx[0], mpx[1])
                }
                ctx.strokeStyle = Theme.mapRouteEdge
                ctx.lineWidth = 5
                ctx.stroke()
                ctx.strokeStyle = Theme.warning
                ctx.lineWidth = 2
                ctx.stroke()
                ctx.setLineDash([])
                for (var vi = 0; vi < mpts.length; ++vi) {
                    ctx.beginPath()
                    ctx.arc(mpts[vi][0], mpts[vi][1], 4, 0, 2 * Math.PI)
                    ctx.fillStyle = Theme.warning
                    ctx.fill()
                    ctx.lineWidth = 2
                    ctx.strokeStyle = Theme.markerWhite
                    ctx.stroke()
                }
                ctx.font = "bold " + Theme.fontLabel + "px " + Theme.fontFamilyMono
                ctx.textAlign = "center"
                for (var si = 1; si < mpts.length; ++si) {
                    var ma = host.measurePoints[si - 1]
                    var mb = host.measurePoints[si]
                    var segBear = Math.round(host.bearingDeg(ma.lat, ma.lon, mb.lat, mb.lon))
                    var label = host.fmtDistance(
                                    host.distanceM(ma.lat, ma.lon, mb.lat, mb.lon))
                                + " " + ("00" + segBear).slice(-3) + "°"
                    var lx = (mpts[si - 1][0] + mpts[si][0]) / 2
                    var ly = (mpts[si - 1][1] + mpts[si][1]) / 2 - 10
                    ctx.lineWidth = 3
                    ctx.strokeStyle = "#CC000000"
                    ctx.strokeText(label, lx, ly)
                    ctx.fillStyle = Theme.overlayText
                    ctx.fillText(label, lx, ly)
                }
            }

            if (missionModelRef.count < 2) return
            ctx.lineJoin = "round"
            ctx.lineCap = "round"
            ctx.beginPath()
            for (var i = 0; i < missionModelRef.count; ++i) {
                var m = missionModelRef.get(i)
                var mp = host.mapPointUnrotated(m.lat, m.lon)
                if (i === 0) ctx.moveTo(mp[0], mp[1]); else ctx.lineTo(mp[0], mp[1])
            }
            ctx.strokeStyle = Theme.mapRoute
            ctx.lineWidth = 3
            ctx.stroke()
        }
    }
    }   // mapRotator 闭合（旋转层：tileLayer + lineCanvas）

    // ============ 航点标记（最上层，可点选 / 可拖动）============
    Repeater {
        model: missionModelRef
        delegate: Item {
            id: wpItem
            // -width/2 让标记的"中心"落在经纬度对应的像素点上。
            // 拖拽换算依赖这一点（cursor 容器坐标 = wpItem.x + mouse.x，
            // 且该点即标记中心），两边必须一致，否则拖起来会漂。
            // 坐标是 WGS84，投影时经 mapX/mapY 转换到瓦片空间（GCJ-02）
            x: host.mapX(model.lat, model.lon) - width / 2
            y: host.mapY(model.lat, model.lon) - height / 2
            width: 26; height: 26
            z: wpMouse.pressed ? 100 : 10

            // 选中环
            Rectangle {
                anchors.centerIn: parent
                width: 26; height: 26; radius: 13
                color: "transparent"
                border.width: 2
                border.color: Theme.warning
                visible: host.selectedWaypoint === model.seq
            }
            // 标记本体。2px 白环是必需的：地图影像底色任意，
            // 没有白环的标记在亮影像或暗影像上都会糊掉。
            Rectangle {
                anchors.centerIn: parent
                width: 16; height: 16
                radius: host.markerRadius(model.cmd)
                color: Theme.markerBlue
                border.width: 2
                border.color: Theme.markerWhite
            }
            // 序号：MAVLink 的 seq 是任务项标识，必须能和上传的航线对上号
            Text {
                anchors.centerIn: parent
                text: model.seq
                font.pixelSize: Theme.fontMapPin
                font.bold: true
                color: Theme.markerWhite
            }
            MouseArea {
                id: wpMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor

                property bool moved: false
                property real pressX: 0
                property real pressY: 0

                onPressed: {
                    host.selectedWaypoint = model.seq
                    pressX = mouse.x; pressY = mouse.y
                    moved = false
                }
                onPositionChanged: {
                    if (!pressed) return
                    if (!moved
                            && (Math.abs(mouse.x - pressX) > 2
                                || Math.abs(mouse.y - pressY) > 2)) {
                        moved = true
                        // 一次拖拽只记一个快照（首次越阈、模型尚未改写前）
                        host.pushMissionUndo()
                    }
                    if (!moved) return
                    // 把光标位置换算成经纬度写回模型，而**不是**直接改标记的 x/y。
                    // 直接改 x/y 会破坏"标记位置 ← 模型"的绑定，之后再平移地图，
                    // 这个标记就原地不动了 —— 这类 bug 要等下次平移才暴露，很难查。
                    // 模型存 WGS84：容器像素先反解瓦片空间再回 WGS84
                    var dw = host.containerToWgsPoint(wpItem.x + mouse.x,
                                                      wpItem.y + mouse.y)
                    missionModelRef.setProperty(index, "lon", dw[1])
                    missionModelRef.setProperty(index, "lat", dw[0])
                    // 拖动过程中不自增 missionRevision（S-33）：航点表
                    // "距上一点"列依赖它，逐鼠标事件自增会让整表委托重算
                }
                onReleased: {
                    // 拖拽结束统一刷新一次航线相关派生值（总长/逐段距离）
                    if (moved)
                        host.missionRevision++
                }
            }

            // 读屏可达（P1 评审修复）：地图标记此前是哑元素。提供语义描述
            // （序号/选中态/可拖动）；不加入 Tab 序——空间定位类交互无法
            // 用线性焦点流替代，读屏用户经航线列表页签完成同等编辑。
            Accessible.role: Accessible.Graphic
            Accessible.name: "航点 " + model.seq
                             + (host.selectedWaypoint === model.seq ? "，已选中" : "")
                             + "，按住可拖动调整位置"
        }
    }

    // ============ Home 标记（返航锚点）============
    // 位置来自 HOME_POSITION（C++ 映射到 host.homeLat/homeLon）。
    // 返航方向的空间锚点（roadmap S4）：绿色 H 区分航点蓝。
    // z 取 15：航点(10)之上、飞机(20)之下。
    Item {
        id: homeMarker
        visible: host.homeValid && host.activeDroneOnline
        width: 26; height: 26
        z: 15

        x: host.mapX(host.homeLat, host.homeLon) - width / 2
        y: host.mapY(host.homeLat, host.homeLon) - height / 2

        Rectangle {
            anchors.centerIn: parent
            width: 16; height: 16
            radius: 8
            color: Theme.success
            border.width: 2
            border.color: Theme.markerWhite
        }
        Text {
            anchors.centerIn: parent
            text: "H"
            font.pixelSize: Theme.fontMapPin
            font.bold: true
            color: Theme.markerWhite
        }
    }

    // ---- 摇杆控制（2026-11-28 虚拟摇杆；2026-11-30 遥控器接入）----
    // 地图右下角浮层：默认收起为按钮，展开后两盘（左 = 油门/偏航，
    // 右 = 俯仰/横滚）。**两条输入源共用同一个 10Hz 发送器**
    //（见本块底部 stickTimer），避免两路 MANUAL_CONTROL 互相覆盖：
    //   · 虚拟摇杆：鼠标拖拽，松手回中（油门中位 = 悬停，比保持杆量安全）
    //   · 遥控器/手柄：XInput 或 WinMM 摇杆（RC 发射机 USB 摇杆模式），
    //     enabled 且杆量离开中位时接管，两盘转实时回显、鼠标拖拽停用
    // 下发仍是 MANUAL_CONTROL：ArduPilot 把它转成 RC 通道覆盖，只在
    // STABILIZE/ALT_HOLD/LOITER/POSHOLD 等读 RC 的模式生效（GUIDED/AUTO
    // 直接忽略）——提示语由 C++ manualControlHint 给。
    Item {
        id: joystickHost
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Theme.spaceSM
        z: 60
        width: host.joystickPanelOpen ? joystickPanel.width : joystickToggle.width
        height: host.joystickPanelOpen ? joystickPanel.height : joystickToggle.height

        MapToolButton {
            id: joystickToggle
            visible: !host.joystickPanelOpen
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "⊹"
            toolTip: "摇杆控制 — 虚拟摇杆 / 遥控器，需 定高/悬停/自稳 等 RC 模式（GUIDED 下飞控忽略）"
            onClicked: host.joystickPanelOpen = true
        }

        Rectangle {
            id: joystickPanel
            visible: host.joystickPanelOpen
            width: Math.round(268 * Theme.screenScale)
            height: panelColumn.implicitHeight + 2 * Theme.spaceSM
            color: Theme.overlayDark
            radius: Theme.radiusCard
            border.width: 1
            border.color: Theme.borderStrong

            Column {
                id: panelColumn
                anchors.centerIn: parent
                width: parent.width - 2 * Theme.spaceSM
                spacing: Theme.spaceSM

                Row {
                    width: parent.width
                    spacing: Theme.spaceSM
                    Text {
                        text: "摇杆控制"
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: true
                        color: Theme.overlayForeground
                        width: parent.width - closeStickButton.width
                               - Theme.spaceSM
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    ActionButton {
                        id: closeStickButton
                        text: "收起"
                        implicitHeight: 26
                        width: 56
                        font.pixelSize: Theme.fontCaption
                        baseColor: Theme.border
                        onClicked: {
                            host.joystickPanelOpen = false
                            host.joystickEnabled = false
                            rcInput.enabled = false
                            host.rcAxisPanelOpen = false
                            resetPads()
                            releaseSticks()
                        }
                    }
                }

                ActionButton {
                    width: parent.width
                    text: host.joystickEnabled ? "摇杆已启用 — 点击停用"
                                               : "启用摇杆"
                    implicitHeight: 28
                    font.pixelSize: Theme.fontBody
                    baseColor: host.joystickEnabled ? Theme.cautionDeep
                                                    : Theme.border
                    pressedColor: host.joystickEnabled
                                  ? Theme.cautionDeepPressed
                                  : Theme.surfacePressed
                    enabled: host.joystickEnabled
                             || guidedControl.manualControlAllowed
                    onClicked: {
                        host.joystickEnabled = !host.joystickEnabled
                        if (!host.joystickEnabled) releaseSticks()
                    }
                }

                // ---- 遥控器 / 手柄（2026-11-30）----
                // 与虚拟摇杆共用同一个发送器：启用且有杆量时接管，摇杆盘
                // 只做回显。「轴映射」是低频校准（换发射机才动），默认收起。
                Row {
                    width: parent.width
                    spacing: Theme.spaceSM
                    ActionButton {
                        id: rcEnableButton
                        width: parent.width - rcAxisToggle.width - Theme.spaceSM
                        text: rcInput.enabled ? "遥控器已启用 — 点击停用"
                                              : "启用遥控器"
                        implicitHeight: 28
                        font.pixelSize: Theme.fontBody
                        baseColor: rcInput.enabled ? Theme.cautionDeep
                                                   : Theme.border
                        pressedColor: rcInput.enabled
                                      ? Theme.cautionDeepPressed
                                      : Theme.surfacePressed
                        enabled: rcInput.enabled
                                 || (rcInput.connected
                                     && guidedControl.manualControlAllowed)
                        onClicked: {
                            rcInput.enabled = !rcInput.enabled
                            if (!rcInput.enabled) {
                                host.rcDroveLast = false
                                resetPads()
                                releaseSticks()
                            }
                        }
                    }
                    ActionButton {
                        id: rcAxisToggle
                        text: "轴映射"
                        implicitHeight: 28
                        width: 60
                        font.pixelSize: Theme.fontCaption
                        enabled: rcInput.connected
                        baseColor: host.rcAxisPanelOpen ? Theme.overlayBtnChecked
                                                        : Theme.border
                        pressedColor: Theme.surfacePressed
                        onClicked: host.rcAxisPanelOpen = !host.rcAxisPanelOpen
                    }
                }

                Text {
                    width: parent.width
                    text: !rcInput.connected
                          ? "遥控器：未检测到设备（USB 手柄 / RC 发射机摇杆模式）"
                          : host.rcDriving
                            ? "遥控器接管中 · " + rcInput.backend
                            : rcInput.backend + " · " + rcInput.deviceName
                    font.pixelSize: Theme.fontCaption
                    color: Theme.overlayForeground
                    elide: Text.ElideRight
                }

                // 轴映射：四段 = 横滚/俯仰/油门/偏航，可选轴 X/Y/Z/R/U/V
                // 与取反档（"反"）。改动即时生效并落盘（appSettings.rcAxisMap）。
                Column {
                    width: parent.width
                    visible: host.rcAxisPanelOpen && rcInput.connected
                    spacing: Theme.spaceXS
                    Grid {
                        columns: 2
                        spacing: Theme.spaceXS
                        Repeater {
                            model: host.rcAxisFunctions
                            delegate: Row {
                                spacing: Theme.spaceXS
                                Text {
                                    text: modelData
                                    width: 26
                                    anchors.verticalCenter: parent.verticalCenter
                                    font.pixelSize: Theme.fontCaption
                                    color: Theme.overlayForeground
                                }
                                ThemeComboBox {
                                    width: 84
                                    font.pixelSize: Theme.fontCaption
                                    model: host.rcAxisItems
                                    currentIndex: host.rcAxisComboIndex(index)
                                    onActivated: host.setRcAxis(index, currentIndex)
                                }
                            }
                        }
                    }
                    Text {
                        width: parent.width
                        text: host.rcRawAxisText()
                        visible: text !== ""
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.overlayBorder
                        elide: Text.ElideRight
                    }
                }

                Row {
                    width: parent.width
                    spacing: Theme.spaceMD
                    // 高度必须含组件外置的 caption（S-26）：JoystickPad 的
                    // 标签锚在自身 bottom 之外、不计入 implicitHeight，
                    // 不补会让下一条提示文字压在标签上
                    height: leftStick.height + Theme.fontCaption + 4
                    JoystickPad {
                        id: leftStick
                        width: Math.round(112 * Theme.screenScale)
                        height: width
                        caption: "油门 / 偏航"
                        interactive: !host.rcDriving
                        baseColor: Theme.overlayBtnHover
                        borderColor: Theme.overlayBorder
                        knobColor: Theme.accentDeep
                        captionColor: Theme.overlayForeground
                    }
                    JoystickPad {
                        id: rightStick
                        width: Math.round(112 * Theme.screenScale)
                        height: width
                        caption: "俯仰 / 横滚"
                        interactive: !host.rcDriving
                        baseColor: Theme.overlayBtnHover
                        borderColor: Theme.overlayBorder
                        knobColor: Theme.accentDeep
                        captionColor: Theme.overlayForeground
                    }
                }

                Text {
                    width: parent.width
                    text: host.rcDriving ? "遥控器接管中 — 摇杆盘为实时回显"
                          : host.joystickEnabled ? "松开回中；油门中位 = 悬停"
                          : guidedControl.manualControlHint
                    font.pixelSize: Theme.fontCaption
                    color: host.rcDriving || host.joystickEnabled
                           ? Theme.success : Theme.warning
                    wrapMode: Text.WordWrap
                }
            }
        }

        // 遥控器松杆/断开：发送器 running 变 false 就不再触发，
        // 归中不能只靠 Timer 里清 —— 状态一变立即复位回显
        Connections {
            target: host
            onRcDrivingChanged: {
                if (!host.rcDriving) {
                    resetPads()
                    host.rcDroveLast = false
                }
            }
        }

        // 10Hz 发送（QGC 虚拟摇杆同档）：**虚拟摇杆与遥控器共用一个发送器**。
        // 只在面板展开且（虚拟摇杆启用 或 遥控器接管中）时跑；一旦模式
        // 切走/上锁，立即双双停用，绝不继续盲发 RC 覆盖。
        Timer {
            id: stickTimer
            interval: 100
            repeat: true
            running: host.joystickPanelOpen
                     && (host.joystickEnabled || host.rcDriving)
            onTriggered: {
                if (!guidedControl.manualControlAllowed) {
                    host.joystickEnabled = false
                    rcInput.enabled = false
                    host.rcDroveLast = false
                    resetPads()
                    return
                }
                if (host.rcDriving) {
                    // 遥控器接管：摇杆盘同步回显（界面与下发严格同源）
                    mirrorRcToPads()
                    guidedControl.manualControl(
                        Math.round(rcInput.pitch * 1000),
                        Math.round(rcInput.roll * 1000),
                        Math.round(rcInput.throttle * 1000),
                        Math.round(rcInput.yaw * 1000))
                    host.rcDroveLast = true
                    return
                }
                if (host.rcDroveLast) {
                    // 遥控器松杆/断开：回显归中，别把最后杆量留在盘上
                    host.rcDroveLast = false
                    resetPads()
                }
                if (!host.joystickEnabled)
                    return
                guidedControl.manualControl(
                    Math.round(rightStick.ny * 1000),
                    Math.round(rightStick.nx * 1000),
                    Math.round((leftStick.ny + 1) * 500),
                    Math.round(leftStick.nx * 1000))
            }
        }

        // 遥控器 → 摇杆盘回显（同一杆量：右盘=俯仰/横滚，左盘=油门/偏航）
        function mirrorRcToPads() {
            rightStick.nx = rcInput.roll
            rightStick.ny = rcInput.pitch
            leftStick.nx = rcInput.yaw
            leftStick.ny = rcInput.throttle * 2 - 1
        }

        function resetPads() {
            rightStick.nx = 0
            rightStick.ny = 0
            leftStick.nx = 0
            leftStick.ny = 0
        }

        function releaseSticks() {
            if (guidedControl.manualControlAllowed)
                guidedControl.manualControl(0, 0, 500, 0)
        }
    }

    // ---- 引导目标 / 兴趣点标记（2026-11-28）----
    // 位置经 mapPoint 内嵌旋转直接算屏幕坐标（不进 mapRotator，与机标
    // 同一层语义）；只做可视锚点，不拦截地图拖拽。
    Item {
        id: guidedTargetMarker
        visible: host.guidedTargetPoint !== null
        width: 20; height: 20
        z: 21
        readonly property var target: host.guidedTargetPoint
        x: target ? host.mapX(target.lat, target.lon) - width / 2 : 0
        y: target ? host.mapY(target.lat, target.lon) - height / 2 : 0
        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: "transparent"
            border.width: 2
            border.color: Theme.warning
        }
        Rectangle {
            width: 4; height: 4; radius: 2
            anchors.centerIn: parent
            color: Theme.warning
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: 2
            text: "引导目标"
            font.pixelSize: Theme.fontMapPin
            color: Theme.warning
        }
    }
    Item {
        id: roiMarker
        visible: host.roiPoint !== null
        width: 16; height: 16
        z: 21
        readonly property var target: host.roiPoint
        x: target ? host.mapX(target.lat, target.lon) - width / 2 : 0
        y: target ? host.mapY(target.lat, target.lon) - height / 2 : 0
        Rectangle {
            anchors.fill: parent
            rotation: 45
            color: "transparent"
            border.width: 2
            border.color: Theme.accent
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: 2
            text: "ROI"
            font.pixelSize: Theme.fontMapPin
            color: Theme.accent
        }
    }

    // ============ 当前飞机标记（真实遥测位置）============
    // 他机机标 Repeater 已随恒单机化删除（2026-11-12）。
    // 位置来自 GLOBAL_POSITION_INT，航向来自 VFR_HUD。
    // 标记放在航点之上，但不拦截地图拖拽；地图仍由 mapInput 负责平移和编辑。
    Item {
        id: vehicleMarker
        visible: host.vehicle
                 && host.vehicle.positionValid
                 && host.activeDroneOnline
        width: 56
        height: 56
        z: 20

        x: host.mapX(host.vehicle ? host.vehicle.lat : 0,
                     host.vehicle ? host.vehicle.lon : 0) - width / 2
        y: host.mapY(host.vehicle ? host.vehicle.lat : 0,
                     host.vehicle ? host.vehicle.lon : 0) - height / 2

        // 机标方向剪影（2026-10-27 用户参考图定稿：VehicleIcon 客机
        // 剪影，替代 2026-10-21 的矩形机身+双翼+尾杆拼装）。机头朝上
        // + 外层 rotation=heading+mapRotation（地图旋转后屏幕上机头
        // 仍指真实航向，0°=正北）；识别色绑定
        // activeDroneColor，切机换色由 VehicleIcon 自治重绘——
        // 2026-10-21 去 Canvas 时的"手动 Connections 重绘"坑已在
        // 组件内消除（重绘责任收进 onFillColorChanged，见组件头注释）
        Item {
            anchors.centerIn: parent
            width: 40; height: 40
            rotation: (host.vehicle ? host.vehicle.heading : 0) + host.mapRotation

            VehicleIcon {
                anchors.fill: parent
                fillColor: host.activeDroneColor
                strokeColor: Theme.markerWhite
            }
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: -2
            width: vehicleLabel.implicitWidth + 10
            height: vehicleLabel.implicitHeight + 4
            radius: 3
            // 机标标签白字白边是固定的（与地图机标识别配套），底必须
            // 固定暗玻璃——随主题翻成白玻璃会在浅色下白字不可读
            color: Theme.overlayDark
            border.width: 1
            border.color: Theme.markerWhite

            Text {
                id: vehicleLabel
                anchors.centerIn: parent
                text: host.activeDroneLabel
                color: Theme.markerWhite
                font.pixelSize: Theme.fontCaption
                font.bold: true
            }
        }
    }

    // 地图状态角标（左上）
    // 「航点数」是任务状态、「卫星/普通」是地图状态，两者都不属于遥测。
    // 原先放在遥测标题行里是分类错误：操作员找地图信息不该去遥测面板找。
    Rectangle {
        id: mapInfoBadge
        anchors.left: parent.left; anchors.top: parent.top; anchors.margins: Theme.spaceSM
        width: mapInfoRow.width + 16; height: mapInfoRow.height + 6
        color: Theme.overlayDark; radius: Theme.radiusControl
        border.width: 1; border.color: Theme.overlayBorder
        // 编辑模式必须持续可见 —— 规范要求"持续指示运行模式"。
        // 模式是持续性状态，不能只在按下按钮的一瞬间反馈。
        // "● 编辑中"是独立元素而非拼接空格：颜色已单独走 warning，
        // 读屏时也是独立节点（拼接串会让读屏用户听到无语义的空格）。
        Row {
            id: mapInfoRow
            anchors.centerIn: parent
            spacing: Theme.spaceSM
            Text {
                text: "航点 " + missionModelRef.count
                      + (missionModelRef.count > 1 ? " · " + host.fmtDistance(host.missionDistanceM) : "")
                      + " · " + host.mapSourceName
                font.pixelSize: Theme.fontBody
                color: Theme.overlayForeground
            }
            Text {
                visible: host.waypointEditMode
                text: "● 编辑中"
                font.pixelSize: Theme.fontBody
                color: Theme.warning
            }
        }
    }

    // 地图状态提示簇（左上第二行起）：多条提示收进一个 Column，
    // 不可见项自动跳位 —— 各条独立锚到角标底部会互相重叠
    //（AGENTS：同锚点多 chip 必须收进容器，禁止互相锚定）。
    Column {
        anchors.left: parent.left
        anchors.top: mapInfoBadge.bottom; anchors.topMargin: Theme.spaceSM
        anchors.leftMargin: Theme.spaceSM
        spacing: Theme.spaceSM

        // 瓦片加载失败角标：失败 >0 时显示，提示可能原因与自愈入口。
        // 区分三种场景：服务端无该级别数据（海洋/无人区 z17+）、
        // 网络受限（限流/断网未缓存）、坏缓存（清缓存按钮自愈）。
        // （原"天地图缺 tk"提示随天地图源退役，2026-11-13）
        Rectangle {
            visible: host.tileFailCount > 0
            width: tileFailText.width + 16; height: tileFailText.height + 6
            color: Theme.overlayDark; radius: Theme.radiusControl
            border.width: 1; border.color: Theme.warning
            Text {
                id: tileFailText
                anchors.centerIn: parent
                text: host.tileFailCount + " 块瓦片加载失败"
                      + (mapZoom >= 17 ? "（高缩放级别部分区域服务端无数据）" : "（网络受限或未缓存）")
                font.pixelSize: Theme.fontLabel
                color: Theme.warning
            }
        }
    }

    // 测距工具读数条（顶中）：模式提示 + 总距。空态提示怎么用，
    // 有点后报总长 —— 与折线上的分段标注互补（画布只标段不标总）。
    Rectangle {
        visible: host.measureMode
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
        width: measureChipText.width + 16; height: measureChipText.height + 8
        color: Theme.overlayDark; radius: Theme.radiusControl
        border.width: 1; border.color: Theme.warning
        Text {
            id: measureChipText
            anchors.centerIn: parent
            text: host.measurePoints.length === 0
                  ? "测距：单击地图加点，Esc 结束"
                  : "测距总长 " + host.fmtDistance(host.measureTotalM())
                    + " · " + host.measurePoints.length + " 点 · 单击加点，Esc 结束"
            font.pixelSize: Theme.fontBody
            color: Theme.overlayForeground
        }
        Accessible.role: Accessible.StatusBar
        Accessible.name: measureChipText.text
    }

    // 比例尺（左下，QGC 式）：米/像素随中心纬度与 zoom 走，1-2-5 序列
    // 取 ≤120px 刻度。压影像叠层走固定暗玻璃组（同坐标角标）。
    Rectangle {
        id: scaleBarChip
        readonly property real barMeters: host.scaleBarMeters(host.mapMetersPerPixel)
        readonly property real barPx: host.mapMetersPerPixel > 0
            ? Math.min(120, barMeters / host.mapMetersPerPixel) : 0
        anchors.left: parent.left
        anchors.bottom: coordChip.top
        anchors.leftMargin: Theme.spaceSM
        anchors.bottomMargin: Theme.spaceSM
        width: scaleBarRow.width + 16; height: scaleBarRow.height + 8
        color: Theme.overlayDark; radius: Theme.radiusControl
        border.width: 1; border.color: Theme.overlayBorder
        Row {
            id: scaleBarRow
            anchors.centerIn: parent
            spacing: Theme.spaceSM
            Text {
                text: host.fmtDistance(scaleBarChip.barMeters)
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.overlayForeground
            }
            Item {
                width: Math.max(8, scaleBarChip.barPx); height: 8
                anchors.verticalCenter: parent.verticalCenter
                // 刻度横线 + 两端出头竖线（地图比例尺惯例）
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width; height: 2
                    color: Theme.overlayForeground
                }
                Rectangle { anchors.left: parent.left; width: 1; height: 8; color: Theme.overlayForeground }
                Rectangle { anchors.right: parent.right; width: 1; height: 8; color: Theme.overlayForeground }
            }
        }
        Accessible.role: Accessible.Graphic
        Accessible.name: "地图比例尺，一格代表 " + host.fmtDistance(scaleBarChip.barMeters)
    }

    // 坐标叠加（左下）
    Rectangle {
        id: coordChip
        anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: Theme.spaceSM
        width: coordText.width + 16; height: coordText.height + 8
        color: Theme.overlayDark; radius: Theme.radiusControl
        border.width: 1; border.color: Theme.overlayBorder
        Text { id: coordText; anchors.centerIn: parent
            // 压影像叠层走固定暗玻璃组（与比例尺/地图角标同组），文字用固定浅色
            text: "Lat: " + cursorLat.toFixed(6) + "  Lon: " + cursorLon.toFixed(6) + "  Zoom: " + mapZoom
            font.pixelSize: Theme.fontBody; font.family: Theme.fontFamilyMono; color: Theme.overlayForeground }
    }

    // ============ 地图工具（右上；互换态两列）============
    // 原先只有滚轮缩放、没有按钮：触控板用户、以及需要精确单步缩放时都不好用。
    // 全屏按钮并入这一列，使地图上的工具集中在一处而不是散落。
    // 2026-11-18 互换态溢出修复：互换后地图只占右栏第一行
    // （row1H = colAvailH/4 ≈ 250），6~8 个按钮竖排需 ≈290，
    // 溢出压到第二行的四格遥测卡上（真启动截图实证）。改 Flow：
    // 非互换态 width = 单键宽（每行 1 个，仍是竖排，习惯不变），
    // 互换态 width = 两键宽（两列，竖向省一半，250 高放得下）。
    Flow {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Theme.spaceSM
        spacing: Theme.spacePill
        readonly property int btnW: Math.round(32 * (touchMode
            ? Math.max(1.375, uiScale) : uiScale))
        width: host.contentSwapped ? btnW * 2 + Theme.spacePill : btnW

        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "+"
            toolTip: "放大地图"
            onClicked: host.zoomBy(1)
        }
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "−"
            toolTip: "缩小地图"
            onClicked: host.zoomBy(-1)
        }
        // 定位/跟随飞机。无飞机或位置无效时禁用态（点了也没意义）。
        // 按下即居中一次并进入跟随；再次按下退出。拖图自动退出（见 mapInput）。
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "⌖"
            toolTip: host.followVehicle ? "跟随中 — 点击取消，拖动地图也会取消"
                                        : "定位并跟随当前飞机"
            enabled: host.vehicle && host.vehicle.positionValid
            onClicked: {
                host.followVehicle = !host.followVehicle
                if (host.followVehicle && host.vehicle) {
                    var fc = host.wgsToTile(host.vehicle.lat,
                                            host.vehicle.lon)
                    mapCenterLat = fc[0]
                    mapCenterLon = fc[1]
                }
            }
        }
        // 底图图层切换（2026-11-16 用户决策：图源三种由设置页下拉选定，
        // 地图工具列只在本源的「路网 / 卫星」两图层间切换——不再跨源
        // 六态循环，S 键已删）
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "◉"
            toolTip: "图层：" + (host.mapLayer === "sat" ? "卫星" : "路网")
                     + "（" + host.mapSourceName + "）— 点击切换路网/卫星"
            onClicked: host.toggleMapLayer()
        }
        // 地图随航向旋转（QGC 式，2026-11-05）：机头恒朝上，航空惯例。
        // 需要有效航向；手动拧图（捏合）会退出本模式
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "⟳"
            checked: host.mapLockHeading
            enabled: host.vehicle && host.vehicle.navigationValid
            toolTip: host.mapLockHeading ? "地图随航向旋转中 — 点击取消"
                                         : "地图随航向旋转（机头朝上）"
            onClicked: {
                host.mapLockHeading = !host.mapLockHeading
                if (host.mapLockHeading && host.vehicle)
                    host.mapRotation = host.normAngle(-host.vehicle.heading)
            }
        }
        // 指北复位：地图有旋转角时出现，一键回正（240ms 动画）
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "N"
            visible: Math.abs(host.mapRotation) > 0.5
            toolTip: "地图回正（正北朝上）"
            onClicked: {
                host.mapLockHeading = false
                host.mapRotation = 0
            }
        }
        // 测距工具（QGC 式）：逐段显示距离/方位角，Esc/M 键结束
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "↔"
            checked: host.measureMode
            toolTip: "测距工具 — 单击地图加点显示距离/方位角，Esc 结束（M 键同）"
            onClicked: {
                host.measureMode = !host.measureMode
                if (!host.measureMode) host.clearMeasure()
            }
        }
        // 指点飞行（GUIDED 位置目标，2026-11-28）：必须已解锁且处于
        // 引导模式才能进入选点态——不带隐式切模式，避免"点一下就飞"
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "◎"
            checked: host.guidedClickMode
            enabled: host.guidedClickMode || host.guidedFlightReady
            toolTip: host.guidedFlightReady
                     ? "指点飞行 — 单击地图设定引导目标点（GUIDED）"
                     : "指点飞行需要：已解锁 + 引导(GUIDED) 模式 + 有效位置"
            onClicked: {
                host.guidedClickMode = !host.guidedClickMode
                if (host.guidedClickMode) host.roiPickMode = false
            }
        }
        // 兴趣点 ROI：让机头/云台锁定地图上一点
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "◇"
            checked: host.roiPickMode
            enabled: host.roiPickMode
                     || !!(host.vehicle && host.vehicle.armed)
            toolTip: "兴趣点 ROI — 单击地图锁定该点，机头/云台朝它"
            onClicked: {
                host.roiPickMode = !host.roiPickMode
                if (host.roiPickMode) host.guidedClickMode = false
            }
        }
        // 内容互换（地图 ⇄ 视频主副位，P-distill：自控制页迁入）
        MapToolButton {
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            glyph: "⇄"
            toolTip: contentSwapped ? "恢复默认布局（地图在左）" : "互换内容（视频在左）"
            onClicked: {
                // 悬浮守卫（2026-10-16 视频悬浮）：悬浮/归位中先瞬时归位
                // 右栏槽位再互换——两个换父系统串行执行，同一事件内同步
                // 完成（无中间帧），避免悬浮面板叠在互换后的地图上。
                if (host.videoFloating || host.videoDocking)
                    videoStage.dockNow()
                // 全屏归一化（S-25）：地图全屏时右栏隐藏，直接互换会把
                // 地图挂进不可见的右栏，留下"没有地图的全屏视频"
                if (host.mapFullscreen)
                    host.mapFullscreen = false
                if (host.videoFullscreen)
                    host.videoFullscreen = false
                host.contentSwapped = !host.contentSwapped
            }
        }
        MapToolButton {
            // 全屏只在"地图位于左栏"时出现：内容互换后地图在右上角，
            // 全屏语义由视频区那个按钮承担，两个都显示会让人不知道全屏的是什么。
            toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale
            visible: !contentSwapped
            glyph: mapFullscreen ? "⊟" : "⊞"
            toolTip: mapFullscreen ? "退出地图全屏" : "地图全屏"
            onClicked: {
                // 悬浮守卫：全屏安全条（解锁按钮所在）挂在 leftPanel 左上角，
                // z 序在悬浮视频之下——带着悬浮面板进全屏可能盖住解锁按钮，
                // 先瞬时归位再切换（同 dockNow 惯例，同步无中间帧）。
                if (host.videoFloating || host.videoDocking)
                    videoStage.dockNow()
                host.mapFullscreen = !host.mapFullscreen
            }
        }
        // 离线包预下载入口收敛到设置页「地图」（P-distill：低频准备
        // 操作，设置页有完整说明与同款对话框入口），工具列只留高频
        // 地图操作。
    }
}
