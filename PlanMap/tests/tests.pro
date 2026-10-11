# PlanMap 单元测试（QtTest，控制台程序）
QT += core network testlib
QT -= gui
CONFIG += console c++14
CONFIG -= app_bundle
TEMPLATE = app
TARGET = planmap_tests

INCLUDEPATH += $$PWD/../src
INCLUDEPATH += $$PWD/../src/link
INCLUDEPATH += $$PWD/../src/core
INCLUDEPATH += $$PWD/../src/control
INCLUDEPATH += $$PWD/../src/map
INCLUDEPATH += $$PWD/../src/link/mavlink

HEADERS += \
    tst_smoke.h \
    tst_mavlinklink.h \
    tst_vehiclestate.h \
    tst_vehicleregistry.h \
    tst_mapqml.h \
    tst_flightcontrol.h \
    tst_missioncontrol.h \
    tst_parametercontrol.h \
    tst_tiledownloader.h \
    tst_chartexporter.h \
    ../src/link/mavlinkchannel.h \
    ../src/link/mavlinklink.h \
    ../src/core/vehiclestate.h \
    ../src/core/vehicleregistry.h \
    ../src/core/chartexporter.h \
    ../src/control/flightcontrol.h \
    ../src/control/missioncontrol.h \
    ../src/control/parametercontrol.h \
    ../src/map/tiledownloader.h

SOURCES += \
    main.cpp \
    tst_smoke.cpp \
    tst_mavlinklink.cpp \
    tst_vehiclestate.cpp \
    tst_vehicleregistry.cpp \
    tst_mapqml.cpp \
    tst_flightcontrol.cpp \
    tst_missioncontrol.cpp \
    tst_parametercontrol.cpp \
    tst_tiledownloader.cpp \
    tst_chartexporter.cpp \
    ../src/link/mavlinklink.cpp \
    ../src/core/vehiclestate.cpp \
    ../src/core/vehicleregistry.cpp \
    ../src/core/chartexporter.cpp \
    ../src/control/flightcontrol.cpp \
    ../src/control/missioncontrol.cpp \
    ../src/control/parametercontrol.cpp \
    ../src/map/tiledownloader.cpp

RESOURCES += ../qml.qrc