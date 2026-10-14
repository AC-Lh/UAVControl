#include "systemtheme.h"

#include <QSettings>
#include <QVariant>

SystemThemeProbe::SystemThemeProbe(QObject *parent)
    : QObject(parent)
{
    // Windows 10 1809+ 的"应用模式"开关落在这个注册表键：
    //   AppsUseLightTheme = 1  → 系统应用用浅色
    //   AppsUseLightTheme = 0  → 系统应用用深色
    // 键缺失时 value() 返回无效 QVariant，保持默认深色（见头文件注释）。
    QSettings personalize(
        QStringLiteral("HKEY_CURRENT_USER\\Software\\Microsoft"
                       "\\Windows\\CurrentVersion\\Themes\\Personalize"),
        QSettings::NativeFormat);
    const QVariant appsLight = personalize.value(
        QStringLiteral("AppsUseLightTheme"));
    if (appsLight.isValid())
        m_appUsesDarkTheme = (appsLight.toInt() == 0);
}
