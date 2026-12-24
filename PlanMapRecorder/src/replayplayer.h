#pragma once

#include <QFile>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>

class QUdpSocket;
class QTimer;

// 记录回放器（2026-12-22）：把某一项目的 bin 文件按**原始时间戳**重发到
// 该配置里的目的组播地址。
//
// 为什么必须按时间戳发：多路（视频 / 下行 / 上行）是同时录的，只有按当时
// 的包间隔重放，接收端看到的时序才和飞行当时一致。尽速灌数据会把 10 分钟
// 的流在几秒内放完，接收端直接丢包。
//
// 视频也走这条通路：不解码、不出画面，原始字节原样发出——符合
// "回放视频只要二进制"的需求。
class ReplayPlayer : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool playing READ playing NOTIFY stateChanged)
    Q_PROPERTY(int progress READ progress NOTIFY progressChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(QString currentFile READ currentFile NOTIFY stateChanged)

public:
    explicit ReplayPlayer(const QString &recordsRoot, QObject *parent = nullptr);
    ~ReplayPlayer() override;

    bool playing() const { return m_playing; }
    int progress() const;
    QString statusText() const { return m_status; }
    QString currentFile() const { return m_currentFile; }

    // itemName：配置里的项目名（定位记录目录）
    // fileNames：该项目目录下的 bin 文件名列表（按回放顺序）
    // dstGroup/dstPort：重发目标（组播）；localIp：出口网卡（空 = 默认）
    // speed：倍速（0.5 / 1 / 2 / 4）
    Q_INVOKABLE bool start(const QString &itemName, const QVariantList &fileNames,
                           const QString &dstGroup, int dstPort,
                           const QString &localIp, double speed);
    Q_INVOKABLE void stop();

signals:
    void stateChanged();
    void progressChanged();
    void message(const QString &text);

private:
    void step();
    bool openNextFile();
    void finish(const QString &status);

    QString m_recordsRoot;
    QStringList m_queue;
    int m_fileIndex = 0;
    QFile m_file;
    QUdpSocket *m_sock = nullptr;
    QTimer *m_timer = nullptr;
    qint64 m_totalBytes = 0;
    qint64 m_sentBytes = 0;
    quint64 m_lastTsUs = 0;
    bool m_hasLast = false;
    bool m_playing = false;
    QString m_status;
    QString m_currentFile;
    QString m_dstGroup;
    int m_dstPort = 0;
    double m_speed = 1.0;
    quint64 m_packets = 0;
    quint64 m_bad = 0;
};
