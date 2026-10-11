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
    void heartbeatMakesLinkConnected();
    void linkGoesLostAfterHeartbeatTimeout();
    void sendsGcsHeartbeatToLearnedPeer();
    void sendsMessageToLearnedPeer();
    void sendMessageFailsWithoutLearnedPeer();
    // 锁定对端：入站仅接受配置源，其余丢弃（防伪造心跳劫持指令目标）
    void lockedPeerRejectsForeignSources();
    void ipOnlyLockAcceptsAnySourcePortFromSameHost();
    void mavlinkPeerEnvVarLocksPeer();
    void stopClearsPeerLock();
};
