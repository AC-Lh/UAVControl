#pragma once

#include <QObject>

class TestSmoke : public QObject
{
    Q_OBJECT
private slots:
    void mavlinkHeaderIsUsable();
    void heartbeatRoundTrips();
};
