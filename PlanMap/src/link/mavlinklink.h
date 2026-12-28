#pragma once

#include "mavlinkchannel.h"

#include <QElapsedTimer>
#include <QHostAddress>
#include <QHostInfo>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVector>

class QUdpSocket;
class QTimer;
#ifdef HAVE_SERIALPORT
// 槽签名用嵌套枚举 QSerialPort::SerialError，前置声明不够（嵌套类型
// 访问要求完整定义），条件包含——只在串口形态付出这份编译开销
#include <QSerialPort>
class QThread;
#endif

#ifdef HAVE_SERIALPORT
// 串口自动识别探测 worker（QGC autoconnect 惯例）。独立线程运行：
// 串口枚举（availablePorts 的驱动属性查询）与试探 open 在真机环境
// 可能秒级阻塞甚至挂起（USB CDC 驱动实测把主线程挂死——2026-10-22
// 冒烟 Responding=False 实证），绝不能在主线程做。worker 内自持
// 轮询/试探/心跳窗状态机，任意有效 MAVLink 帧即确认并发信号回
// 主线程正式建链。
class MavlinkProbeWorker : public QObject
{
    Q_OBJECT
public:
    explicit MavlinkProbeWorker(QObject *parent = nullptr);

public slots:
    void setEnabled(bool on);   // 开关（启停轮询，跨线程队列调用）
    void stopProbing();         // 正式建链/关停时中止在途试探
signals:
    void probeConfirmed(const QString &portName, int baudRate);
private slots:
    void probeTick();
    void probeTimeout();
    void onReadyRead();
private:
    // 子对象（串口/定时器）必须在 worker 线程内创建：moveToThread 只移动
    // worker 本身，构造期 new 的子对象留在主线程，定时器就会回到主线程
    // 跑——探测又变成阻塞 GUI（本次修复前的实际行为）
    void ensureProbeObjects();
    bool probeIsCandidate(const QSerialPortInfo &info) const;
    bool probeStartCandidate(const QString &portName, int baudRate);
    void probeStartNext();
    QSerialPort *m_serial = nullptr;   // 试探口（worker 线程内使用）
    QTimer *m_tick = nullptr;          // 2s 轮询驱动
    QTimer *m_wait = nullptr;          // 单口试探 1.5s 心跳窗（单发）
    QStringList m_queue;               // 待试探 "port|baud" 队列
    QString m_probingPort;             // 试探中的口（空 = 空闲）
    int m_probingBaud = 0;
    // 探测心跳的发送序列号状态：必须用 worker 本地 status，不能借道
    // MAVLINK_COMM_0——pack() 内部固定用全局 COMM_0 的 current_tx_seq，
    // 与主线程心跳/控制指令并发读改写会产生重复 seq（2026-12-02 审查 S-04）
    mavlink_status_t m_txStatus{};
    bool m_enabled = false;
};
#endif

// 链路层：只负责"字节 ↔ 报文"，不含任何业务语义（不知道什么是姿态、航点）。
// 双传输后端（2026-10-22 串口链路落地）：
//   · UDP —— 现状语义。上行一律发往从入站数据报学到的 peer —— 上游转发器（mavlink-routerd）的
//     --out 使用临时源端口且不监听 14550，所以不能假定对端端口固定；
//   · 串口（HAVE_SERIALPORT 条件编译）—— 数传电台/机载电脑串口直连。
//     流式设备无数据报边界（mavlink_parse_char 天然按字节流解析）、
//     无 peer 概念（上行直接 write，GCS 心跳开出即可发）。
// 两条路径共用同一段字节→报文解析循环 feedBytes()（统计/心跳判定/信号）；
// 心跳状态机（Bound/Connected/Lost）与统计对调用方完全同构——业务层与
// QML 消费面（messageReceived/sendMessage/linkState 契约）不感知传输类型。
class MavlinkLink : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int linkState READ linkState NOTIFY linkStateChanged)
    // 当前监听端口（0 = 未监听）。随 linkState 变化通知——端口只在
    // start/stop 时改变，二者必然伴随状态迁移，不必单开信号。
    Q_PROPERTY(quint16 listenPort READ listenPort NOTIFY linkStateChanged)
    Q_PROPERTY(QString peerText READ peerText NOTIFY peerChanged)
    // 当前传输后端（0=UDP / 1=串口）。用户选择的模式：stop() 不复位，
    // 由下一次 start()/startSerial() 改写（QML 重连按钮按它分流）。
    Q_PROPERTY(int transport READ transport NOTIFY transportChanged)
    // 编译形态是否含串口支持（tests.pro 故意不链 serialport → false，
    // 正好覆盖 QML 侧"串口档隐藏"分支）
    Q_PROPERTY(bool serialAvailable READ serialAvailable CONSTANT)
    // 串口自动识别（QGC autoconnect 惯例）：UDP 传输未连上心跳时，后台
    // 轮询枚举串口并以常见波特率试探（打开→发 GCS 心跳→1.5s 内收到
    // 有效 MAVLink 帧即确认），确认后自动 startSerial 建链。
    // 默认 false，由 QML appSettings.mavlinkAutoConnect 驱动。
    Q_PROPERTY(bool autoConnectEnabled READ autoConnectEnabled
               WRITE setAutoConnectEnabled NOTIFY autoConnectEnabledChanged)
    Q_PROPERTY(qulonglong packetsReceived READ packetsReceived NOTIFY statisticsChanged)
    Q_PROPERTY(qulonglong packetsDropped READ packetsDropped NOTIFY statisticsChanged)
    Q_PROPERTY(qulonglong packetsRejected READ packetsRejected NOTIFY statisticsChanged)

