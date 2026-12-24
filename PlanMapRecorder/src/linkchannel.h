#pragma once

#include <QByteArray>
#include <QElapsedTimer>
#include <QFile>
#include <QNetworkInterface>
#include <QObject>
#include <QString>

class QUdpSocket;
class QTimer;

// 单路组播记录通道（2026-12-22 新程序 PlanMapRecorder 的核心单元）。
//
// 一条配置 = 一路组播流。职责只有三件：
//   1. 收：绑定本地网卡 IP + 端口，加入记录组播组；
//   2. 记：每个 UDP 包原样写进 bin（前置 8 字节微秒时间戳 + 4 字节长度），
//      单文件满 500MB 自动切下一块（xxx_0001.bin / xxx_0002.bin…）；
//   3. 转：把同一个包原样转发到目的组播地址/端口（回放也走这个出口）。
//
// 为什么存时间戳：回放要"按当时真实节奏重发"，没有到达时刻就只能尽速发，
// 多路之间的相对时序会全乱。时间戳 = 起录墙钟锚点 + 单调时钟增量，
// 与 PlanMap 的 tlog 同一套算法（墙钟可解析、文件内严格单调）。
//
// 帧头（AA55 / EB90 / E216）只做识别与统计，不拆文件、不改数据：
// 命中数给界面确认"这条流是不是我预期的协议"，异常帧数帮助判断
// 端口配错/混流。
class LinkChannel : public QObject
{
    Q_OBJECT
public:
    struct Config {
        QString name;        // 项目名（也是记录目录名）
        QString kind;        // video / down / up
        QString localIp;     // 本地网卡 IP（空 = 任意网卡）
        QString recGroup;    // 记录组播地址
        int recPort = 0;     // 记录端口
        QString dstGroup;    // 目的组播地址（转发 / 回放出口）
        int dstPort = 0;     // 目的端口
        QString header;      // 帧头（十六进制串，如 "AA55"；空或"无" = 不校验）
    };

    explicit LinkChannel(QObject *parent = nullptr);
    ~LinkChannel() override;

    // 项目名 → 安全目录名：记录目录与 bin 文件名共用同一规则，
    // 引擎列文件时必须用同一个转换，否则找不到目录
    static QString safeName(const QString &name);

    // 开始记录；失败时 error 带原因（端口占用 / 组播加入失败 / 目录不可写）
    bool start(const Config &cfg, const QString &rootDir, QString *error);
    void stop();

    bool running() const { return m_running; }
    const Config &config() const { return m_cfg; }

    // ---- 状态快照（状态表读取）----
    quint64 packets() const { return m_packets; }
    quint64 bytes() const { return m_bytes; }
    qint64 fileBytes() const { return m_blockBytes; }
    QString currentFile() const { return m_fileName; }
    QString currentFilePath() const;
    QString errorText() const { return m_error; }
    quint64 headerHits() const { return m_headerHits; }
    quint64 badFrames() const { return m_badFrames; }
    double bps() const { return m_bps; }
    QString stateText() const;

private slots:
    void onReadyRead();
    void onTick();

private:
    bool prepareOutput(QString *error);
    bool openNextBlock(QString *error);
    void closeOutput();
    QByteArray parseHeaderBytes(const QString &text) const;
    qint64 nowUs() const;

    Config m_cfg;
    QByteArray m_headerBytes;
    QUdpSocket *m_sock = nullptr;   // 接收
    QUdpSocket *m_fwd = nullptr;    // 转发（目的组播）
    QFile m_file;
    QString m_rootDir;              // 记录根目录（<文档>/PlanMapRecorder/records）
    QString m_dir;                  // 本路记录目录
    QString m_fileName;             // 当前块文件名（不含路径）
    QString m_stamp;                // 本次记录的时间戳串
    int m_sequence = 0;             // 分块序号（从 1 开始）
    qint64 m_blockBytes = 0;        // 当前块已写字节（自己累计：QFile::size()
                                    // 在缓冲未刷时不可靠，切块会漏）
    bool m_running = false;
    QString m_error;
    quint64 m_packets = 0;
    quint64 m_bytes = 0;
    quint64 m_headerHits = 0;
    quint64 m_badFrames = 0;
    quint64 m_tickBytes = 0;
    double m_bps = 0.0;
    QElapsedTimer m_mono;           // 起录后的单调增量
    qint64 m_baseWallUs = 0;        // 起录墙钟锚点（Unix 微秒）
    QTimer *m_tickTimer = nullptr;
};
