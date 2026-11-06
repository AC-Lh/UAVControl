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
    // 来源白名单（2026-10-29 评审【中】项）：显式信任集限定"谁有资格建链"
    void whitelistRejectsUnlistedSources();
    void whitelistIgnoresInvalidEntries();
    void lockedPeerTakesPrecedenceOverWhitelist();
    // 串口链路（2026-10-22）：feedBytes 字节流路径（串口 readAll 的
    // 解析复用层，不开真实 COM 口）+ 未编译串口形态的降级语义
    void serialByteStreamFeedsParser();
    void serialByteStreamBadCrcCountsDropped();
    void startSerialWithoutSerialPortBuildFails();
    // 自动识别开关（2026-10-22）：属性往返 + 默认值（探测行为本身
    // 需要真实串口，不在 CI 覆盖）
    void autoConnectFlagRoundTrip();
    // 遥测流请求（2026-10-22）：首条飞控心跳后主动发 REQUEST_DATA_STREAM
    // + SET_MESSAGE_INTERVAL（QGC/MP 同款）
    void requestsTelemetryStreamsAfterFirstHeartbeat();
};