public:
    enum LinkState {
        Disconnected = 0, // 未监听
        Bound,            // 已绑定端口/串口已开，尚无心跳
        Connected,        // 心跳正常
        Lost              // 曾经连上，心跳超时
    };
    Q_ENUM(LinkState)

    enum Transport {
        Udp = 0,
        Serial = 1
    };
    Q_ENUM(Transport)

    explicit MavlinkLink(QObject *parent = nullptr);
    ~MavlinkLink() override;

    // port = 0 时由系统分配（测试用）；返回是否绑定成功。
    // Q_INVOKABLE：设置页改端口后原地重启（无需重启整个程序）。
    Q_INVOKABLE bool start(quint16 port = 14550);
    // 串口链路（portName 如 "COM5"，baudRate 数传惯例 57600；固定 8N1
    // 无流控）。未编译串口支持 / 端口名空 / 打开失败返回 false。
    Q_INVOKABLE bool startSerial(const QString &portName, int baudRate);
    Q_INVOKABLE void stop();
    // 系统可用串口清单（[{name, description}]，QML 下拉数据源）；
    // 未编译串口支持时返回空表。
    Q_INVOKABLE QVariantList availableSerialPorts() const;
    // 纯枚举（不依赖链路实例）：供 LinkManager 在主链路缺失时列端口。
    // 单机化后串口是"UDP 主链路 + 串口并存"里的旁路，枚举不能挂在主链路上。
    static QVariantList enumerateSerialPorts();

    // 测试入口：直接喂入一个数据报，绕过 socket
    void handleDatagram(const QByteArray &data,
                        const QHostAddress &sender,
                        quint16 senderPort);
    // 测试入口：直接喂入一段字节流，绕过设备（串口路径的解析复用层）
    void feedBytes(const QByteArray &data);
    bool sendMessage(const mavlink_message_t &message);
    void setHeartbeatTimeoutMs(int timeoutMs);
    void setHeartbeatIntervalMs(int intervalMs);

    // 锁定对端（MAVLINK_PEER 配置成功时由 applyConfiguredPeer 调用）：
    // 入站数据报仅接受该来源，其余源丢弃并计入 packetsRejected，
    // 指令目标不可能被同网段伪造心跳的第三方抢占。
    // port != 0：精确锁定 ip:port（并预配置指令目标，免等待首包）。
    // port == 0：仅按 IP 锁定（SITL/mavlink-routerd 源端口是临时的，重启即变，
    //            精确端口锁定会误杀；此形态下端口从该 IP 的首包学习）。
    void setLockedPeer(const QHostAddress &addr, quint16 port);

    // UDP 来源白名单（2026-10-27 评审【中】项：无 MAVLINK_PEER 时指令
    // 目标可被同网段任意主机抢占——把"谁有资格成为指令目标"收敛到
    // 用户显式信任集）。空表 = 自动学习（SITL 对接便利，现状语义）；
    // 非空 = 仅接受清单内来源的数据报，其余丢弃计入 packetsRejected。
    // 仅 UDP 传输有意义（handleDatagram 是 UDP 专用入口，串口不经过）；
    // 锁定模式（MAVLINK_PEER）比白名单更严，同时配置时锁定优先。
    // 无效地址项被忽略；重复项去重由调用方（LinkManager）负责。
    void setAllowedPeers(const QStringList &addrs);

    // 已学到的 peer 的本地端口（测试用）
    quint16 localPort() const;

    LinkState linkState() const { return m_state; }
    // 监听端口（0 = 未监听）。缓存成员而非读 socket：头文件里 QUdpSocket
    // 只有前置声明（内联解引用 incomplete type 编不过），且缓存值在
    // start/stop 两处显式维护，与状态机同点变更。
    quint16 listenPort() const { return m_listenPort; }
    QString peerText() const;
    Transport transport() const { return m_transport; }
    bool serialAvailable() const;
    bool autoConnectEnabled() const { return m_autoConnect; }
    void setAutoConnectEnabled(bool on);
    quint32 lastMessageId() const { return m_lastMessageId; }
    qulonglong packetsReceived() const { return m_packetsReceived; }
    qulonglong packetsDropped() const { return m_packetsDropped; }
    qulonglong packetsRejected() const { return m_packetsRejected; }

