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
// 注意：Q_DECLARE_METATYPE 只提供**编译期**的类型 id；按名字解析
// （字符串 SIGNAL()/SLOT()、QML、QMetaObject::invokeMethod、QVariant 按名取类型）
// 还需要运行期 qRegisterMetaType —— 那一处放在 MavlinkLink 的构造函数里。
Q_DECLARE_METATYPE(mavlink_message_t)
