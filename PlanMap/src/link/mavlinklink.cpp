#include "mavlinklink.h"

#include <QDebug>
#include <QHostInfo>
#include <QNetworkDatagram>
#include <QNetworkInterface>
#include <QTimer>
#include <QUdpSocket>
#ifdef HAVE_SERIALPORT
#include <QSerialPort>
#include <QSerialPortInfo>
#include <QThread>
#endif

MavlinkLink::MavlinkLink(QObject *parent)
    : QObject(parent)
{
    // 让 mavlink_message_t 能进信号槽（QSignalSpy 需要）
    qRegisterMetaType<mavlink_message_t>("mavlink_message_t");

    m_socket = new QUdpSocket(this);
    connect(m_socket, &QUdpSocket::readyRead, this, &MavlinkLink::onReadyRead);

#ifdef HAVE_SERIALPORT
    m_serial = new QSerialPort(this);
    connect(m_serial, &QSerialPort::readyRead,
            this, &MavlinkLink::onSerialReadyRead);
    // Qt 5.8+ 的 errorOccurred：设备拔出（ResourceError）/权限丢失等
    // 致命错误回落未连接；非致命枚举（NoError/UnknownError 噪声）忽略
    connect(m_serial, &QSerialPort::errorOccurred,
            this, &MavlinkLink::onSerialError);

    // ---- 自动识别探测 worker（独立线程）----
    // 枚举/试探 open 在真机环境可能把主线程挂死（2026-10-22 冒烟
    // Responding=False 实证），全套移入 worker；确认后队列连接
    // 回主线程 startSerial。
    m_probeThread = new QThread(this);
    m_probeWorker = new MavlinkProbeWorker();
    m_probeWorker->moveToThread(m_probeThread);
    connect(m_probeThread, &QThread::finished,
            m_probeWorker, &QObject::deleteLater);
    connect(m_probeWorker, &MavlinkProbeWorker::probeConfirmed,
            this, &MavlinkLink::onProbeConfirmed);
    m_probeThread->start();
#endif

    m_heartbeatTimer = new QTimer(this);
    m_heartbeatTimer->setInterval(1000);
    connect(m_heartbeatTimer, &QTimer::timeout,
            this, &MavlinkLink::sendGcsHeartbeat);

    m_stateTimer = new QTimer(this);
    m_stateTimer->setInterval(100);
    connect(m_stateTimer, &QTimer::timeout,
            this, &MavlinkLink::checkHeartbeatTimeout);

    m_streamRetryTimer = new QTimer(this);
    m_streamRetryTimer->setSingleShot(true);
    m_streamRetryTimer->setInterval(2000);
    connect(m_streamRetryTimer, &QTimer::timeout,
            this, &MavlinkLink::sendTelemetryStreamRetry);
}

MavlinkLink::~MavlinkLink()
{
#ifdef HAVE_SERIALPORT
    // 停 worker 线程：quit 后 worker 经 finished→deleteLater 销毁，
    // 指针必须置空（后续 stop()/setTransport 不得再访问悬垂对象）。
    // wait 必须判结果：worker 可能阻塞在不可中断的串口 open 上，超时后
    // ~QThread 对运行中线程会直接 qFatal（2026-12-02 审查 S-05）
    if (m_probeThread) {
        m_probeThread->quit();
        if (!m_probeThread->wait(3000)) {
            qWarning() << "[MAVLink] probe thread did not stop in 3000 ms;"
                       << "terminating to avoid QThread destruction abort";
            m_probeThread->terminate();
            if (!m_probeThread->wait(1000)) {
                // 仍无法收口：解除父子关系交给进程退出回收，宁可泄漏
                // 也不能在析构链上触发 qFatal
                qWarning() << "[MAVLink] probe thread still running; detaching";
                m_probeThread->setParent(nullptr);
            }
        }
        m_probeWorker = nullptr;
        m_probeThread = nullptr;
    }
#endif
    stop();
}

bool MavlinkLink::start(quint16 port)
{
    stop();
    resetParser();

    const bool ok = m_socket->bind(QHostAddress::AnyIPv4, port,
                                   QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint);
    if (!ok) {
        qWarning() << "[MAVLink] bind failed on udp port" << port
                   << ":" << m_socket->errorString();
        setLinkState(Disconnected);
        return false;
    }

    applyConfiguredPeer();
    setTransport(Udp);
    // 先赋端口再发状态信号：listenPort 的 NOTIFY 挂在 linkStateChanged 上，
    // QML 在信号里立即重读 listenPort——先通知后赋值会让绑定窗口期读到 0
    m_listenPort = m_socket->localPort();
    refreshLocalAddresses();
    setLinkState(Bound);
    m_heartbeatTimer->start();
    m_stateTimer->start();
    qInfo() << "[MAVLink] listening on udp:0.0.0.0:" << m_socket->localPort();
    return true;
}

