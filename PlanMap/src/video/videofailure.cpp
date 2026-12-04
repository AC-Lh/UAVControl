#include "videofailure.h"

#include <QMetaType>

void registerVideoFailureMetaType()
{
    // SrtReceiver::failed 从工作线程发到 GUI 线程，必须注册 metatype，
    // 否则 queued connection 会丢弃该信号。
    qRegisterMetaType<VideoFailure>("VideoFailure");
}
