#include "alertsound.h"

#include <QTimer>

#ifdef Q_OS_WIN
#  include <windows.h>
#endif

AlertSound::AlertSound(QObject *parent)
    : QObject(parent)
{
}

bool AlertSound::available() const
{
#ifdef Q_OS_WIN
    return true;
#else
    return false;
#endif
}

void AlertSound::play(int level)
{
#ifdef Q_OS_WIN
    if (level >= 2) {
        // fatal：双响（第二声延迟 200ms 异步补，不能阻塞 GUI 线程）
        MessageBeep(MB_ICONHAND);
        QTimer::singleShot(200, this, []() { MessageBeep(MB_ICONHAND); });
    } else {
        MessageBeep(MB_ICONEXCLAMATION);
    }
#else
    Q_UNUSED(level);
#endif
}