// 串口链路：数传电台/机载电脑直连。固定 8N1 无流控（数传电台与飞控
// 串口的标准帧，不暴露配置——避免把设置页做成驱动面板）。无 peer 概念：
// 上行直接 write，GCS 心跳开出即可发（比 UDP 免去等待首包学习）。
bool MavlinkLink::startSerial(const QString &portName, int baudRate)
{
#ifdef HAVE_SERIALPORT
    if (portName.isEmpty() || baudRate <= 0) {
        qWarning() << "[MAVLink] startSerial: invalid args"
                   << portName << baudRate;
        return false;
    }
    stop();
    resetParser();

    m_serial->setPortName(portName);
    m_serial->setBaudRate(baudRate);
    m_serial->setDataBits(QSerialPort::Data8);
    m_serial->setParity(QSerialPort::NoParity);
    m_serial->setStopBits(QSerialPort::OneStop);
    m_serial->setFlowControl(QSerialPort::NoFlowControl);
    if (!m_serial->open(QIODevice::ReadWrite)) {
        qWarning() << "[MAVLink] serial open failed on" << portName
                   << ":" << m_serial->errorString();
        setLinkState(Disconnected);
        return false;
    }

    m_serialPortName = portName;
    m_serialBaud = baudRate;
    setTransport(Serial);
    // 已建链：中止在途试探（跨线程队列调用，防御——确认路径通常已先行）
    if (m_probeWorker) {
        QMetaObject::invokeMethod(m_probeWorker, "stopProbing",
                                  Qt::QueuedConnection);
    }
    setLinkState(Bound);
    m_heartbeatTimer->start();
    m_stateTimer->start();
    // peerText 语义从 UDP peer 换成串口标识，通知 QML 重读
    emit peerChanged();
    qInfo() << "[MAVLink] opened serial" << portName << "@" << baudRate;
    return true;
#else
    Q_UNUSED(portName);
    Q_UNUSED(baudRate);
    qWarning() << "[MAVLink] serial link unavailable "
                  "(built without QtSerialPort)";
    return false;
#endif
}

QVariantList MavlinkLink::enumerateSerialPorts()
{
    QVariantList list;
#ifdef HAVE_SERIALPORT
    const auto ports = QSerialPortInfo::availablePorts();
    for (const QSerialPortInfo &info : ports) {
        QVariantMap entry;
        entry.insert(QStringLiteral("name"), info.portName());
        entry.insert(QStringLiteral("description"), info.description());
        list.append(entry);
    }
    // 诊断：QML 侧下拉为空时先看这行——区分"枚举为空"与"QML 未消费"
    qInfo() << "[MAVLink] availableSerialPorts:" << list.size() << "ports";
#endif
    return list;
}

QVariantList MavlinkLink::availableSerialPorts() const
{
    // 实例接口保留给 QML 历史调用；实际枚举不依赖本对象状态。
    return enumerateSerialPorts();
}

bool MavlinkLink::serialAvailable() const
{
#ifdef HAVE_SERIALPORT
    return true;
#else
    return false;
#endif
}

void MavlinkLink::stop()
{
    if (m_heartbeatTimer) {
        m_heartbeatTimer->stop();
    }
    if (m_stateTimer) {
        m_stateTimer->stop();
    }
    if (m_socket->state() == QAbstractSocket::BoundState) {
        m_socket->close();
    }
#ifdef HAVE_SERIALPORT
    // 串口随 stop 一并关闭（切换传输/退出都会经过这里）；清标识让
    // peerText 回 "—"——链路断了不该再显示"串口 COM5@57600"
    if (m_serial && m_serial->isOpen()) {
        m_serial->close();
    }
    m_serialPortName.clear();
    m_serialBaud = 0;
#endif
    m_listenPort = 0;
    m_hasPeer = false;
    m_peerLocked = false;
    m_lockPort = 0;
    m_peerAddress.clear();
    m_peerPort = 0;
    m_localAddresses.clear();
    m_lastHeartbeat.invalidate();
    m_streamsRequested = false;   // 新会话重新请求遥测流
    if (m_streamRetryTimer) {
        m_streamRetryTimer->stop();
    }
    resetParser();
    setLinkState(Disconnected);
}

bool MavlinkLink::sendMessage(const mavlink_message_t &message)
{
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    if (length == 0) {
        qWarning() << "[MAVLink] send skipped: empty MAVLink packet";
        return false;
    }

#ifdef HAVE_SERIALPORT
    if (m_transport == Serial) {
        if (!m_serial || !m_serial->isOpen()) {
            qWarning() << "[MAVLink] send skipped: serial not open";
            return false;
        }
        const qint64 written = m_serial->write(
            reinterpret_cast<const char *>(buffer), length);
        if (written != length) {
            qWarning() << "[MAVLink] serial send failed:"
                       << m_serial->errorString();
            return false;
        }
        emit messageSent(message);
        return true;
    }
#endif

    if (!m_hasPeer || m_peerPort == 0) {
        qWarning() << "[MAVLink] send skipped: no peer learned";
        return false;
    }
    const qint64 written = m_socket->writeDatagram(
        reinterpret_cast<const char *>(buffer), length,
        m_peerAddress, m_peerPort);
    if (written != length) {
        qWarning() << "[MAVLink] send failed:" << m_socket->errorString();
        return false;
    }
    emit messageSent(message);
    return true;
}

