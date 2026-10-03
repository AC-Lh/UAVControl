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
INCLUDEPATH += $$PWD/../src/link/mavlink

HEADERS += \
    tst_smoke.h \
    tst_mavlinklink.h \
    ../src/link/mavlinkchannel.h \
    ../src/link/mavlinklink.h

SOURCES += \
    main.cpp \
    tst_smoke.cpp \
    tst_mavlinklink.cpp \
    ../src/link/mavlinklink.cpp
