import QtQuick 2.12
import QtQuick.Layouts 1.12

// 视觉降落状态块（2026-11-28）
//
// 2026-11-28 用户决策：原地图左下角的视觉浮层面板合并进
// 「控制 → 飞行状态」信息栏——阶段步骤条 / 当前用码 / 任务耗时 /
// 入槽结论在此常驻显示；任务开关（视觉降落 / 视觉中止）在右栏
// 「控制操作」，观察与执行仍物理分家（2026-11-27 分区约定）。
// 视频画面只留一行极小角标，检测框与中心十字仍在视频上。
//
// 只读块：不放任何按钮；伴飞端未连接时整块隐藏（不占空间，
// 也不冒充"待命"——真实状态优先）。
ColumnLayout {
    id: block
    visible: visionLink.connected
    spacing: Theme.spaceXS

    // 阶段步骤条（返航 → 对准 → 下降 → 末端 → 落地）：只表达任务推进到
    // 哪一大段；HOVER/LOST/REACQ 等异常子态仍停在所属大段（由阶段文字与
    // 配色提示），不另占格子。IDLE/OFFLINE/ABORT 无可归属段 → 全灰，
    // 不冒充进度。
    readonly property var stepNames: ["返航", "对准", "下降", "末端", "落地"]
    readonly property int currentStep: phaseStep(visionLink.phase)

    function phaseStep(phase) {
        // INIT 是任务刚启动的瞬态（伴飞端 mission_job 启动后先置 INIT，
        // 紧接着才进入 RETURN_RTL/ALIGN），尚未推进到任一大段——与
        // IDLE/OFFLINE/ABORT 同属"无可归属段"，全灰不冒充进度。
        // RTL 返航段（2026-11-30）：标准返航由飞控执行，仍归"返航"这一步。
        if (phase === "RETURN" || phase === "RETURN_RTL")
            return 0
        if (phase === "ALIGN")
            return 1
        if (phase === "TERMINAL")
            return 3
        if (phase === "DESCEND" || phase === "CORRECT"
                || phase === "DESCEND_BLIND" || phase === "REACQ"
                || phase === "HOVER" || phase === "LOST")
            return 2
        if (phase === "LAND" || phase === "DONE")
            return 4
        return -1
    }

    // 阶段中文名（视觉任务本地映射；飞控模式名走 root.modeCn，与此无关）
    function phaseCn(phase) {
        switch (phase) {
        case "INIT": return "起飞"
        case "RETURN_RTL": return "RTL 返航"
        case "RETURN": return "返航"
        case "ALIGN": return "对准"
        case "DESCEND": return "下降"
        case "CORRECT": return "纠偏"
        case "TERMINAL": return "末端"
        case "DESCEND_BLIND": return "盲降"
        case "REACQ": return "重捕"
        case "HOVER": return "悬停"
        case "LOST": return "丢失"
        case "LAND": return "落地"
        case "DONE": return "完成"
        case "ABORT": return "中止"
        case "IDLE": return "待命"
        // 观测模式（2026-11-29 台架/真机视觉节点接入）：节点在线、检测在跑，
        // 但还没有视觉降落任务（控制环未接管）。与"待命"区分开，不冒充任务进度。
        case "OBSERVE": return "观测"
        case "OFFLINE": return "离线"
        }
        return phase
    }

    // 双尺度用码（伴飞端 PHASE ... TAG big|small；旧版伴飞端不发 → "—"）
    function tagCn(tag) {
        if (tag === "big")
            return "大码"
        if (tag === "small")
            return "小码"
        return "—"
    }

    // 阶段配色：中止/丢失给告警色，完成给强调色，其余常态
    function phaseColor(phase) {
        if (phase === "ABORT" || phase === "LOST" || phase === "OFFLINE")
            return Theme.danger
        if (phase === "DONE")
            return Theme.accent
        if (phase === "HOVER" || phase === "DESCEND_BLIND")
            return Theme.warning
        return Theme.textPrimary
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM
        Text {
            text: "视觉降落"
            font.pixelSize: Theme.fontEmphasis
            font.bold: true
            color: Theme.textSecondary
            Layout.fillWidth: true
        }
        Text {
            // 待命时耗时恒 0 无信息量，改示连接态；任务中/完成后走表
            text: visionLink.phase === "IDLE"
                  ? "伴飞端已连" : "耗时 " + visionLink.taskSeconds + " s"
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: visionLink.phase === "IDLE"
                   ? Theme.accent : Theme.textSecondary
        }
    }

    // 阶段步骤条：当前步 accent 底反白，已过步抬亮，未到步下沉
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceTight
        Repeater {
            model: block.stepNames
            delegate: Rectangle {
                Layout.fillWidth: true
                implicitHeight: 18
                radius: Theme.radiusChip
                color: index === block.currentStep ? Theme.accent
                     : index < block.currentStep ? Theme.surfaceRaised
                     : Theme.fieldBg
                border.width: 1
                border.color: Theme.border
                Text {
                    anchors.centerIn: parent
                    text: modelData
                    font.pixelSize: Theme.fontCaption
                    color: index === block.currentStep
                           ? Theme.accentForeground
                           : index < block.currentStep
                             ? Theme.textSoft : Theme.textSecondary
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM
        Text {
            Layout.fillWidth: true
            text: "阶段 " + block.phaseCn(visionLink.phase)
            color: block.phaseColor(visionLink.phase)
            font.pixelSize: Theme.fontCaption
            elide: Text.ElideRight
        }
        Text {
            text: "用码 " + block.tagCn(visionLink.activeTag)
            color: Theme.textSecondary
            font.pixelSize: Theme.fontCaption
        }
    }

    Text {
        Layout.fillWidth: true
        text: "高度 " + visionLink.altM.toFixed(2) + " m   偏差 "
              + visionLink.errM.toFixed(2) + " m"
        color: Theme.textSecondary
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        elide: Text.ElideRight
    }

    // 入槽结论（伴飞端 DONE 文本，如"入槽偏差 0.005 m OK"）：完成时强调色
    Text {
        Layout.fillWidth: true
        visible: visionLink.lastMessage !== ""
        text: visionLink.lastMessage
        color: visionLink.phase === "DONE" ? Theme.accent : Theme.textSecondary
        font.pixelSize: Theme.fontCaption
        elide: Text.ElideRight
    }

    Accessible.role: Accessible.StaticText
    Accessible.name: "视觉降落，阶段 " + block.phaseCn(visionLink.phase)
                     + "，高度 " + visionLink.altM.toFixed(2) + " 米，偏差 "
                     + visionLink.errM.toFixed(2) + " 米"
}
