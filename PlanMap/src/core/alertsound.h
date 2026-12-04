#pragma once

#include <QObject>

// UX-EM-04：可配声音提示（默认仅致命）。
//
// 为什么不用 QtMultimedia：本项目只发 Windows 桌面（无边框窗口依赖 Win32），
// 引入 multimedia 模块要同步改 deploy 脚本与三方 DLL 清单，收益不抵成本。
// 直接用系统提示音（MessageBeep）——无音频资源、无混音设备依赖，静默/夜间
// 场景由 QML 侧"声音提示"三档（关闭/仅致命/全部）控制。
//
// 职责边界：本类只负责"响"；去重（同一告警 30s 一次）、档位判定、
// 伴飞端阶段不发声等策略全部在 QML 的 noteAlarmSounds() 单一入口。
class AlertSound : public QObject
{
    Q_OBJECT
    // 平台是否具备系统提示音（非 Windows 恒 false：不伪装支持）
    Q_PROPERTY(bool available READ available CONSTANT)

public:
    explicit AlertSound(QObject *parent = nullptr);

    bool available() const;

    // level: 2 = fatal（双响）/ 1 = warn（单响）
    Q_INVOKABLE void play(int level);
};
