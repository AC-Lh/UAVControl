#ifndef SYSTEMTHEME_H
#define SYSTEMTHEME_H

#include <QObject>

// Windows 系统应用主题（深/浅色）探测。
//
// 为什么存在：Qt 5.12 没有 QStyleHints::colorScheme()（Qt 6.5 才引入），
// QML 侧无法感知系统深浅色设置。首次启动（用户尚未手动选过主题）时，
// QML 读取 appUsesDarkTheme 决定初始主题，实现"跟随系统"。
// 用户手动切换后偏好写入 QSettings（Qt.labs.settings），此后本探测值
// 不再参与决策——仅此一次。
//
// 只在构造时读一次注册表，不做运行时监听：主题偏好一旦手动设置就
// 覆盖系统值，监听带来的重绘风暴收益为零。
class SystemThemeProbe : public QObject
{
    Q_OBJECT
    // true = 系统应用处于深色模式；注册表键不存在（旧系统 / 非 Windows）
    // 或读取失败时保持 true —— 深色是本应用既有默认（GCS 野外强光惯例），
    // 探测失败不能把用户丢进一个从未适配过的初始状态。
    Q_PROPERTY(bool appUsesDarkTheme READ appUsesDarkTheme CONSTANT)

public:
    explicit SystemThemeProbe(QObject *parent = nullptr);

    bool appUsesDarkTheme() const { return m_appUsesDarkTheme; }

private:
    bool m_appUsesDarkTheme = true;
};

#endif // SYSTEMTHEME_H
