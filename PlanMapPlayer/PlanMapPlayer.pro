#-------------------------------------------------
# PlanMapPlayer - 飞行数据 + 图传 独立复盘播放器
# Qt 5.12.12 / MinGW 7.3.0 64-bit
#
# 与地面站 PlanMap 解耦：单独程序，双击即可复盘一次飞行。
# 复用地面站的解算/回放源码（同一套代码，结果一致），只新增
# SessionPlayer（25 帧同步驱动）与本程序自己的 QML 界面。
#-------------------------------------------------

QT += core gui qml quick quickcontrols2

TARGET   = PlanMapPlayer
TEMPLATE = app
CONFIG  += c++14
DEFINES += QT_DEPRECATED_WARNINGS

# 复用地面站源码目录（不复制，避免两套实现漂移）
PLANMAP_SRC = $$PWD/../PlanMap/src

# FFmpeg：与地面站同一份 third_party（视频解码）
FFMPEG_DIR = $$PWD/../PlanMap/third_party/ffmpeg
exists($$FFMPEG_DIR/include/libavcodec/avcodec.h) {
    DEFINES     += HAVE_FFMPEG
    INCLUDEPATH += $$FFMPEG_DIR/include
    LIBS        += -L$$FFMPEG_DIR/lib -lavcodec -lavformat -lavutil -lswscale -lswresample
} else {
    message("FFmpeg not found at $$FFMPEG_DIR -- video decoding disabled")
}

# MAVLink：header-only（解析 tlog 报文）
MAVLINK_DIR = $$PLANMAP_SRC/link/mavlink
exists($$MAVLINK_DIR/common/mavlink.h) {
    DEFINES     += HAVE_MAVLINK
    INCLUDEPATH += $$MAVLINK_DIR
} else {
    message("MAVLink headers not found in $$MAVLINK_DIR -- replay disabled")
}

INCLUDEPATH += $$PLANMAP_SRC
INCLUDEPATH += $$PWD

HEADERS += \
    $$PLANMAP_SRC/core/apppaths.h \
    $$PLANMAP_SRC/core/replayengine.h \
    $$PLANMAP_SRC/core/vehiclestate.h \
    $$PLANMAP_SRC/video/avdecoder.h \
    $$PLANMAP_SRC/player/sessionplayer.h

SOURCES += \
    main.cpp \
    $$PLANMAP_SRC/core/apppaths.cpp \
    $$PLANMAP_SRC/core/replayengine.cpp \
    $$PLANMAP_SRC/core/vehiclestate.cpp \
    $$PLANMAP_SRC/video/avdecoder.cpp \
    $$PLANMAP_SRC/player/sessionplayer.cpp

RESOURCES += qml.qrc

# DPI 感知清单：与地面站一致。缺它时在系统缩放 ≠100% 的机器上，
# Qt 平台插件会初始化失败（"no Qt platform plugin could be initialized"）。
win32:RC_FILE = PlanMapPlayer.rc

# Default rules for deployment.
qnx: target.path = /tmp/$${TARGET}/bin
else: unix:!android: target.path = /opt/$${TARGET}/bin
!isEmpty(target.path): INSTALLS += target
