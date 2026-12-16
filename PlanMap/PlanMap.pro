#-------------------------------------------------
# PlanMap - UAV Ground Control Station
# Qt 5.12.12 / MinGW 7.3.0 64-bit
#-------------------------------------------------

# M2 步骤一完成：QML 已从 Controls 1 迁到 Controls 2，因此不再需要
# legacy 的 widgets / quickwidgets（原工程为 Controls 1 界面而保留），
# main.cpp 也相应从 QApplication 换回 QGuiApplication。
QT += core gui qml quick quickcontrols2
QT += network          # 在线瓦片 / MAVLink UDP / 视频 UDP
QT += sql              # MBTiles 离线瓦片 (QSQLITE)
QT += positioning      # QGeoCoordinate 大圆距离/方位角

# QtSerialPort：只有串口 MAVLink 链路需要，而 UDP 是主链路，所以缺失时降级而非中断构建。
# 注：Qt 5.12 官方二进制包里 serialport 属于基础包（QtPositioning 的 serialnmea 插件依赖它），
# 因此不会出现在 "Additional Libraries" 列表里 —— 装了基础的 MinGW 64-bit 包就应该有了。
# 这里用 qtHaveModule 探测，装完由编译器给出结论，不必事先猜。
# 这是 Qt 安装内容而非项目依赖，故不用 error()：换了 Qt 精简安装也能出包，
# 但必须在报告里留下痕迹（否则"串口支持"这种能力无从比对）。
qtHaveModule(serialport) {
    QT += serialport
    DEFINES += HAVE_SERIALPORT
    message("PLANMAP-DEP|SERIALPORT|OK|qt-module-present")
} else {
    warning("PLANMAP-DEP|SERIALPORT|DEGRADED|QtSerialPort missing in this Qt install -- serial MAVLink link OFF, UDP link unaffected")
}

TARGET   = PlanMap
TEMPLATE = app
CONFIG  += c++14
DEFINES += QT_DEPRECATED_WARNINGS

#-------------------------------------------------
# 第三方依赖探测：单一真相在 planmap_deps.pri（tests/tests.pro 共用）
# 缺失时的规则（OK / DEGRADED / ERROR）见该文件头注释：
#   · FFmpeg 未安装         → DEGRADED（视频解码关闭），PLANMAP_REQUIRE_FFMPEG=1 可转致命
#   · FFmpeg 半装（有头无库）→ ERROR（否则要到链接期才炸）
#   · MAVLink 头缺失        → ERROR（仓库自带，缺失=checkout 不完整）
#   · OpenSSL DLL 未备      → DEGRADED（只影响运行时在线地图）
# 每行结论都会以 `PLANMAP-DEP|名字|状态|细节` 打印，由脚本落盘成 build-info.txt。
#-------------------------------------------------
PLANMAP_ROOT = $$PWD
include($$PWD/planmap_deps.pri)

INCLUDEPATH += $$PWD/src

HEADERS += \
    src/link/mavlinkchannel.h \
    src/link/mavlinklink.h \
    src/control/flightcontrol.h \
    src/control/missioncontrol.h \
    src/control/parametercontrol.h \
    src/core/chartexporter.h \
    src/core/framelesshelper.h \
    src/core/systemtheme.h \
    src/core/vehiclestate.h \
    src/core/vehicleregistry.h \
    src/map/tiledownloader.h \
    src/mission/geometryfilehandler.h \
    src/mission/missionfile.h \
    src/video/avdecoder.h \
    src/video/rtpdepacketizer.h \
    src/video/rtpsession.h \
    src/video/rtspclient.h \
    src/video/srtreceiver.h \
    src/video/videocontroller.h \
    src/video/videoimageprovider.h

SOURCES += \
    src/main.cpp \
    src/link/mavlinklink.cpp \
    src/control/flightcontrol.cpp \
    src/control/missioncontrol.cpp \
    src/control/parametercontrol.cpp \
    src/core/chartexporter.cpp \
    src/core/framelesshelper.cpp \
    src/core/systemtheme.cpp \
    src/core/vehiclestate.cpp \
    src/core/vehicleregistry.cpp \
    src/map/tiledownloader.cpp \
    src/mission/geometryfilehandler.cpp \
    src/mission/missionfile.cpp \
    src/video/avdecoder.cpp \
    src/video/rtpdepacketizer.cpp \
    src/video/rtpsession.cpp \
    src/video/rtspclient.cpp \
    src/video/srtreceiver.cpp \
    src/video/videocontroller.cpp \
    src/video/videoimageprovider.cpp

RESOURCES += qml.qrc

# 无边框窗口（framelesshelper）：DWM 边框色/延伸控制
# dwmapi 只在 Windows 上存在，必须加 win32: 守卫 —— 否则在非 Windows 目标上
# qmake 通过、链接期报 "cannot find -ldwmapi"，属于平台判定缺失而非依赖问题。
win32: LIBS += -ldwmapi

# Windows 资源：清单 + VERSIONINFO（版本号唯一来源是 planmap_version.h，
# .rc 里只引用宏、不写数字；tools/version.ps1 会比对文件与 exe 的版本）。
win32:RC_FILE = PlanMap.rc

# 非 Windows 目标（本工程未支持）：明确在 qmake 阶段就给出结论，
# 而不是让它带着 Windows 专属实现走到链接期失败。
!win32: warning("PLANMAP-DEP|PLATFORM|DEGRADED|non-Windows target -- PlanMap targets win32 only (frameless window/DWM/hardware decode paths are Windows specific)")

# Default rules for deployment.
qnx: target.path = /tmp/$${TARGET}/bin
else: unix:!android: target.path = /opt/$${TARGET}/bin
!isEmpty(target.path): INSTALLS += target
