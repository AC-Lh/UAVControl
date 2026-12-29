QT += quick quickcontrols2 network
CONFIG += c++17 release
CONFIG -= debug_and_release debug_and_release_target
TARGET = hwm-console
TEMPLATE = app
SOURCES += main.cpp uploadbridge.cpp
HEADERS += themesettings.h serversidecar.h uploadbridge.h
RESOURCES += qml.qrc
