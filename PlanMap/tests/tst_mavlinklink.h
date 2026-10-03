#pragma once

#include <QObject>

class TestMavlinkLink : public QObject
{
    Q_OBJECT
private slots:
    void parsesSingleHeartbeat();
    void ignoresGarbageWithoutCountingAMessage();
    void parsesByteByByteDelivery();
    void parsesTwoMessagesInOneDatagram();
    void countsDroppedFramesOnBadCrc();
};
