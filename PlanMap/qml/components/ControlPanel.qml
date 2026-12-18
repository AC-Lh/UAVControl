import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 右栏第三行：飞行控制（固定底部，2026-11-17 三行改版；2026-11-27 单卡内
// 信息/操作分区；2026-12-14 自 main.qml 拆出）。
// 原"控制"页签内容整体上收为常驻行。行内按"观察 / 执行"分家：单卡左栏
// "飞行状态"只读（解锁/模式/着陆读数/命令反馈/视觉步骤条/操作受限），
// 右栏"控制操作"只放按钮（确认勾选/解锁/起飞/高度/应急/模式）；起飞前
// 检查已迁顶栏安全检测徽章，控制区只留飞行状态与操作；窄栏（<720）自动
// 改上下且操作在上——飞行命令永远免滚动可达，状态信息随 controlFlick
// 滚动兜底。门禁/确认链路一行未改（全部经 host 转发到 main.qml）。
//
// 拆分约定：本组件不持有业务状态，数据与命令全部经 host（main.qml 根
// 对象）转发；布局高度常量（colAvailH/midRowMinH/row1H）与硬下降阈值
// （alarmDescentRateMps）按值注入——组件内看不到 main.qml 的
// rightPanel / rightTopArea / appSettings 三个 id。
Rectangle {
    id: controlPanel

    // main.qml 根对象（host 注入）：门禁/确认链路、业务状态与触摸档都在
    // 主文件；本组件不出现 main.qml 的 root id。
    property var host: null
    // 布局高度注入（原 rightPanel.colAvailH / rightPanel.midRowMinH /
    // rightTopArea.row1H）：第三行高度上限要与第一二行对账，但组件内看不到
    // 右栏 ColumnLayout 的 id。
    property real colAvailH: 0
    property real midRowMinH: 200
    property real row1H: 0
    // 硬下降告警阈值注入（原 appSettings.alarmDescentRateMps）
    property real alarmDescentRateMps: 3
    // 触摸档/缩放档本地快照：host 在实例化时注入，判空只为绑定首帧兜底
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property real uiScale: host ? host.uiScale : 1.0
    // 着陆监控读数（U4，2026-12-15）：结构化行由 host.landingReadoutRows()
    // 生成，本组件只负责"切成两行 + level→颜色"这两件呈现层的事。
    // 前 3 项是运动类（下降率/相对高度/地速），后 2 项是位置与电量类。
    readonly property var landingRows: host ? host.landingReadoutRows() : []
    readonly property var landingMotionRows: landingRows.slice(0, 3)
    readonly property var landingStateRows: landingRows.slice(3)
    // 异常档着色：2 危险 / 1 注意 / 0 正常（数值色，标签恒为弱色）
    function readoutColor(level) {
        return level >= 2 ? Theme.danger
             : level === 1 ? Theme.warning : Theme.textPrimary
    }
    // 会话确认勾选状态（原 main.qml 直接读写 controlConfirmCheck.checked，
    // 拆分后该 id 跨组件不可见）：主文件读它做门禁，写它做换机/断链复位；
    // 勾选框本身是唯一真相，这里只做镜像与回写。
    property bool confirmChecked: false
    onConfirmCheckedChanged: controlConfirmCheck.checked = confirmChecked

    // 视觉步骤条聚焦（原 main.qml focusControlArea 的滚动部分）：顶栏
    // 视觉 chip 点击后滚到步骤条，操作员不必自己在控制区里找。
    function focusVisionBlock() {
        var y = visionStatusBlock.mapToItem(controlFlick.contentItem, 0, 0).y
        controlFlick.contentY = Math.max(0, Math.min(y - Theme.spaceSM,
                                                     controlFlick.contentHeight
                                                     - controlFlick.height))
    }
    // 阶段中文名转发：全屏安全条（main.qml）仍要显示视觉阶段，阶段表单一
    // 真相在 VisionStatusBlock，这里只转发不复制。
    function phaseCn(phase) {
        return visionStatusBlock.phaseCn(phase)
    }

    Layout.fillWidth: true
    // 信息/操作分栏判据（2026-11-27）：低于 720 两栏会被状态
    // 文字（飞控消息/反馈）挤成锯齿，改上下排列。
    readonly property bool splitWide: width >= 720
    // 行高由内容驱动（2026-12-07 用户要求控制区免滚动）：去掉
    // 百分比上限，完全按内容高度，仅受"给第二行留出 midRowMinH
    // 生存高"的第三约束限制——控制区基础档与常见动态行完整直览
    // 不再滚动；空间不足时由第二行收缩裁底承担。
    Layout.preferredHeight: Math.min(
        Math.max(150, Math.round(controlFlick.contentHeight) + Theme.spaceSM * 2),
        // 保底 150（控制按钮仍可达）；第三约束给第二行留 midRowMinH
        Math.max(150, colAvailH - row1H
            - Theme.densityGap(Theme.spaceXL) * 2 - midRowMinH))
    // 显式最小高（S-40）：原先只有 preferred，矮窗会被压到 ~105
    Layout.minimumHeight: 150
    color: Theme.bgDeep

    Flickable {
        id: controlFlick
        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: controlTabCol.implicitHeight + 16
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { }

        // 单卡分区（2026-11-27 用户决策：左右分栏、两栏等高）：
        // 一块 surface 卡片内左"飞行状态"、右"控制操作"，中间
        // 1px 竖分隔线；窄窗改上下（操作在上，横线分隔）。不再
        // 用两张独立卡——短卡与高卡并排的高低差是上一版的视觉
        // 噪音。也不用 GridLayout 显式单元格：真启动实测报
        // "QGridLayoutEngine::addItem: Cell (0,0) already taken"。
        Rectangle {
            id: controlTabCol
            x: Theme.spaceSM
            width: controlFlick.width - Theme.spaceSM * 2
            height: implicitHeight
            implicitHeight: controlBody.implicitHeight
                            + Theme.spaceSM * 2
            radius: Theme.radiusCard
            color: Theme.surfaceRaised
            border.width: 1
            // 可控制时边框提亮（沿用原飞行控制卡的门禁提示语义）
            border.color: flightControl.canControl
                          ? Theme.surfacePressed : Theme.border

            Item {
                id: controlBody
                x: Theme.spaceSM
                y: Theme.spaceSM
                width: parent.width - Theme.spaceSM * 2
                // 宽窗取两栏高者（单卡统一高度）；窄窗上下累加。
                // 分隔线厚度写常量 1（不读 controlDivider.height）：
                // 分隔线高度在宽窗又依赖本属性，互相读取会被
                // QML 判成 implicitHeight 绑定环（真启动实测）。
                implicitHeight: controlPanel.splitWide
                    ? Math.max(controlInfoSection.implicitHeight,
                               controlOpsSection.implicitHeight)
                    : controlOpsSection.implicitHeight
                      + 1 + Theme.spaceMD * 2
                      + controlInfoSection.implicitHeight

            // D7 门禁常驻警示条已删（2026-11-13 用户决策）：
            // 控制功能恒启用、不再有环境变量门禁，原红色横幅
            // 若保留会永远常亮成噪音。安全提醒转移到动作确认框
            //（"请确认空域与人员安全"）与页面标题行。

            // ---- 左栏：飞行状态（只读）----
            // 观察区只呈现数据，不放飞行命令按钮（"清除状态/重试"
            // 属反馈管理，与反馈文字同组——拆开会让"失败原因 →
            // 一键重试"跨栏跳视线）。
            ColumnLayout {
                id: controlInfoSection
                x: 0
                y: controlPanel.splitWide ? 0
                   : controlOpsSection.height + 1
                     + Theme.spaceMD * 2
                width: controlPanel.splitWide
                       ? controlBody.width - controlOpsSection.width
                         - controlDivider.width - Theme.spaceMD * 2
                       : controlBody.width
                spacing: Theme.spaceXS

                    // 标题行 + Armed 常驻（行业惯例：解锁状态必须
                    // 持续可见，不能只靠按钮文案推断；无心跳不显示）
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: "飞行状态"
                            font.pixelSize: Theme.fontEmphasis
                            font.bold: true
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            visible: host.vehicle
                                     && host.vehicle.heartbeatValid
                            text: host.vehicle && host.vehicle.armed
                                  ? "● 已解锁" : "● 已上锁"
                            font.pixelSize: Theme.fontCaption
                            font.bold: true
                            color: host.vehicle && host.vehicle.armed
                                   ? Theme.success : Theme.textSoft
                        }
                    }

                    // 当前模式（显示层经 modeCn 中文化，下发仍英文标识）
                    Text {
                        text: "当前模式：" + (host.vehicle && host.vehicle.heartbeatValid
                                              ? host.modeCn(host.vehicle.flightMode) : "—")
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }

                    // 起飞前检查已迁顶栏「安全检测」徽章（2026-11-27
                    // 用户决策）：控制页不再铺 10 个 chips，观察区只留
                    // 飞行状态与反馈；完整清单/原因见顶栏徽章弹层。

                    // ================= 着陆监控（2026-11-06）=================
                    // 低空/接地态才出现（平时不占空间）；读数全部来自
                    // 遥测，缺失显 "—"（不伪装）。2026-11-27 分区后
                    // 本块并入信息卡（只读）；"中止 → 悬停"迁入操作卡
                    // 应急组——着陆段唯一安全退路与返航/降落同组。
                    ColumnLayout {
                        id: landingCardCol
                        Layout.fillWidth: true
                        visible: host.landingPhase
                                 || (host.onGround && host._wasAirborne)
                        spacing: Theme.spaceXS

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text {
                                text: "着陆监控"
                                font.pixelSize: Theme.fontEmphasis
                                font.bold: true
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                            }
                            Text {
                                text: host.onGround ? "已着陆"
                                    : host.hardDescent ? "下降过快" : "下降中"
                                font.pixelSize: Theme.fontBody
                                font.bold: true
                                color: host.hardDescent ? Theme.danger
                                     : host.onGround ? Theme.success
                                     : Theme.warning
                            }
                        }

                        // U4（2026-12-15）：原先六个读数挤一行、同权同色，
                        // 扫读时抓不到异常项，"电 100%" 也容易被读成电压/
                        // 电流。拆两行——运动类（下降率/相对高度/地速）与
                        // 位置电量类（距 Home/剩余电量）；标签弱色、数值
                        // mono 主色，硬下降与低电沿用告警色。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceMD
                            Repeater {
                                model: controlPanel.landingMotionRows
                                RowLayout {
                                    spacing: Theme.spaceXS
                                    Text {
                                        text: modelData.label
                                        font.pixelSize: Theme.fontLabel
                                        color: Theme.textSecondary
                                    }
                                    Text {
                                        text: modelData.value
                                        font.pixelSize: Theme.fontLabel
                                        font.family: Theme.fontFamilyMono
                                        font.bold: modelData.level >= 2
                                        color: controlPanel.readoutColor(modelData.level)
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceMD
                            Repeater {
                                model: controlPanel.landingStateRows
                                RowLayout {
                                    spacing: Theme.spaceXS
                                    Text {
                                        text: modelData.label
                                        font.pixelSize: Theme.fontLabel
                                        color: Theme.textSecondary
                                    }
                                    Text {
                                        text: modelData.value
                                        font.pixelSize: Theme.fontLabel
                                        font.family: Theme.fontFamilyMono
                                        font.bold: modelData.level >= 2
                                        color: controlPanel.readoutColor(modelData.level)
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }

                        Text {
                            visible: host.hardDescent
                            text: "下降率超过 " + alarmDescentRateMps
                                  + " m/s —— 硬着陆风险，建议中止降落转悬停"
                            font.pixelSize: Theme.fontLabel
                            color: Theme.danger
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }

                        // 接地收尾：LANDED_STATE 摘要（无消息时明确未知，
                        // 不编造"已落地"结论）
                        Text {
                            visible: host.onGround
                            text: host.landingSummary !== ""
                                  ? "接地记录：" + host.landingSummary
                                  : "已在地面（未收到落地状态摘要）"
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 视觉降落（伴飞端状态并入飞行状态栏）----
                    // 2026-11-28 用户决策：原地图左下角的视觉浮层
                    // 面板已删除——阶段步骤条/用码/耗时/入槽结论在
                    // 这里随飞行状态常驻；任务开关在右栏「控制
                    // 操作」，观察与执行仍分家。伴飞端未连接时
                    // 整块隐藏（不占空间、不冒充）。
                    VisionStatusBlock {
                        id: visionStatusBlock
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spaceXS
                    }

                    // ---- 命令反馈（信息卡尾部，2026-11-27 分区）----
                    // 反馈文字属观察信息；"清除状态/重试"依赖这段结果，
                    // 作为反馈管理留在同组——拆到操作卡会让"失败原因 →
                    // 一键重试"跨卡跳视线。
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spaceXS
                        height: 1
                        color: Theme.border
                    }
                    Text {
                        text: "命令反馈"
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                    }
                    // 命令反馈：文字降一档（caption/次要色），
                    // 不与人可点的动作抢注意力
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill

                        Text {
                            Layout.fillWidth: true
                            text: flightControl.statusText
                            font.pixelSize: Theme.fontLabel
                            color: flightControl.statusCode === 3
                                   ? Theme.danger
                                   : (flightControl.statusCode === 2
                                      ? Theme.success : Theme.textSoft)
                            wrapMode: Text.WordWrap
                            elide: Text.ElideRight
                        }
                        // 清除状态：只在有可清结果时出现（Idle 态不占位）
                        ActionButton {
                            visible: flightControl.statusCode !== 0
                            text: flightControl.busy ? "处理中" : "清除状态"
                            implicitHeight: touchMode ? 44 : 24
                            font.pixelSize: Theme.fontCaption
                            // 4 汉字在 1.4 档字号（15.4px）下 77.6px，
                            // 原 76 会截末字边 —— 宽度随档放大
                            Layout.preferredWidth: Math.round(76 * uiScale)
                            Layout.alignment: Qt.AlignVCenter
                            enabled: !flightControl.busy && flightControl.statusCode !== 0
                            baseColor: Theme.border
                            onClicked: flightControl.clearStatus()
                        }
                        // 失败时行内"重试"：重新走确认链路，不让操作员
                        // 回忆上一条命令是什么（critique 9 分项）
                        ActionButton {
                            visible: flightControl.statusCode === 3
                                     && host.lastFlightCommand !== null
                            text: "重试 " + (host.lastFlightCommand
                                                ? host.lastFlightCommand.label : "")
                            implicitHeight: touchMode ? 44 : 24
                            Layout.alignment: Qt.AlignVCenter
                            enabled: host.controlActionEnabled(
                                         host.lastFlightCommand
                                             ? host.lastFlightCommand.action : "")
                            onClicked: host.requestControl(
                                           host.lastFlightCommand.action,
                                           host.lastFlightCommand.mode)
                        }
                    }
                    // 飞控 STATUSTEXT 不再在此复述（2026-11-30）：
                    // 同一条消息已经进告警条（severity≤4）与消息中心
                    //（时间线 + 汉化），控制卡再显示一遍是第三处重复；
                    // VLS 阶段文本另有 VisionStatusBlock 步骤条承载。
                    // 操作受限摘要：只解释"为什么按钮置灰"，不改变门禁
                    Text {
                        Layout.fillWidth: true
                        visible: host.controlGateSummary() !== ""
                        text: "操作受限：" + host.controlGateSummary()
                        font.pixelSize: Theme.fontCaption
                        color: Theme.alarmText
                        wrapMode: Text.WordWrap
                    }
            }   // controlInfoSection 闭合（左栏：飞行状态，只读）

            // ---- 右栏：控制操作（只放按钮，2026-11-27）----
            // 执行区：确认勾选 → 起飞前组（解锁/起飞/高度）→ 应急组
            //（返航/降落/中止悬停）→ 飞行模式。窄窗（<720）本栏在
            // 上（飞行命令永远免滚动可达）；宽窗在右列，宽度按卡片
            // 42% 取（QGC Actions 面板惯例：按钮区不随信息宽度无限
            // 拉伸，热区可预期）。
            ColumnLayout {
                id: controlOpsSection
                x: controlPanel.splitWide
                   ? controlBody.width - width : 0
                y: 0
                width: controlPanel.splitWide
                       ? Math.max(Math.round(300 * uiScale),
                                  Math.round(controlBody.width * 0.42))
                       : controlBody.width
                spacing: Theme.spaceXS

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: "控制操作"
                            font.pixelSize: Theme.fontEmphasis
                            font.bold: true
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }
                        // 环境变量门禁已移除（2026-11-13），
                        // enabled 恒真；保留判定以防将来
                        // 重新引入门禁时漏提示
                        Text {
                            visible: !flightControl.enabled
                            text: "控制已关闭"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.danger
                        }
                    }

                    // 会话级门禁（critique 效率项）：勾选在本会话内保持
                    //（换机/断链自动重置），不再每条命令清一次——
                    // 常驻警示条提供持续提醒。放在动作行正上方：
                    // 先确认、再操作（原先挤在起飞高度行里）。
                    ThemeCheckBox {
                        id: controlConfirmCheck
                        // 操作卡宽 336（宽窗固定列宽）：原长句
                        // "我确认允许……（本会话保持）"会截末尾，
                        // 收敛为同义的短句
                        text: "本会话内允许向已连接飞机发送控制指令"
                        enabled: flightControl.enabled
                        Layout.fillWidth: true
                        // 勾选状态镜像回主文件（门禁 controlActionPolicy /
                        // controlActionDisabledReason 与换机/断链复位都在那里）：
                        // 跨组件读不到本 id，故经 confirmChecked 单向镜像 + 回写。
                        // 不用 checked: 绑定——ThemeCheckBox 内部 toggle 会打断
                        // 绑定（BND-2），程序化复位会失效。
                        onToggled: controlPanel.confirmChecked = checked
                    }

                    // ---- 起飞前组（行业顺序：解锁 → 起飞）----
                    // 2026-11-13 控制页布局审计：原四按钮平排把
                    // "解锁"与"返航/降落"拉成同权重，安全关键操作
                    // 失去层级；现按行业标准分组——起飞前操作与
                    // 应急机动分行，色标/门禁/确认链路一行未改。
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        ActionButton {
                            text: host.vehicle && host.vehicle.armed ? "上锁"
                                  : (host.vehicleAirborne(host.vehicle)
                                     ? "空中解锁" : "解锁")
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.controlActionEnabled(
                                         host.vehicle && host.vehicle.armed
                                         ? "disarm" : "arm")
                            baseColor: host.controlActionButtonColor(
                                           host.vehicle && host.vehicle.armed
                                           ? "disarm" : "arm")
                            pressedColor: host.controlActionButtonPressedColor(
                                              host.vehicle && host.vehicle.armed
                                              ? "disarm" : "arm")
                            state: host.controlButtonState(
                                       host.vehicle && host.vehicle.armed
                                       ? "disarm" : "arm")
                            onClicked: host.requestControl(
                                           host.vehicle && host.vehicle.armed
                                           ? "disarm" : "arm")

                            // 置灰非哑状态（P2 成果）：悬停显示首条禁用
                            // 原因。HoverHandler 独立于 enabled，置灰时
                            // 仍能感应悬停（Button.hovered 停更）。
                            HoverHandler { id: controlArmHover }
                            ToolTip.visible: controlArmHover.hovered && !enabled
                            ToolTip.delay: 500
                            ToolTip.text: !host.activeDroneOnline
                                ? "未连接飞机——建立 MAVLink 链路后可用"
                                : (host.vehicle && !host.vehicle.armed
                                   && host.vehicleAirborne(host.vehicle)
                                   ? "空中解锁：强制恢复动力，仅在误上锁且飞机仍可控时使用"
                                   : host.controlActionDisabledReason(
                                         host.vehicle && host.vehicle.armed
                                         ? "disarm" : "arm"))
                        }
                        ActionButton {
                            text: "起飞"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.controlActionEnabled("takeoff")
                            baseColor: host.controlActionButtonColor("takeoff")
                            pressedColor: host.controlActionButtonPressedColor("takeoff")
                            state: host.controlButtonState("takeoff")
                            onClicked: host.requestControl("takeoff")
                        }
                    }

                    // 起飞高度紧邻起飞动作（QGC 惯例：Takeoff 参数与
                    // Takeoff 同组；原先放在"模式与起飞参数"卡里，
                    // 执行前要跨卡来回找）
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "起飞高度"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        ActionButton {
                            text: "−"
                            implicitHeight: touchMode ? 44 : 24
                            font.pixelSize: Theme.fontEmphasis
                            Layout.preferredWidth: Math.round(32 * uiScale)
                            baseColor: Theme.border
                            onClicked: host.controlTakeoffAltitude =
                                       Math.max(1, host.controlTakeoffAltitude - 1)
                        }
                        Text {
                            text: host.controlTakeoffAltitude.toFixed(0) + " m"
                            font.pixelSize: Theme.fontLabel
                            font.family: Theme.fontFamilyMono
                            color: Theme.textPrimary
                            horizontalAlignment: Text.AlignHCenter
                            Layout.preferredWidth: Math.round(52 * uiScale)
                        }
                        ActionButton {
                            text: "+"
                            implicitHeight: touchMode ? 44 : 24
                            font.pixelSize: Theme.fontEmphasis
                            Layout.preferredWidth: Math.round(32 * uiScale)
                            baseColor: Theme.border
                            onClicked: host.controlTakeoffAltitude =
                                       Math.min(100, host.controlTakeoffAltitude + 1)
                        }
                        Item { Layout.fillWidth: true }
                    }

                    // ---- 应急机动组（返航 / 降落）----
                    // 细线 + 小标题做视觉分组：这两类是空中应急动作，
                    // 与起飞前操作不同权；避让错觉（QGC Actions 面板
                    // 同样把 RTL/Land 与 Arm/Takeoff 分区呈现）。
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spaceXS
                        height: 1
                        color: Theme.border
                    }
                    Text {
                        text: "应急机动"
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        ActionButton {
                            text: "返航"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.controlActionEnabled("rtl")
                            baseColor: host.controlActionButtonColor("rtl")
                            pressedColor: host.controlActionButtonPressedColor("rtl")
                            state: host.controlButtonState("rtl")
                            holdToActivate: touchMode
                            onActivated: host.requestControl("rtl")
                        }
                        ActionButton {
                            text: "降落"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.controlActionEnabled("land")
                            baseColor: host.controlActionButtonColor("land")
                            pressedColor: host.controlActionButtonPressedColor("land")
                            state: host.controlButtonState("land")
                            holdToActivate: touchMode
                            onActivated: host.requestControl("land")
                        }
                        // 返航入槽（方案 v1.1 2.③；2026-11-30 改标准
                        // 返航）：伴飞端先切 RTL 让飞控按标准返航
                        //（爬升/巡航/RTL_ALT 全由飞控自管，含失效保护），
                        // 到机槽上空由伴飞端接管 GUIDED 后再视觉对准下降
                        // 入槽。地面站走同一确认门禁下发（方案第 8 节）。
                        ActionButton {
                            text: "返航入槽"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.controlActionEnabled("dock")
                            baseColor: host.controlActionButtonColor("dock")
                            pressedColor: host.controlActionButtonPressedColor("dock")
                            state: host.controlButtonState("dock")
                            Accessible.name: "返航入槽：RTL 返航到机槽上空并视觉入槽"
                            holdToActivate: touchMode
                            onActivated: host.requestControl("dock")
                        }
                    }

                    // ---- 视觉任务开关（2026-11-28；2026-11-30 入口收敛）----
                    // 「视觉自检」= 伴飞端 START 演示路径（解锁 → 起飞 →
                    // 回槽心 → 视觉降落）。它内部含 arm+takeoff，与「起飞」
                    // 语义重叠、且门禁方向相反（要求未解锁），因此改名并
                    // 标注"自检"：正式任务的视觉入槽一律用上面的「返航入槽」。
                    // 「视觉中止」是安全动作（伴飞端悬停后切 LAND），任务中
                    // 常驻、直接下发，不经过任何确认层（逃生路径不许加塞）。
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        // 任务中（taskActive）即使 8765 断线也要显示：
                        // 中止是逃生动作，不能因链路状态消失（G7）
                        visible: visionLink.connected
                                 || visionLink.taskActive
                        ActionButton {
                            text: host.visionStartConfirm ? "再次点击确认"
                                                         : "视觉自检"
                            visible: visionLink.connected
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            enabled: host.vehicle && host.vehicle.heartbeatValid
                                     && !host.vehicle.armed
                                     && controlConfirmCheck.checked
                            baseColor: host.visionStartConfirm ? Theme.warning
                                                               : Theme.accentDeep
                            pressedColor: Theme.accentBright
                            Accessible.name: host.visionStartConfirm
                                             ? "再次点击确认视觉自检（含解锁起飞）"
                                             : "视觉自检：伴飞端就地起飞并视觉降落（演示路径，需未解锁）"
                            onClicked: {
                                if (!host.visionStartConfirm) {
                                    host.visionStartConfirm = true
                                    visionStartConfirmTimer.restart()
                                    return
                                }
                                host.visionStartConfirm = false
                                visionStartConfirmTimer.stop()
                                visionLink.startVisionLanding()
                            }
                        }
                        ActionButton {
                            // 离线仍可点：VisionLink 会记 m_abortPending，
                            // 重连后自动补发（文案明示，不伪装已下发）
                            text: visionLink.connected
                                  ? "视觉中止"
                                  : "视觉中止（离线·重连补发）"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontLabel
                            Layout.fillWidth: true
                            visible: visionLink.taskActive
                            baseColor: visionLink.connected
                                       ? Theme.dangerDeep : Theme.border
                            pressedColor: visionLink.connected
                                          ? Theme.dangerDeepPressed
                                          : Theme.surfacePressed
                            Accessible.name: visionLink.connected
                                             ? "视觉中止：伴飞端悬停后切 LAND"
                                             : "视觉中止（离线）：点击后重连补发"
                            onClicked: visionLink.abortVision()
                        }
                    }

                    // 中止降落 → 悬停：LAND 后唯一安全退路，走模式
                    // 切换的同一门禁与确认链路（不绕过）。仅着陆段
                    // 出现，与返航/降落同组（2026-11-27 分区：应急
                    // 动作集中在操作卡，不埋在信息卡读数里）。
                    ActionButton {
                        visible: host.landingPhase
                        text: "中止 → 悬停"
                        implicitHeight: touchMode ? 44 : 28
                        font.pixelSize: Theme.fontLabel
                        Layout.fillWidth: true
                        enabled: host.controlActionEnabled("mode")
                        baseColor: Theme.border
                        pressedColor: Theme.surfacePressed
                        onClicked: host.requestControl("mode", "LOITER")
                    }

                    // ---- 飞行模式（执行：命令区，不是信息）----
                    // 2026-11-27 分区后从独立卡并入操作卡：模式切换
                    // 是飞控命令，与解锁/起降同属"执行"；当前模式
                    // 读数已在信息卡顶部，这里只留选择器与快钮。
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spaceXS
                        height: 1
                        color: Theme.border
                    }
                    Text {
                        text: "飞行模式"
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: true
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "目标模式"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        // ThemeComboBox：统一表单词汇（全库最后一个
                        // 原生 ComboBox 收编）；热区语义原样保留
                        ThemeComboBox {
                            id: controlModeBox
                            Layout.fillWidth: true
                            // 显示中文（modeCn 映射），下发仍用英文标识：
                            // onActivated 经 index 反查 availableModes
                            // 原数组——协议语义与显示层解耦。
                            model: (flightControl.availableModes || []).map(
                                       function(m) { return host.modeCn(m) })
                            currentIndex: {
                                var modes = flightControl.availableModes
                                // 拆除序列防御：availableModes 可能在
                                // 对象树拆除期变 undefined
                                var index = (modes && modes.length)
                                    ? modes.indexOf(host.vehicle
                                        ? host.vehicle.flightMode : "")
                                    : 0
                                return index >= 0 ? index : 0
                            }
                            // 安全关键交互：触摸档 44 热区不随组件默认值变化
                            implicitHeight: touchMode ? 44 : 28
                            enabled: host.controlActionEnabled("mode")
                            onActivated: host.requestControl(
                                             "mode",
                                             flightControl.availableModes[currentIndex])
                        }
                    }

                    // 常用模式快钮（P1 2026-11-04；2026-11-30 入口收敛）：
                    // AUTO / LOITER / GUIDED。原先第三格是 RTL，与上方应急组
                    // 「返航」、模式下拉 RTL、全屏安全条「返航」共四处同义，
                    // 属入口层重复；GUIDED 是地图指点/摇杆/起飞的前置模式，
                    // 缺它反而要翻下拉。RTL 仍保留在应急组（带 GPS/Home
                    // 前置校验）与模式下拉（完整列表），全屏条另留可达入口。
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "常用模式"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        Repeater {
                            model: ["AUTO", "LOITER", "GUIDED"]
                            delegate: ActionButton {
                                text: modelData
                                implicitHeight: touchMode ? 44 : 28
                                font.pixelSize: Theme.fontCaption
                                Layout.fillWidth: true
                                enabled: host.controlActionEnabled("mode")
                                readonly property bool isCurrent:
                                    host.vehicle
                                    ? host.vehicle.flightMode === modelData
                                    : false
                                baseColor: isCurrent ? host.accentColor : Theme.border
                                pressedColor: isCurrent
                                              ? Theme.accentBright
                                              : Theme.surfacePressed
                                Accessible.name: "切换到 " + modelData + " 模式"
                                onClicked: host.requestControl("mode", modelData)
                            }
                        }
                    }

                    // ---- 引导操作（GUIDED，2026-11-28）----
                    // 指点飞行/ROI 在地图上选点（工具列 ◎ / ◇）；
                    // 这里承接"参数化引导"：改高/改速/绕点/清除 ROI。
                    // 全部按钮以控制确认勾选 + 对应前置条件为 enabled，
                    // 点击直接下发（不再二次弹窗——勾选本就是确认）。
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spaceXS
                        height: 1
                        color: Theme.border
                    }
                    Text {
                        text: "引导操作"
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: true
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "高度"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        ThemeField {
                            id: guidedAltField
                            Layout.fillWidth: true
                            text: host.guidedAlt.toFixed(0)
                            placeholderText: "1~500 米"
                            onEditingFinished: {
                                var v = parseFloat(text)
                                if (isFinite(v)) host.guidedAlt = v
                            }
                        }
                        ActionButton {
                            text: "改高"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontCaption
                            Layout.preferredWidth: touchMode ? 64 : 52
                            enabled: host.guidedFlightReady
                                     && controlConfirmCheck.checked
                            Accessible.name: "在引导模式改高度"
                            onClicked: guidedControl.changeAlt(
                                           parseFloat(guidedAltField.text))
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "速度"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        ThemeField {
                            id: guidedSpeedField
                            Layout.fillWidth: true
                            text: host.guidedSpeed.toFixed(0)
                            placeholderText: "0.5~30 m/s"
                            onEditingFinished: {
                                var v = parseFloat(text)
                                if (isFinite(v)) host.guidedSpeed = v
                            }
                        }
                        ActionButton {
                            text: "改速"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontCaption
                            Layout.preferredWidth: touchMode ? 64 : 52
                            enabled: !!(host.vehicle && host.vehicle.armed)
                                     && controlConfirmCheck.checked
                            Accessible.name: "修改飞行速度"
                            onClicked: guidedControl.changeSpeed(
                                           parseFloat(guidedSpeedField.text))
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        Text {
                            text: "半径"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                        }
                        ThemeField {
                            id: orbitRadiusField
                            Layout.fillWidth: true
                            text: host.orbitRadius.toFixed(0)
                            placeholderText: "2~200 米（以当前位置为圆心）"
                            onEditingFinished: {
                                var v = parseFloat(text)
                                if (isFinite(v)) host.orbitRadius = v
                            }
                        }
                        ActionButton {
                            text: guidedControl.orbitActive ? "停止" : "绕点"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontCaption
                            Layout.preferredWidth: touchMode ? 64 : 52
                            enabled: guidedControl.orbitActive
                                     || (host.guidedFlightReady
                                         && controlConfirmCheck.checked)
                            baseColor: guidedControl.orbitActive
                                       ? Theme.cautionDeep : Theme.border
                            pressedColor: guidedControl.orbitActive
                                          ? Theme.cautionDeepPressed
                                          : Theme.surfacePressed
                            Accessible.name: guidedControl.orbitActive
                                             ? "停止绕点飞行" : "开始绕点飞行"
                            onClicked: {
                                if (guidedControl.orbitActive) {
                                    guidedControl.orbitStop()
                                } else {
                                    guidedControl.orbitStart(
                                        parseFloat(orbitRadiusField.text))
                                }
                            }
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spacePill
                        // ROI 选点入口在地图工具列（◇）：这里只
                        // 显示已设点状态 + 清除；未设点时提示去地图
                        Text {
                            text: host.roiPoint === null
                                  ? "ROI：未设置（地图 ◇ 选点）"
                                  : "ROI：已设置"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                        ActionButton {
                            text: "清除 ROI"
                            implicitHeight: touchMode ? 44 : 28
                            font.pixelSize: Theme.fontCaption
                            Layout.preferredWidth: touchMode ? 84 : 72
                            enabled: host.roiPoint !== null
                            onClicked: {
                                guidedControl.roiClear()
                                host.roiPoint = null
                            }
                        }
                    }
            }   // controlOpsSection 闭合（右栏：控制操作）

            // 分隔线（2026-11-27 单卡分区）：宽窗竖线分隔左信息/
            // 右操作，窄窗横线分隔上操作/下信息；两栏等高由单卡
            // 统一外框承担，不再出现短卡与高卡的高低差。
            Rectangle {
                id: controlDivider
                x: controlPanel.splitWide
                   ? controlInfoSection.width + Theme.spaceMD : 0
                y: controlPanel.splitWide
                   ? 0 : controlOpsSection.height + Theme.spaceMD
                width: controlPanel.splitWide ? 1 : controlBody.width
                height: controlPanel.splitWide
                        ? controlBody.implicitHeight : 1
                color: Theme.border
            }

            // 三个错位按钮已迁出（P-distill，评审 IA 归位）：
            // 编辑航线 → 航线页（任务编辑语义归属）；切换卫星 /
            // 互换内容 → 地图右上工具列（地图操作归属）。
            // 控制页只剩飞控命令与状态，不再混入业务外操作。
            }   // controlBody 闭合（单卡内容区）
        }   // controlTabCol 闭合（单卡双栏）
    }   // controlFlick 闭合（第三行控制内容，超高滚动）

    // ---- 已迁出注释（保留出处线索）----
    // 参数页 2026-10-23 迁入系统设置页（ParamPanel.qml，协议层
    // ParameterControl 不动）；看板页 2026-11-06 P-distill 删除。
    // 控制确认弹窗 2026-11-30 删除：确认层收敛为会话勾选一层，
    // 逐条弹窗与勾选重复且拖慢应急动作（见 requestControl 注释）。
}   // controlPanel（第三行：飞行控制）闭合