void MavlinkLink::setHeartbeatTimeoutMs(int timeoutMs)
{
    m_heartbeatTimeoutMs = qMax(1, timeoutMs);
}

void MavlinkLink::setHeartbeatIntervalMs(int intervalMs)
{
    if (m_heartbeatTimer) {
        m_heartbeatTimer->setInterval(qMax(1, intervalMs));
    }
}

void MavlinkLink::setLockedPeer(const QHostAddress &addr, quint16 port)
{
    if (addr.isNull()) {
        return;
    }
    m_peerAddress = addr;
    m_peerPort = port;              // 0 = 仅按 IP 锁定，端口等首包学习
    m_hasPeer = port != 0;
    m_peerLocked = true;
    m_lockPort = port;
    qInfo() << "[MAVLink] peer locked:" << addr.toString()
            << (port != 0 ? QStringLiteral("port %1").arg(port)
                          : QStringLiteral("(any source port, learned on first packet)"))
            << "-- inbound datagrams from other sources are rejected";
    emit peerChanged();
}

quint16 MavlinkLink::localPort() const
{
    return m_socket->localPort();
}

void MavlinkLink::setAllowedPeers(const QStringList &addrs)
{
    m_allowedPeers.clear();
    for (const QString &text : addrs) {
        const QHostAddress addr(text.trimmed());
        if (addr.isNull()) {
            qWarning() << "[MAVLink] whitelist ignores invalid address:"
                       << text;
            continue;
        }
        m_allowedPeers.append(addr);
    }
    qInfo() << "[MAVLink] udp source whitelist ->"
            << m_allowedPeers.size() << "entries"
            << (m_allowedPeers.isEmpty()
                    ? "(empty = auto-learn, no restriction)"
                    : "(only listed sources accepted)");
}

void MavlinkLink::onPeerHostResolved(const QHostInfo &info)
{
    if (info.error() != QHostInfo::NoError || info.addresses().isEmpty()) {
        // lookupId 兜底标识本次解析（QHostInfo 不回带查询名）
        qWarning() << "[MAVLink] cannot resolve MAVLINK_PEER host:"
                   << "lookup" << info.lookupId()
                   << "-" << info.errorString();
        return;
    }
    setLockedPeer(info.addresses().first(), m_pendingPeerPort);
}

QString MavlinkLink::peerText() const
{
#ifdef HAVE_SERIALPORT
    // 串口模式没有 peer 学习：标识 = 端口名@波特率（诊断日志与设置页
    // 状态行同源）；stop() 已清标识 → 回 "—"
    if (m_transport == Serial) {
        if (m_serialPortName.isEmpty()) {
            return QStringLiteral("—");
        }
        return m_serialPortName + QLatin1Char('@')
               + QString::number(m_serialBaud);
    }
#else
    Q_UNUSED(m_transport)
#endif
    if (!m_hasPeer) {
        return QStringLiteral("—");
    }
    return QStringLiteral("%1:%2").arg(m_peerAddress.toString()).arg(m_peerPort);
}

void MavlinkLink::rememberPeer(const QHostAddress &addr, quint16 port)
{
    if (port == 0) {
        return;
    }
    if (m_hasPeer && m_peerAddress == addr && m_peerPort == port) {
        return;
    }
    m_peerAddress = addr;
    m_peerPort = port;
    m_hasPeer = true;
    qInfo() << "[MAVLink] peer learned:" << peerText();
    emit peerChanged();
}

void MavlinkLink::onReadyRead()
{
    while (m_socket->hasPendingDatagrams()) {
        const QNetworkDatagram dg = m_socket->receiveDatagram();
        handleDatagram(dg.data(), dg.senderAddress(), static_cast<quint16>(dg.senderPort()));
    }
}

#ifdef HAVE_SERIALPORT
void MavlinkLink::onSerialReadyRead()
{
    // 串口是字节流：readAll 到手的一段字节直接进共用解析循环
    //（MAVLink 帧解析天然跨段续拼，粘包/断包都正确）
    feedBytes(m_serial->readAll());
}

void MavlinkLink::onSerialError(QSerialPort::SerialPortError error)
{
    // 致命错误（设备拔出/权限丢失/设备消失）回落未连接。
    // 不做自动重连：串口重连涉及用户意图（可能要换端口），由设置页手动发起
    if (error == QSerialPort::DeviceNotFoundError
        || error == QSerialPort::PermissionError
        || error == QSerialPort::ResourceError) {
        qWarning() << "[MAVLink] serial fatal error:"
                   << m_serial->errorString();
        stop();
    }
}

// ---- 串口自动识别（QGC autoconnect 惯例，仅在 UDP 传输下补位）----
void MavlinkLink::setAutoConnectEnabled(bool on)
{
    qInfo() << "[MAVLink] autoconnect switch ->" << on;
    if (m_autoConnect == on) {
        return;
    }
    m_autoConnect = on;
    updateProbeGate();
    emit autoConnectEnabledChanged();
}

