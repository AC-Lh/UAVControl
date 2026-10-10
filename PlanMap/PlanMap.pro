#-------------------------------------------------
# PlanMap - UAV Ground Control Station
# Qt 5.12.12 / MinGW 7.3.0 64-bit
#-------------------------------------------------

# M2 步骤一完成：QML 已从 Controls 1 迁到 Controls 2，因此不再需要
# legacy 的 widgets / quickwidgets（原工程为 Controls 1 界面而保留）。
# 2026-10-10 重新加回 widgets：qfi 飞行仪表（QGraphicsView 系）必须在
# QApplication 下构造（QWidget 构造时强制检查），QGC 同样是 QApplication+QML。
QT += core gui widgets qml quick quickcontrols2
QT += network          # 在线瓦片 / MAVLink UDP / 视频 UDP
QT += sql              # MBTiles 离线瓦片 (QSQLITE)
QT += positioning      # QGeoCoordinate 大圆距离/方位角
QT += svg              # qfi 仪表的 SVG 表盘 (QSvgRenderer / QGraphicsSvgItem)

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

# QFlightInstruments —— 飞行仪表库（MIT, Marek M. Cel）
#   third_party/QFlightInstruments/{LICENSE,README.md,qfi/}
# 纯 QWidget 系（QGraphicsView + SVG 表盘），源码直接编入本目标（非 DLL，
# MinGW 下 QFI_DLL_SPEC 为空）。QML 封装见 src/ui/QfiQuickInstruments.*。
QFI_DIR = $$THIRD_PARTY/QFlightInstruments/qfi
exists($$QFI_DIR/qfi_EADI.h) {
    # qfi 源码内部 include 带 "qfi/" 前缀（原库 INCLUDEPATH 指向父目录），
    # 封装层（src/ui/QfiQuickInstruments.*）用裸名 include —— 两级路径都要给
    INCLUDEPATH += $$THIRD_PARTY/QFlightInstruments $$QFI_DIR
    HEADERS += \
        $$QFI_DIR/qfi_defs.h \
        $$QFI_DIR/qfi_doxygen.h \
        $$QFI_DIR/qfi_Colors.h \
        $$QFI_DIR/qfi_Fonts.h \
        $$QFI_DIR/qfi_EADI.h \
        $$QFI_DIR/qfi_EHSI.h
    SOURCES += \
        $$QFI_DIR/qfi_Colors.cpp \
        $$QFI_DIR/qfi_Fonts.cpp \
        $$QFI_DIR/qfi_EADI.cpp \
        $$QFI_DIR/qfi_EHSI.cpp
    RESOURCES += $$QFI_DIR/qfi.qrc
} else {
    message("QFlightInstruments not found at $$QFI_DIR -- flight instruments disabled")
}

INCLUDEPATH += $$PWD/src

HEADERS += \
    src/link/mavlinkchannel.h \
    src/link/mavlinklink.h \
    src/control/flightcontrol.h \
    src/control/missioncontrol.h \
    src/control/parametercontrol.h \
    src/core/vehiclestate.h \
    src/core/vehicleregistry.h \
    src/map/tiledownloader.h \
    src/mission/geometryfilehandler.h \
    src/mission/missionfile.h \
    src/ui/QfiQuickInstruments.h

SOURCES += \
    src/main.cpp \
    src/link/mavlinklink.cpp \
    src/control/flightcontrol.cpp \
    src/control/missioncontrol.cpp \
    src/control/parametercontrol.cpp \
    src/core/vehiclestate.cpp \
    src/core/vehicleregistry.cpp \
    src/map/tiledownloader.cpp \
    src/mission/geometryfilehandler.cpp \
    src/mission/missionfile.cpp \
    src/ui/QfiQuickInstruments.cpp

RESOURCES += qml.qrc

win32:RC_FILE = PlanMap.rc

# Default rules for deployment.
qnx: target.path = /tmp/$${TARGET}/bin
else: unix:!android: target.path = /opt/$${TARGET}/bin
!isEmpty(target.path): INSTALLS += target
