#pragma once

#include <QByteArray>
#include <QElapsedTimer>
#include <QFile>
#include <QObject>
#include <QString>
#include <QVariantList>

// 前置声明隔离 FFmpeg 头（同 AvDecoder 模式：FFmpeg 只出现在 .cpp 的
// HAVE_FFMPEG 分支内，头文件可被无 FFmpeg 环境的测试工程直接编译）
struct AVFormatContext;

// 图传录像器：把视频码流录制为 MPEG-TS 文件（零重编码）。
//
// 为什么选 TS 而不是 MP4：TS 是自同步流格式，参数集（SPS/PPS）随流内
// 关键帧携带、无全局头——断电/崩溃截断的文件仍可播放到中断处；MP4 的
// moov 尾箱在正常 close 前不存在，异常退出 = 整个文件报废。现场录像
// 恰恰最需要在异常情况下保住已录内容。
//
// 两种入口对应两条采集链路（由 VideoController 转发）：
//   onTsPacket —— SRT 链路：feed 的 frame 本就是 188B TS 包，直写模式
//                 （TS 包原样拼接即合法文件，零 mux 开销）；
//   onFrame    —— RTP 链路：Annex-B 裸流，mux 模式（FFmpeg 封装）。
//                 H264/H265 等到含关键帧（IDR）的帧才开始写——从 P 帧
//                 起录，直到下个 IDR 之前都解不出来，整段花屏。
//                 其他编码（测试用 mpeg4 等，无法 NAL 扫描）首帧即写。
//
// 状态语义：start() 后 recording=true；mux 模式下 waitingKey=true 表示
// 还没等到关键帧（文件尚未创建）。流断开时 VideoController 联动 stop：
// 未写出任何数据的会话不落空文件。
//
// 线程模型：全部入口在主线程（VideoController 的帧信号同线程），无锁。
// 文件写入走 QFile 缓冲（不逐包 flush，stop 时统一落盘）。
class VideoRecorder : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY stateChanged)
    Q_PROPERTY(bool waitingKey READ waitingKey NOTIFY stateChanged)
    Q_PROPERTY(QString filePath READ filePath NOTIFY stateChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY stateChanged)
    Q_PROPERTY(int elapsedSec READ elapsedSec NOTIFY stateChanged)
    // 录像容量预算（MB，2026-11-06 设置页可配）：每次起录前按它清理最旧
    // 录像，避免长航时录制把现场磁盘吃满。默认 2048（沿用原硬编码）。
    Q_PROPERTY(int budgetMb READ budgetMb WRITE setBudgetMb NOTIFY budgetChanged)
    // 录像内容墙钟锚点（Unix 微秒，阶段③）：wallStartUs = 首个视频数据写入
    // 时刻、wallEndUs = 停录时刻。用于与 tlog 时间轴做亚秒级对齐匹配。
    // 0 = 尚未写数据/未知（旧录像无 sidecar 时为 0）。
    Q_PROPERTY(qint64 wallStartUs READ wallStartUs NOTIFY stateChanged)
    Q_PROPERTY(qint64 wallEndUs READ wallEndUs NOTIFY stateChanged)