// worker 确认（任意有效 MAVLink 帧 = 飞控在场）：主线程正式建链。
// startSerial 内部 stop 旧 UDP 链路 + 通知 worker 停止试探（防御）
void MavlinkLink::onProbeConfirmed(const QString &portName, int baudRate)
{
    startSerial(portName, baudRate);
}

// 探测门条件（主线程计算，worker 只执行）：开关开 && 传输是 UDP &&
// 心跳未连通 才允许探测；UDP 已连上真机或用户手动选了串口时立即停探。
void MavlinkLink::updateProbeGate()
{
    if (!m_probeWorker) {
        return;
    }
    const bool shouldProbe = m_autoConnect
                             && m_transport == Udp
                             && m_state != Connected;
    QMetaObject::invokeMethod(m_probeWorker, "setEnabled",
                              Qt::QueuedConnection, Q_ARG(bool, shouldProbe));
}

// ==================== MavlinkProbeWorker 实现 ====================
// 全部方法在 worker 线程执行（构造后 moveToThread），同步串口 IO
// 只发生在该线程，GUI 永不被拖动。
MavlinkProbeWorker::MavlinkProbeWorker(QObject *parent)
    : QObject(parent)
{
    // 子对象不在这里创建：本类随后 moveToThread，子对象不会跟着移动，
    // 构造期建的定时器会留在主线程（见 ensureProbeObjects 注释）
}

// 首次启用时在 worker 线程内建子对象（setEnabled 是队列调用，已在线程内）
void MavlinkProbeWorker::ensureProbeObjects()
{
    if (m_serial) {
        return;
    }
    m_serial = new QSerialPort(this);
    connect(m_serial, &QSerialPort::readyRead,
            this, &MavlinkProbeWorker::onReadyRead);
    m_tick = new QTimer(this);
    m_tick->setInterval(2000);
    connect(m_tick, &QTimer::timeout,
            this, &MavlinkProbeWorker::probeTick);
    m_wait = new QTimer(this);
    m_wait->setSingleShot(true);
    m_wait->setInterval(1500);
    connect(m_wait, &QTimer::timeout,
            this, &MavlinkProbeWorker::probeTimeout);
}

void MavlinkProbeWorker::setEnabled(bool on)
{
    if (m_enabled == on) {
        return;
    }
    m_enabled = on;
    if (m_enabled) {
        ensureProbeObjects();
        m_tick->start();
        probeTick();   // 开关即扫，不等首个 2s tick
    } else {
        if (m_tick) {
            m_tick->stop();
        }
        stopProbing();
    }
}

// 候选过滤：蓝牙 SPP 口绝不自动试探（打开可能触发系统配对流程）。
// 刻意不用 isBusy()：其对某些 USB CDC 驱动的探测 open 会挂死
// （2026-10-22 主线程挂死实证）——open 失败本身就是占用检查，语义等价
bool MavlinkProbeWorker::probeIsCandidate(const QSerialPortInfo &info) const
{
    if (info.isNull() || info.portName().isEmpty()) {
        return false;
    }
    const QString desc = info.description();
    if (desc.contains(QLatin1String("Bluetooth"), Qt::CaseInsensitive)
        || desc.contains(QStringLiteral("蓝牙"))) {
        return false;
    }
    return true;
}

void MavlinkProbeWorker::probeTick()
{
    // 门条件：未启用/试探进行中（1.5s 窗 < 2s tick）不重复发起
    if (!m_enabled || !m_probingPort.isEmpty()) {
        return;
    }

    // 重建候选队列：每口两档波特率（115200=飞控 USB 默认 → 57600=数传）
    m_queue.clear();
    const auto ports = QSerialPortInfo::availablePorts();
    for (const QSerialPortInfo &info : ports) {
        if (!probeIsCandidate(info)) {
            continue;
        }
        m_queue.append(info.portName() + QStringLiteral("|115200"));
        m_queue.append(info.portName() + QStringLiteral("|57600"));
    }
    qInfo() << "[MAVLink] autoconnect:" << ports.size() << "ports,"
            << m_queue.size() / 2 << "candidates";
    probeStartNext();
}

// 开始下一个候选：队列耗尽 → 空闲（本轮结束，下个 tick 重来）
void MavlinkProbeWorker::probeStartNext()
{
    while (!m_queue.isEmpty()) {
        const QString entry = m_queue.takeFirst();
        const int sep = entry.lastIndexOf(QLatin1Char('|'));
        if (sep <= 0) {
            continue;
        }
        if (probeStartCandidate(entry.left(sep), entry.mid(sep + 1).toInt())) {
            return;   // 试探中，1.5s 心跳窗内等结果
        }
        // 打开失败（恰被占用/刚拔出）：静默继续下一个
    }
    m_probingPort.clear();
    m_probingBaud = 0;
}

