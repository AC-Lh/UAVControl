#pragma once

// 集中 MAVLink 依赖的唯一入口。
// 用 ardupilotmega 而不是 common：ArduPilot 专有指令（如
// MAV_CMD_COMPONENT_ARM_DISARM）只在 ardupilotmega 方言中定义。
//
// 实测结论：多个翻译单元同时包含本头是安全的（库内辅助函数都是 static inline），
// 但仍集中在此处，便于日后更换方言或协议版本。
#include <ardupilotmega/mavlink.h>

#include <QMetaType>

// 让 mavlink_message_t 能进 Qt 的信号槽与 QSignalSpy（测试用）。
Q_DECLARE_METATYPE(mavlink_message_t)