public:
    // 码流类型（onFrame 的 codec 参数；决定 mux 模式是否等待关键帧）
    enum StreamCodec { CodecH264 = 0, CodecH265 = 1, CodecOther = 2, CodecMJPEG = 3 };
    Q_ENUM(StreamCodec)

    explicit VideoRecorder(QObject *parent = nullptr);
    ~VideoRecorder() override;

    bool recording() const { return m_recording; }
    bool waitingKey() const { return m_waitingKey; }
    QString filePath() const { return m_filePath; }
    QString statusText() const { return m_statusText; }
    int elapsedSec() const;
    qint64 wallStartUs() const { return m_wallStartUs; }
    qint64 wallEndUs() const { return m_wallEndUs; }
    int budgetMb() const { return m_budgetMb; }
    // 夹紧到现场可用范围（64 MB ~ 32 GB）：0/负值/超大值一律归位，
    // 不让一个坏设置变成"每次起录清空全部录像"或"永不清理"。
    void setBudgetMb(int mb);

    // 会话输出目录（2026-12-14 一次飞行一个文件夹）：设置后录像写进
    // <dir>/video.ts，与 data.tlog 同目录。空 = 沿用 recordings 目录 +
    // rec_ 时间戳命名（原手动录制行为不变）。
    void setOutputDir(const QString &dir) { m_outputDir = dir; }
    QString outputDir() const { return m_outputDir; }

    // 开始录制（无参：编码类型由首帧携带）。重复 start 幂等返回 true。
    Q_INVOKABLE bool start();
    Q_INVOKABLE void stop();

    // 录像根目录（视频/PlanMap/recordings）
    Q_INVOKABLE QString recordingsRoot() const;
    // 录像列表：[{name, sizeBytes, modifiedText}]，按修改时间降序
    Q_INVOKABLE QVariantList listRecordings() const;
    // 删除录像：fileName 仅允许文件名字符（拒绝路径分隔符防穿越）
    Q_INVOKABLE bool removeRecording(const QString &fileName);
    // UX-ER-07：删除可撤销——removeRecording 实际移入 <recordings>/.trash/
    //（文件名前加删除时刻前缀），本条按名字把最近一次删除移回列表。
    // 回收目录 7 天后在下次删除时惰性清理；restore 失败（已过期/不存在）返回 false。
    Q_INVOKABLE bool restoreRecording(const QString &fileName);
    // 容量清理：按修改时间从最旧删起，直到录像总量 ≤ maxBytes。
    // 返回删除的文件数。start() 每次按 2GB 预算自动调用（长航时录制
    // 不会吃满现场磁盘）；设置页也可手动调用。
    Q_INVOKABLE int pruneRecordings(qint64 maxBytes);

    // ---- 帧流入口（VideoController 转发）----
    // 失败收口：外部检测到不可录制状态时置错误文案并停止（保留文案）
    void fail(const QString &message);
    // SRT：TS 包直写
    void onTsPacket(const QByteArray &packet);
    // RTP：Annex-B 裸流 mux。codec 用具名枚举而非 int：三处码流枚举
    // （Depacketizer/AvDecoder/Recorder）编号恰好同构，int 桥接会让重排
    // 编号静默走错分支（2026-12-02 审查 S-30）
    void onFrame(StreamCodec codec, const QByteArray &annexb, qint64 timestamp);

signals:
    void stateChanged();
    void budgetChanged();

private:
    void setStatus(const QString &text);
    void finishSilently();
    // 把 wallStartUs/wallEndUs 落 sidecar（<录像>.meta），供回放阶段与
    // tlog 时间轴做亚秒对齐
    void writeMetaFile();
    // Annex-B 里是否有关键帧 NAL（H264 type 5；H265 type 19/20）
    static bool annexbHasKeyFrame(const QByteArray &data, bool h265);

    bool m_recording = false;
    bool m_waitingKey = false;
    bool m_directMode = false;         // true=TS 直写（SRT），false=mux（RTP）
    QString m_filePath;
    QString m_statusText;
    // 失败收口：失败文案先寄存，stop() 不得用"已录制 N 秒"覆盖
    //（2026-12-02 审查 S-10）
    QString m_pendingFailure;
    QElapsedTimer m_elapsed;
    bool m_elapsedValid = false;

    QFile m_directFile;                // 直写模式的输出文件
    // FFmpeg mux 上下文（HAVE_FFMPEG 下有效；无 FFmpeg 时录制退化为
    // 空操作并提示"解码库未启用"，与 AvDecoder 同一桩纪律）
    AVFormatContext *m_fmt = nullptr;
    qint64 m_baseTimestamp = -1;       // mux 模式首帧基准（pts 归零）
    qint64 m_bytesWritten = 0;
    int m_packetAllocFailures = 0;     // av_new_packet 连续失败计数
    int m_budgetMb = 2048;             // 录像容量预算（设置页可配）
    QString m_outputDir;               // 会话输出目录（空 = recordings 目录）
    qint64 m_wallStartUs = 0;          // 首个视频数据写入的墙钟（Unix 微秒）
    qint64 m_wallEndUs = 0;            // 停录墙钟（Unix 微秒）
};