bool MavlinkProbeWorker::probeStartCandidate(const QString &portName,
                                             int baudRate)
{
    if (portName.isEmpty() || baudRate <= 0) {
        return false;
    }
    m_serial->setPortName(portName);
    m_serial->setBaudRate(baudRate);
    m_serial->setDataBits(QSerialPort::Data8);
    m_serial->setParity(QSerialPort::NoParity);
    m_serial->setStopBits(QSerialPort::OneStop);
    m_serial->setFlowControl(QSerialPort::NoFlowControl);
    if (!m_serial->open(QIODevice::ReadWrite)) {
        return false;
    }
    m_probingPort = portName;
    m_probingBaud = baudRate;
    mavlink_reset_channel_status(MAVLINK_COMM_1);
    // 试探日志：诊断"飞控插着却没自动连上"——看这行区分"没枚举到/
    // 没试探"与"试探了但没收到有效帧"（每个候选口一行 / 2s）
    qInfo() << "[MAVLink] autoconnect: probing" << portName << "@" << baudRate;
    // 立即发一帧 GCS 心跳：部分飞控 CDC 串口收到数据才开始回包；
    // 数传电台透传同样需要 GCS 侧先有流量。
    // 走 _pack_status + worker 本地 status：pack() 内部固定用 COMM_0 的
    // 全局 current_tx_seq，与主线程并发会重复 seq（见头文件成员注释）
    mavlink_message_t hb{};
    mavlink_msg_heartbeat_pack_status(255, 190, &m_txStatus, &hb, MAV_TYPE_GCS,
                                      MAV_AUTOPILOT_INVALID, 0, 0, 0);
    unsigned char buf[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t len = mavlink_msg_to_send_buffer(buf, &hb);
    m_serial->write(reinterpret_cast<const char *>(buf), len);
    m_wait->start();
    return true;
}

void MavlinkProbeWorker::onReadyRead()
{
    if (m_probingPort.isEmpty()) {
        return;
    }
    const QByteArray data = m_serial->readAll();
    mavlink_message_t msg{};
    mavlink_status_t st{};
    for (const char byte : data) {
        // 任意有效帧（CRC 兜底，波特率错配的乱码不可能通过）即确认；
        // COMM_1 独立解析，不污染正式链路的统计/状态
        if (mavlink_parse_char(MAVLINK_COMM_1,
                               static_cast<uint8_t>(byte),
                               &msg, &st) == MAVLINK_FRAMING_OK) {
            const QString name = m_probingPort;
            const int baud = m_probingBaud;
            qInfo() << "[MAVLink] autoconnect: MAVLink frame on"
                    << name << "@" << baud;
            stopProbing();
            emit probeConfirmed(name, baud);
            return;
        }
    }
}

// 终止一切探测活动（确认后 / 开关关闭 / 门条件失效时调用）
void MavlinkProbeWorker::stopProbing()
{
    if (m_wait) {
        m_wait->stop();
    }
    m_queue.clear();
    if (m_serial && m_serial->isOpen()) {
        m_serial->close();
    }
    m_probingPort.clear();
    m_probingBaud = 0;
}

// 单口 1.5s 心跳窗超时：静默失败换下一个（波特率错配的乱码过不了
// CRC，不会误判）；窗口期内被关停（enabled=false）则就地终止
void MavlinkProbeWorker::probeTimeout()
{
    if (!m_enabled) {
        stopProbing();
        return;
    }
    probeStartNext();
}
#endif

// 无串口编译形态（tests.pro）下无探测机构，但属性状态语义保持一致
//（开关可写、可读回、发变更通知），只是不产生任何探测行为——否则
// tst 的属性往返用例与 QML 绑定都会失真
#ifndef HAVE_SERIALPORT
void MavlinkLink::setAutoConnectEnabled(bool on)
{
    if (m_autoConnect == on) {
        return;
    }
    m_autoConnect = on;
    emit autoConnectEnabledChanged();
}

void MavlinkLink::updateProbeGate()
{
    // 无探测机构：门条件不产生任何行为
}
#endif

void MavlinkLink::handleDatagram(const QByteArray &data,
                                 const QHostAddress &sender,
                                 quint16 senderPort)
{
    // 本机回环（2026-12-28 死锁修复配套）：无 peer 时 GCS 心跳会广播/
    // 定向发出，Windows 会把同端口套接字发出的广播回环送回来。不解析
    // 不学习——防止把自身当成指令目标、把自身心跳当成飞行状态。不计
    // rej：这不是外来包，污染拒绝统计会误导链路诊断。
    // 判据必须是"本机地址 + 源端口 == 自身监听端口"双条件：writeDatagram
    // 出栈的源端口就是本套接字的绑定端口，回环包必带此端口；而真实对端
    // （mavlink-router 出口不 bind，源端口临时）与本机其它进程发的合法
    // MAVLink 都不满足，不能一刀切按地址丢弃。
    if (m_localAddresses.isEmpty()) {
        refreshLocalAddresses();
    }
    if (senderPort == m_listenPort && m_localAddresses.contains(sender)) {
        return;
    }

    // 锁定模式下只接受已配置来源的数据报：last-writer-wins 的自动学习
    // 意味着任何向本端口发包的主机都能成为指令目标，锁定是唯一的隔离手段。
    // m_lockPort==0 表示仅按 IP 锁定（源端口不限，即使后续学习到了端口
    // 也不收紧——SITL 重启换临时端口后必须仍能连上）。
    if (m_peerLocked
        && (sender != m_peerAddress
            || (m_lockPort != 0 && senderPort != m_lockPort))) {
        ++m_packetsRejected;
        emitStatisticsChanged();
        return;
    }

    // 来源白名单（未锁定 peer 时的第二道闸，2026-10-29 评审【中】项）：
    // 仅用户显式信任的来源有资格成为指令目标；锁定模式下不重复判定
    //（锁定已把来源收敛到单一地址，语义上是白名单的严格子集）。
    if (!m_peerLocked && !m_allowedPeers.isEmpty()) {
        bool allowed = false;
        for (const QHostAddress &addr : m_allowedPeers) {
            if (addr == sender) {
                allowed = true;
                break;
            }
        }
        if (!allowed) {
            ++m_packetsRejected;
            emitStatisticsChanged();
            return;
        }
    }

    rememberPeer(sender, senderPort);

    feedBytes(data);
}

// 字节 → 报文的共用解析循环（UDP 数据报与串口字节流都走这里）。
void MavlinkLink::feedBytes(const QByteArray &data)
{
    // 坏包计数只能从**通道状态**里读，有三条实测依据（都在 mavlink_helpers.h）：
    //  1) mavlink_parse_char() 对坏 CRC 也返回 0（第 1026 行 return 0），
    //     所以"看返回值"发现不了坏包；
    //  2) _mav_parse_error() 累加的是 mavlink_get_channel_status() 那一份
    //     （第 1017 行），而不是我们传进去的 m_rxStatus —— 这就是任务书里
    //     "m_rxStatus.parse_error" 恒为 0、坏 CRC 用例失败的原因；
    //  3) mavlink_frame_char_buffer() 在每次调用末尾都把 status->parse_error
    //     清零（第 871 行），所以它是"本字节产生的解析错误数"而不是累计值，
    //     必须在解析完每个字节后立刻取走，不能做跨字节的差值。
    mavlink_status_t *const chanStatus = mavlink_get_channel_status(MAVLINK_COMM_0);

    for (int i = 0; i < data.size(); ++i) {
        const uint8_t byte = static_cast<uint8_t>(data.at(i));
        const uint8_t framing = mavlink_parse_char(MAVLINK_COMM_0, byte, &m_rxMsg, &m_rxStatus);

        if (framing == MAVLINK_FRAMING_OK) {
            ++m_packetsReceived;
            m_lastMessageId = m_rxMsg.msgid;
            if (m_rxMsg.msgid == MAVLINK_MSG_ID_HEARTBEAT
                && m_rxMsg.sysid != 255) {
                m_lastHeartbeat.start();
                setLinkState(Connected);
                // 首次连上飞控即主动请求遥测流（QGC/MP 同款 GCS 行为）：
                // ArduPilot 默认 SRx_*=0 只回心跳，不请求就永远拿不到
                // ATTITUDE/GLOBAL_POSITION_INT 等（2026-10-22 实机确认
                // rx 恒 ~1Hz、last=0 即为此）
                if (!m_streamsRequested) {
                    m_streamsRequested = true;
                    requestTelemetryStreams(m_rxMsg.sysid, m_rxMsg.compid);
                }
            }
            emit messageReceived(m_rxMsg);
            emitStatisticsChanged();
        }

        if (chanStatus->parse_error != 0) {
            m_packetsDropped += chanStatus->parse_error;
            chanStatus->parse_error = 0; // 取走，避免同一错误被下一个字节重复计入
            emitStatisticsChanged();
        }
    }
}

// 主动请求遥测流（QGC/MP 同款 GCS 行为，2026-10-22 实机验证落地）。
// 双通道双保险：
//   1) REQUEST_DATA_STREAM(ALL, 4Hz) —— 旧固件/全流兜底，ArduPilot 收到
//      即按请求速率发全部 standard streams（会话级，不改 SRx_* 参数）；
//   2) MAV_CMD_SET_MESSAGE_INTERVAL —— 新固件（≥4.0）精确档，覆盖关键
//      报文为指定间隔（REQUEST_DATA_STREAM 的 4Hz 对姿态/位置偏慢）。
// 幂等：每链会话只发一次（m_streamsRequested 守卫，stop() 复位）。
void MavlinkLink::requestTelemetryStreams(uint8_t sysid, uint8_t compid)
{
    m_streamSysid = sysid;
    m_streamCompid = compid;
    sendTelemetryStreamRequests(sysid, compid);
    // 首跳补发（2026-10-26 评审）：8 条突发 ~200B 在窄带（数传 3KB/s）
    // 同窗口内可能部分丢失，丢失后本会话只剩心跳。2s 后补发一轮兜底，
    // SET_MESSAGE_INTERVAL 重设同值幂等无害；链路已断则槽内放弃（重连
    // 会话经 stop() 复位 m_streamsRequested 重新走首跳路径）
    m_streamRetryTimer->start();
}

void MavlinkLink::sendTelemetryStreamRetry()
{
    if (m_state != Connected) {
        return;
    }
    qInfo() << "[MAVLink] telemetry stream request retry";
    sendTelemetryStreamRequests(m_streamSysid, m_streamCompid);
}

void MavlinkLink::sendTelemetryStreamRequests(uint8_t sysid, uint8_t compid)
{
    // 旧固件路径：MAV_DATA_STREAM_ALL = 0，4Hz，start_stop=1
    mavlink_message_t req{};
    mavlink_msg_request_data_stream_pack(255, 190, &req,
                                         sysid, compid,
                                         MAV_DATA_STREAM_ALL, 4, 1);
    sendMessage(req);

    // 新固件路径：关键报文按指定微秒间隔（ATTITUDE 10Hz / 位置·HUD 5Hz
    // / 系统·GPS·电池 1-2Hz / 振动 1Hz——VIBRATION 默认流里没有，不请求
    // 则机体振动全程盲区，L3 消费面等米下锅）
    struct Interval {
        uint16_t msgid;
        int32_t us;
    };
    static const Interval intervals[] = {
        { MAVLINK_MSG_ID_ATTITUDE, 100000 },
        { MAVLINK_MSG_ID_GLOBAL_POSITION_INT, 200000 },
        { MAVLINK_MSG_ID_VFR_HUD, 200000 },
        { MAVLINK_MSG_ID_SYS_STATUS, 500000 },
        { MAVLINK_MSG_ID_GPS_RAW_INT, 500000 },
        { MAVLINK_MSG_ID_BATTERY_STATUS, 1000000 },
        { MAVLINK_MSG_ID_VIBRATION, 1000000 },
        // EXTENDED_SYS_STATE（落地状态）与 HOME_POSITION（Home 点）是安全
        // 操作的数据前置：disarm 门禁要 landedStateValid、RTL 门禁要
        // homeValid，vehiclestate 仅从这两条消息置有效位。ArduPilot 默认
        // 不流式发送，不请求则真机上"上锁/返航"永久灰置
        //（2026-10-26 真机测试风险评估 H1/H2）
        { MAVLINK_MSG_ID_EXTENDED_SYS_STATE, 1000000 },
        { MAVLINK_MSG_ID_HOME_POSITION, 1000000 },
        // EKF 状态报告：详情页 HealthMatrix 的数据源（vehiclestate 消费）。
        // ArduPilot 只在 EKF 状态变化时偶发，不请求则健康矩阵全程无数据
        //（2026-10-26 第二轮评审 M1）
        { MAVLINK_MSG_ID_EKF_STATUS_REPORT, 1000000 },
    };
    for (const Interval &iv : intervals) {
        mavlink_message_t cmd{};
        mavlink_msg_command_long_pack(255, 190, &cmd,
                                      sysid, compid,
                                      MAV_CMD_SET_MESSAGE_INTERVAL, 0,
                                      static_cast<float>(iv.msgid),
                                      static_cast<float>(iv.us),
                                      0, 0, 0, 0, 0);
        sendMessage(cmd);
    }
}

void MavlinkLink::emitStatisticsChanged()
{
    constexpr qint64 kMergeWindowMs = 250;
    if (m_statsEmitAge.isValid() && m_statsEmitAge.elapsed() < kMergeWindowMs)
        return;
    m_statsEmitAge.start();
    emit statisticsChanged();
}

void MavlinkLink::sendGcsHeartbeat()
{
    mavlink_message_t heartbeat{};
    mavlink_msg_heartbeat_pack(255, 190, &heartbeat,
                               MAV_TYPE_GCS, MAV_AUTOPILOT_INVALID,
                               0, 0, 0);
#ifdef HAVE_SERIALPORT
    if (m_serial) {
        // 串口无 peer 概念：开出即发
        sendMessage(heartbeat);
        return;
    }
#endif
    if (!m_hasPeer || m_peerPort == 0) {
        sendHeartbeatNoPeer(heartbeat);
        return;
    }
    sendMessage(heartbeat);
}

// 冷启动死锁破除（2026-12-28）：mavlink-router gcs-radio（UDP Client）等
// 地面站先发包锁定单播目标，地面站却等首包学习 peer——双方互等、遥测零
// 数据（2026-12-24 实测）。无 peer 时 GCS 心跳改为喊话发出（QGC 同款做法）：
//   · 仅 IP 锁定 → 定向 ip:<本链路端口>（端口仍等首包学习）
//   · 完全无 peer → 受限广播 255.255.255.255:<本链路端口>
// 广播不跨网段；回环包由 handleDatagram 的本机来源过滤吸收。
void MavlinkLink::sendHeartbeatNoPeer(const mavlink_message_t &message)
{
    QHostAddress target = QHostAddress::Broadcast;
    if (m_peerLocked && !m_peerAddress.isNull()) {
        target = m_peerAddress;
    }
    unsigned char buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length = mavlink_msg_to_send_buffer(buffer, &message);
    const qint64 written = m_socket->writeDatagram(
        reinterpret_cast<const char *>(buffer), length,
        target, static_cast<quint16>(m_listenPort));
    if (written < 0) {
        qWarning() << "[MAVLink] heartbeat no-peer send failed:"
                   << m_socket->errorString();
        return;
    }
    emit messageSent(message);
}

void MavlinkLink::refreshLocalAddresses()
{
    m_localAddresses.clear();
    const auto list = QNetworkInterface::allAddresses();
    for (const QHostAddress &addr : list) {
        // 仅 IPv4：广播/定向喊话都是 IPv4；IPv6 本机地址不滤，避免误伤
        if (addr.protocol() == QAbstractSocket::IPv4Protocol) {
            m_localAddresses.append(addr);
        }
    }
}

void MavlinkLink::checkHeartbeatTimeout()
{
    if (m_state != Connected || !m_lastHeartbeat.isValid()) {
        return;
    }
    if (m_lastHeartbeat.elapsed() > m_heartbeatTimeoutMs) {
        setLinkState(Lost);
    }
}

void MavlinkLink::resetParser()
{
    m_rxMsg = {};
    m_rxStatus = {};
    mavlink_reset_channel_status(MAVLINK_COMM_0);
}

void MavlinkLink::applyConfiguredPeer()
{
    const QByteArray configured = qgetenv("MAVLINK_PEER").trimmed();
    if (configured.isEmpty()) {
        return;
    }

    // 两种形态：
    //   ip:port / [v6]:port / 主机名:port —— 精确锁定 + 预配置指令目标；
    //   ip / [v6] / 主机名                —— 仅按来源锁定。SITL 与 mavlink-routerd 的
    //      UDP 源端口是临时的（重启即变），精确端口锁定会误杀合法数据，
    //      此形态下端口从该来源首个合规数据报学习。
    //  裸 IPv6（不含方括号）不支持，与旧版一致。
    QString value = QString::fromLocal8Bit(configured);
    QString hostText;
    QString portText;
    if (value.startsWith(QLatin1Char('['))) {
        const int closing = value.indexOf(QLatin1Char(']'));
        if (closing <= 1) {
            qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
            return;
        }
        hostText = value.mid(1, closing - 1);
        if (closing + 1 < value.size()) {
            if (value.at(closing + 1) != QLatin1Char(':')
                    || closing + 2 >= value.size()) {
                qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
                return;
            }
            portText = value.mid(closing + 2);
        }
    } else {
        const int separator = value.lastIndexOf(QLatin1Char(':'));
        if (separator > 0) {
            hostText = value.left(separator);
            portText = value.mid(separator + 1);
            if (portText.isEmpty()) {
                qWarning() << "[MAVLink] invalid MAVLINK_PEER:" << value;
                return;
            }
        } else {
            hostText = value;
        }
    }

    quint16 port = 0;
    if (!portText.isEmpty()) {
        bool ok = false;
        port = portText.toUShort(&ok);
        if (!ok || port == 0) {
            qWarning() << "[MAVLink] invalid MAVLINK_PEER port:" << value;
            return;
        }
    }

    QHostAddress address(hostText);
    if (address.isNull()) {
        // 主机名形态走异步解析（2026-10-27 评审【低】项）：fromName 是
        // 同步 DNS，主线程最长可卡数秒（无 DNS 服务器时等超时）。端口
        // 存挂起成员，结果经 onPeerHostResolved 回主线程后再锁定。
        // lookupHost 只排任务，构造期（事件循环未启动）调用安全。
        m_pendingPeerPort = port;
        qInfo() << "[MAVLink] resolving MAVLINK_PEER host async:" << hostText;
        QHostInfo::lookupHost(hostText, this,
                              SLOT(onPeerHostResolved(QHostInfo)));
        return;
    }
    // 显式配置对端 = 语义升级为"锁定"：既预配置指令目标（带端口时），
    // 又过滤入站源。不配置时保持自动学习（SITL 对接便利）。
    setLockedPeer(address, port);
}

void MavlinkLink::setLinkState(LinkState s)
{
    if (m_state == s) {
        return;
    }
    m_state = s;
    qInfo() << "[MAVLink] link state ->" << static_cast<int>(s);
    emit linkStateChanged(s);
    // UDP 心跳通断影响探测门（已连上真机 → 停探；掉线 → 恢复探测）
    updateProbeGate();
}

// 传输后端只在 start/startSerial 成功路径上切换；stop() 不复位——
// transport 记录"用户选择的模式"，QML 重连按钮按它分流
void MavlinkLink::setTransport(Transport t)
{
    if (m_transport == t) {
        return;
    }
    m_transport = t;
    qInfo() << "[MAVLink] transport ->" << (t == Udp ? "udp" : "serial");
    emit transportChanged();
    // 手动切到串口即停探（用户显式选择优先于自动识别）
    updateProbeGate();
}
