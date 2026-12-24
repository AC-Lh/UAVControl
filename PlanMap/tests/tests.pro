# PlanMap 单元测试（QtTest，控制台程序）
# QT += gui：视频链路测试需要 QImage（AvDecoder/VideoController 输出）。
# QT += qml：P2 双主题的 Theme 运行时探针用 QQmlComponent 真实例化
# 单例（文本契约测试抓不住 Behavior/Qt.color 的运行时错误）。
# QT += quick：PlaybackController 的帧供给器要实现 QQuickImageProvider
#（QtQuick 模块）。测试进程仍走 offscreen，不创建窗口，只为链接符号。
QT += core gui network testlib qml quick
QT += concurrent
CONFIG += console c++14
CONFIG -= app_bundle
TEMPLATE = app
TARGET = planmap_tests

INCLUDEPATH += $$PWD/../src
INCLUDEPATH += $$PWD/../src/link
INCLUDEPATH += $$PWD/../src/core
INCLUDEPATH += $$PWD/../src/control
INCLUDEPATH += $$PWD/../src/map
INCLUDEPATH += $$PWD/../src/mission
INCLUDEPATH += $$PWD/../src/video
INCLUDEPATH += $$PWD/../src/link/mavlink

# FFmpeg —— 与 PlanMap.pro 同款探测；缺失时 AvDecoder 走桩分支，
# 解码用例自动 QSKIP，协议栈用例照常执行。
FFMPEG_DIR = $$PWD/../third_party/ffmpeg
exists($$FFMPEG_DIR/include/libavcodec/avcodec.h) {
    DEFINES     += HAVE_FFMPEG
    INCLUDEPATH += $$FFMPEG_DIR/include
    LIBS        += -L$$FFMPEG_DIR/lib -lavformat -lavcodec -lavutil -lswscale
} else {
    message("FFmpeg not found in tests -- decoder cases will skip")
}

# 遥控器输入（rcinput）的 WinMM 摇杆接口；XInput 走动态加载不在此链接
win32:LIBS += -lwinmm
win32:LIBS += -liphlpapi -lws2_32

HEADERS += \
    tst_smoke.h \
    tst_mavlinklink.h \
    tst_vehiclestate.h \
    tst_vehicleregistry.h \
    tst_mapqml.h \
    tst_flightcontrol.h \
    tst_guidedcontrol.h \
    tst_rcinput.h \
    tst_visionlink.h \
    tst_missioncontrol.h \
    tst_missionfile.h \
    tst_parametercontrol.h \
    tst_compasscalibration.h \
    tst_linkmanager.h \
    tst_tiledownloader.h \
    tst_chartexporter.h \
    tst_rtspclient.h \
    tst_rtpsession.h \
    tst_rtpdepacketizer.h \
    tst_avdecoder.h \
    tst_videocontroller.h \
    tst_srtreceiver.h \
    tst_videorecorder.h \
    tst_replayengine.h \
    rtspservermock.h \
    ../src/link/mavlinkchannel.h \
    ../src/link/mavlinklink.h \
    ../src/link/linkmanager.h \
    ../src/core/vehiclestate.h \
    ../src/core/vehicleregistry.h \
    ../src/core/chartexporter.h \
    ../src/core/apppaths.h \
    ../src/core/startupconfig.h \
    ../src/core/replayengine.h \
    ../src/core/flightrecorder.h \
    ../src/control/flightcontrol.h \
    ../src/control/guidedcontrol.h \
    ../src/control/rcinput.h \
    ../src/control/visionlink.h \
    ../src/control/missioncontrol.h \
    ../src/mission/missionfile.h \
    ../src/control/parametercontrol.h \
    ../src/control/compasscalibration.h \
    ../src/map/tiledownloader.h \
    ../src/video/avdecoder.h \
    ../src/video/rtpdepacketizer.h \
    ../src/video/rtpsession.h \
    ../src/video/rtspclient.h \
    ../src/video/srtreceiver.h \
    ../src/video/videocontroller.h \
    ../src/video/videofailure.h \
    ../src/video/clocksync.h \
    ../src/video/videorecorder.h \
    ../src/player/sessionplayer.h \
    ../src/video/playbackcontroller.h

SOURCES += \
    main.cpp \
    tst_smoke.cpp \
    tst_mavlinklink.cpp \
    tst_vehiclestate.cpp \
    tst_vehicleregistry.cpp \
    tst_mapqml.cpp \
    tst_flightcontrol.cpp \
    tst_guidedcontrol.cpp \
    tst_rcinput.cpp \
    tst_visionlink.cpp \
    tst_missioncontrol.cpp \
    tst_missionfile.cpp \
    tst_parametercontrol.cpp \
    tst_compasscalibration.cpp \
    tst_linkmanager.cpp \
    tst_tiledownloader.cpp \
    tst_chartexporter.cpp \
    tst_rtspclient.cpp \
    tst_rtpsession.cpp \
    tst_rtpdepacketizer.cpp \
    tst_avdecoder.cpp \
    tst_videocontroller.cpp \
    tst_srtreceiver.cpp \
    tst_videorecorder.cpp \
    tst_replayengine.cpp \
    ../src/link/mavlinklink.cpp \
    ../src/link/linkmanager.cpp \
    ../src/core/vehiclestate.cpp \
    ../src/core/vehicleregistry.cpp \
    ../src/core/chartexporter.cpp \
    ../src/core/apppaths.cpp \
    ../src/core/startupconfig.cpp \
    ../src/core/replayengine.cpp \
    ../src/core/flightrecorder.cpp \
    ../src/control/flightcontrol.cpp \
    ../src/control/guidedcontrol.cpp \
    ../src/control/rcinput.cpp \
    ../src/control/visionlink.cpp \
    ../src/control/missioncontrol.cpp \
    ../src/mission/missionfile.cpp \
    ../src/control/parametercontrol.cpp \
    ../src/control/compasscalibration.cpp \
    ../src/map/tiledownloader.cpp \
    ../src/video/avdecoder.cpp \
    ../src/video/rtpdepacketizer.cpp \
    ../src/video/rtpsession.cpp \
    ../src/video/rtspclient.cpp \
    ../src/video/srtreceiver.cpp \
    ../src/video/videocontroller.cpp \
    ../src/video/videofailure.cpp \
    ../src/video/clocksync.cpp \
    ../src/video/videorecorder.cpp \
    ../src/player/sessionplayer.cpp \
    ../src/video/playbackcontroller.cpp

RESOURCES += ../qml.qrc
