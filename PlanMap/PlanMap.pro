#-------------------------------------------------
# PlanMap - UAV Ground Control Station
# Qt 5.12.12 / MinGW 7.3.0 64-bit
#-------------------------------------------------

# M2 步骤一完成：QML 已从 Controls 1 迁到 Controls 2，因此不再需要
# legacy 的 widgets / quickwidgets（原工程为 Controls 1 界面而保留），
# main.cpp 也相应从 QApplication 换回 QGuiApplication。
QT += core gui qml quick quickcontrols2
QT += network          # 在线瓦片 / MAVLink UDP / 视频 UDP
QT += concurrent       # P-1：ICMP RTT 探测移出 GUI 线程
QT += sql              # MBTiles 离线瓦片 (QSQLITE)
QT += positioning      # QGeoCoordinate 大圆距离/方位角

# QtSerialPort：只有串口 MAVLink 链路需要，而 UDP 是主链路，所以缺失时降级而非中断构建。
# 注：Qt 5.12 官方二进制包里 serialport 属于基础包（QtPositioning 的 serialnmea 插件依赖它），
# 因此不会出现在 "Additional Libraries" 列表里 —— 装了基础的 MinGW 64-bit 包就应该有了。
# 这里用 qtHaveModule 探测，装完由编译器给出结论，不必事先猜。
qtHaveModule(serialport) {
    QT += serialport
    DEFINES += HAVE_SERIALPORT
} else {
    message("QtSerialPort unavailable -- serial MAVLink link disabled; UDP link unaffected")
}

TARGET   = PlanMap
TEMPLATE = app
CONFIG  += c++14
DEFINES += QT_DEPRECATED_WARNINGS

#-------------------------------------------------
# 第三方依赖：缺失时自动降级，保证骨架始终可编译
#-------------------------------------------------
THIRD_PARTY = $$PWD/third_party

# FFmpeg —— M5 视频解码需要。
# 放置 MinGW 版共享库（ffmpeg-*-win64-shared）到：
#   third_party/ffmpeg/include/  (libavcodec/avcodec.h 等)
#   third_party/ffmpeg/lib/      (libavcodec.dll.a 等)
#   third_party/ffmpeg/bin/      (avcodec-*.dll 等，运行时需拷到 exe 旁)
FFMPEG_DIR = $$THIRD_PARTY/ffmpeg
exists($$FFMPEG_DIR/include/libavcodec/avcodec.h) {
    DEFINES     += HAVE_FFMPEG
    INCLUDEPATH += $$FFMPEG_DIR/include
    LIBS        += -L$$FFMPEG_DIR/lib -lavcodec -lavformat -lavutil -lswscale -lswresample
} else {
    message("FFmpeg not found at $$FFMPEG_DIR -- video decoding disabled (M5)")
}

# MAVLink —— header-only C，用 mavgen 从官方 common.xml 生成后放入
#   src/link/mavlink/common/mavlink.h
MAVLINK_DIR = $$PWD/src/link/mavlink
exists($$MAVLINK_DIR/common/mavlink.h) {
    DEFINES     += HAVE_MAVLINK
    INCLUDEPATH += $$MAVLINK_DIR
} else {
    message("MAVLink headers not found in $$MAVLINK_DIR -- telemetry disabled (M3)")
}

INCLUDEPATH += $$PWD/src

HEADERS += \
    src/link/mavlinkchannel.h \
    src/link/mavlinklink.h \
    src/link/linkmanager.h \
    src/control/flightcontrol.h \
    src/control/guidedcontrol.h \
    src/control/missioncontrol.h \
    src/control/parametercontrol.h \
    src/control/compasscalibration.h \
    src/control/visionlink.h \
    src/control/rcinput.h \
    src/core/chartexporter.h \
    src/core/apppaths.h \
    src/core/flightrecorder.h \
    src/core/replayengine.h \
    src/core/serviceassembly.h \
    src/core/startupconfig.h \
    src/player/sessionplayer.h \
    src/core/alertsound.h \
    src/core/framelesshelper.h \
    src/core/systemtheme.h \
    src/core/vehiclestate.h \
    src/core/vehicleregistry.h \
    src/map/tiledownloader.h \
    src/map/tilecachestack.h \
    src/mission/geometryfilehandler.h \
    src/mission/missionfile.h \
    src/video/avdecoder.h \
    src/video/clocksync.h \
    src/video/playbackcontroller.h \
    src/video/rtpdepacketizer.h \
    src/video/rtpsession.h \
    src/video/rtspclient.h \
    src/video/srtreceiver.h \
    src/video/videocontroller.h \
    src/video/videofailure.h \
    src/video/videoimageprovider.h \
    src/video/videorecorder.h

SOURCES += \
    src/main.cpp \
    src/link/mavlinklink.cpp \
    src/link/linkmanager.cpp \
    src/control/flightcontrol.cpp \
    src/control/guidedcontrol.cpp \
    src/control/missioncontrol.cpp \
    src/control/parametercontrol.cpp \
    src/control/compasscalibration.cpp \
    src/control/visionlink.cpp \
    src/control/rcinput.cpp \
    src/core/chartexporter.cpp \
    src/core/apppaths.cpp \
    src/core/flightrecorder.cpp \
    src/core/replayengine.cpp \
    src/core/serviceassembly.cpp \
    src/core/startupconfig.cpp \
    src/player/sessionplayer.cpp \
    src/core/alertsound.cpp \
    src/core/framelesshelper.cpp \
    src/core/systemtheme.cpp \
    src/core/vehiclestate.cpp \
    src/core/vehicleregistry.cpp \
    src/map/tiledownloader.cpp \
    src/map/tilecachestack.cpp \
    src/mission/geometryfilehandler.cpp \
    src/mission/missionfile.cpp \
    src/video/avdecoder.cpp \
    src/video/clocksync.cpp \
    src/video/playbackcontroller.cpp \
    src/video/rtpdepacketizer.cpp \
    src/video/rtpsession.cpp \
    src/video/rtspclient.cpp \
    src/video/srtreceiver.cpp \
    src/video/videocontroller.cpp \
    src/video/videofailure.cpp \
    src/video/videoimageprovider.cpp \
    src/video/videorecorder.cpp

RESOURCES += qml.qrc

# 无边框窗口（framelesshelper）：DWM 边框色/延伸控制
LIBS += -ldwmapi

# 遥控器/手柄输入（rcinput）：WinMM 的 joyGetPosEx 读 HID 摇杆（RC 发射机
# USB 摇杆模式），XInput 走 LoadLibrary 动态加载，不在这里链接。
win32:LIBS += -lwinmm
# 链路页网络 RTT（ICMP echo，LinkManager）
win32:LIBS += -liphlpapi -lws2_32

win32:RC_FILE = PlanMap.rc

# Default rules for deployment.
qnx: target.path = /tmp/$${TARGET}/bin
else: unix:!android: target.path = /opt/$${TARGET}/bin
!isEmpty(target.path): INSTALLS += target
