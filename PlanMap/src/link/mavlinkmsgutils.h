#pragma once

// MAVLink 入站报文的共用小工具（R8 2026-12-03 去重）。
//
// 边界（刻意收窄）：这里只放**纯函数**——目标机匹配与 ACK 结果文案。
// 各控制类的超时/重试/待接受状态机仍归各自所有，本文件不接管任何状态、
// 不发信号、不持有报文。原文案逐字保留：ACK 文案是界面可见行为，统一
// 收敛只能收在"原本就同文"的表上，不能顺手改措辞。
#include "mavlinkchannel.h"

#include <QString>

namespace MavlinkMsgUtils {

// 只认目标飞机主组件：sysid 防多机串扰，compid 防同机云台/相机等组件的
// ACK 串扰状态机。四个控制类的 handleMessage 首行判据统一走这里。
inline bool fromTarget(const mavlink_message_t &message, quint8 targetSysid,
                       quint8 targetComponent)
{
    return message.sysid == targetSysid
        && message.compid == targetComponent;
}

// 飞行/引导控制的 COMMAND_ACK 失败文案（FlightControl 与 GuidedControl
// 原本逐字相同的那张表）。
inline QString flightAckText(uint8_t result)
{
    switch (result) {
    case MAV_RESULT_TEMPORARILY_REJECTED:
        return QStringLiteral("暂时拒绝");
    case MAV_RESULT_DENIED:
        return QStringLiteral("拒绝");
    case MAV_RESULT_UNSUPPORTED:
        return QStringLiteral("不支持");
    case MAV_RESULT_FAILED:
        return QStringLiteral("执行失败");
    default:
        return QStringLiteral("失败");
    }
}

// 罗盘校准的 COMMAND_ACK 文案：比飞行控制多"已接受/执行中"与未知码兜底
//（校准的三段状态机需要把 IN_PROGRESS 也讲清楚）。
inline QString compassAckText(uint8_t result)
{
    switch (result) {
    case MAV_RESULT_ACCEPTED:
        return QStringLiteral("已接受");
    case MAV_RESULT_TEMPORARILY_REJECTED:
        return QStringLiteral("暂时拒绝");
    case MAV_RESULT_DENIED:
        return QStringLiteral("被拒绝");
    case MAV_RESULT_UNSUPPORTED:
        return QStringLiteral("不支持");
    case MAV_RESULT_FAILED:
        return QStringLiteral("执行失败");
    case MAV_RESULT_IN_PROGRESS:
        return QStringLiteral("执行中");
    default:
        return QStringLiteral("未知结果(%1)").arg(result);
    }
}

// 任务协议 MISSION_ACK 的结果码文案（MissionControl 上传/下载/清除共用）。
inline QString missionAckText(uint8_t type)
{
    switch (type) {
    case MAV_MISSION_ERROR:
        return QStringLiteral("通用错误");
    case MAV_MISSION_UNSUPPORTED_FRAME:
        return QStringLiteral("坐标系不受支持");
    case MAV_MISSION_UNSUPPORTED:
        return QStringLiteral("命令不受支持");
    case MAV_MISSION_NO_SPACE:
        return QStringLiteral("飞控存储空间不足");
    case MAV_MISSION_INVALID:
        return QStringLiteral("任务项内容无效");
    default:
        return QStringLiteral("错误码 %1").arg(type);
    }
}

} // namespace MavlinkMsgUtils
