#-------------------------------------------------
# PlanMapRecorder - 多路组播数据记录 / 回放器
# Qt 5.12.12 / MinGW 7.3.0 64-bit
#
# 独立程序（2026-12-22 需求）：按配置表把多路组播（视频 / 下行 / 上行）
# 原样记录成 500MB 分块的 bin 文件，并可把记录按原始时间戳重发回目的组播。
# 与 PlanMap / PlanMapPlayer 完全解耦，不依赖 FFmpeg 与 MAVLink。
#-------------------------------------------------

QT += core gui qml quick quickcontrols2 network

TARGET   = PlanMapRecorder
TEMPLATE = app
CONFIG  += c++14
CONFIG  -= app_bundle
DEFINES += QT_DEPRECATED_WARNINGS

INCLUDEPATH += $$PWD/src

HEADERS += \
    src/linkchannel.h \
    src/recordengine.h \
    src/replayplayer.h

SOURCES += \
    main.cpp \
    src/linkchannel.cpp \
    src/recordengine.cpp \
    src/replayplayer.cpp

RESOURCES += qml.qrc

# DPI 感知清单：与地面站一致。缺它时在系统缩放 ≠100% 的机器上，
# Qt 平台插件会初始化失败（"no Qt platform plugin could be initialized"）。
win32:RC_FILE = PlanMapRecorder.rc

# Default rules for deployment.
qnx: target.path = /tmp/$${TARGET}/bin
else: unix:!android: target.path = /opt/$${TARGET}/bin
!isEmpty(target.path): INSTALLS += target
