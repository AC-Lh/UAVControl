#pragma once

#include <QObject>
#include <QSettings>

// 主题偏好持久化：QSettings 存储，支持 HWM_THEME=dark|light 环境变量覆盖（便于测试/演示）。
class ThemeSettings : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool dark READ dark WRITE setDark NOTIFY darkChanged)

public:
    explicit ThemeSettings(QObject *parent = nullptr) : QObject(parent)
    {
        QSettings settings;
        m_dark = settings.value(QStringLiteral("ui/darkTheme"), false).toBool();
        const QString envTheme = qEnvironmentVariable("HWM_THEME").trimmed().toLower();
        if (envTheme == QLatin1String("dark"))
            m_dark = true;
        else if (envTheme == QLatin1String("light"))
            m_dark = false;
    }

    bool dark() const { return m_dark; }

    void setDark(bool value)
    {
        if (m_dark == value)
            return;
        m_dark = value;
        QSettings settings;
        settings.setValue(QStringLiteral("ui/darkTheme"), m_dark);
        emit darkChanged();
    }

signals:
    void darkChanged();

private:
    bool m_dark = false;
};