signals:
    void messageReceived(const mavlink_message_t &msg);
    // 下行报文已成功写出（记录器据此记录 GCS→飞控 方向，与 messageReceived
    // 的入站方向合流成完整双向 tlog）。只在下行真正写到 socket/串口后发射。
    void messageSent(const mavlink_message_t &msg);
    void linkStateChanged(LinkState state);
    void peerChanged();
    void statisticsChanged();
    void transportChanged();
    void autoConnectEnabledChanged();

private slots:
    void onReadyRead();
    // MAVLINK_PEER 主机名形态的异步解析回调（fromName 同步 DNS 会卡
    // 主线程，见 applyConfiguredPeer 注释）
    void onPeerHostResolved(const QHostInfo &info);
#ifdef HAVE_SERIALPORT
    void onSerialReadyRead();
    // Qt 5.12 枚举名是 SerialPortError（Qt 6 改名 SerialError）
    void onSerialError(QSerialPort::SerialPortError error);
    // 自动识别确认（worker 线程发回，队列连接到主线程）
    void onProbeConfirmed(const QString &portName, int baudRate);
#endif
    void sendGcsHeartbeat();
    void checkHeartbeatTimeout();
    // 首跳 2s 后补发一轮遥测流请求（2026-10-26 评审：8 条突发在窄带
    // 上可能部分丢失，本会话不再补发会"已连接但没遥测"）
    void sendTelemetryStreamRetry();

private:
    void setLinkState(LinkState s);
    void setTransport(Transport t);
    // 自动识别门条件（主线程算，worker 执行；无串口形态为空实现）
    void updateProbeGate();
    // 首次连上飞控时主动请求遥测流（QGC/MP 同款，见 cpp 实现注释）
    void requestTelemetryStreams(uint8_t sysid, uint8_t compid);
    // 遥测流请求发送体（首轮 + 补发共用，见 cpp 各消息注释）
    void sendTelemetryStreamRequests(uint8_t sysid, uint8_t compid);
    void rememberPeer(const QHostAddress &addr, quint16 port);
    void resetParser();
    void applyConfiguredPeer();
    // 统计信号合并（S-36）：解析循环里每报文都发会让 30~50 包/秒变成
    // 信号风暴，且全仓只有 5s 诊断快照消费——250ms 合并一次
    void emitStatisticsChanged();

    QUdpSocket *m_socket = nullptr;
    // 自动识别开关无条件成员：内联读（autoConnectEnabled）在无串口
    // 形态（tests）也要编过——只有探测机构留在 #ifdef 内
    bool m_autoConnect = false;
#ifdef HAVE_SERIALPORT
    QSerialPort *m_serial = nullptr;
    QString m_serialPortName;
    int m_serialBaud = 0;
    // 自动识别探测（worker 线程）：枚举/isBusy/试探 open 全离主线程，
    // 确认后经 probeConfirmed 信号回主线程 startSerial
    MavlinkProbeWorker *m_probeWorker = nullptr;
    QThread *m_probeThread = nullptr;
#endif
    QTimer *m_heartbeatTimer = nullptr;
    QTimer *m_stateTimer = nullptr;
    QElapsedTimer m_statsEmitAge;   // 统计信号合并窗口（S-36）
    // 首跳遥测流请求的补发定时器（单发 2s，见 sendTelemetryStreamRetry）
    QTimer *m_streamRetryTimer = nullptr;
    quint8 m_streamSysid = 0;    // 首跳心跳的来源（补发目标）
    quint8 m_streamCompid = 0;
    mavlink_message_t m_rxMsg{};
    mavlink_status_t m_rxStatus{};
    QHostAddress m_peerAddress;
    quint16 m_peerPort = 0;
    bool m_hasPeer = false;
    bool m_peerLocked = false;
    quint16 m_lockPort = 0;   // 锁定时配置的端口；0 = 仅按 IP 锁定（源端口不限）
    // 来源白名单（setAllowedPeers）：解析后的信任来源集，空 = 不限制
    QVector<QHostAddress> m_allowedPeers;
    // MAVLINK_PEER 主机名异步解析期间挂起的端口（解析完成配对锁定）
    quint16 m_pendingPeerPort = 0;
    quint16 m_listenPort = 0; // 当前监听端口（0 = 未监听）；start 成功时记录
    Transport m_transport = Udp;
    LinkState m_state = Disconnected;
    quint32 m_lastMessageId = 0;
    qulonglong m_packetsReceived = 0;
    qulonglong m_packetsDropped = 0;
    qulonglong m_packetsRejected = 0;
    QElapsedTimer m_lastHeartbeat;
    int m_heartbeatTimeoutMs = 3000;
    // 本链会话是否已向飞控请求过遥测流（首次非 GCS 心跳即置位，
    // stop() 复位——重连后重新请求，幂等无害）
    bool m_streamsRequested = false;
    // 冷启动死锁破除（2026-12-28）：无 peer 时心跳广播/定向喊话
    void sendHeartbeatNoPeer(const mavlink_message_t &message);
    // 本机 IPv4 地址集（吸收广播/定向心跳的回环包，防止自指 peer
    // 与自身心跳冒充飞行状态）；bind 时刷新，空时惰性重建
    void refreshLocalAddresses();
    QVector<QHostAddress> m_localAddresses;
};
