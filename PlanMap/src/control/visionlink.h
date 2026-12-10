#ifndef VISIONLINK_H
#define VISIONLINK_H

#include <QObject>
#include <QString>
#include <QTcpSocket>
#include <QTimer>
#include <QElapsedTimer>

// 视觉降落伴飞链路（对应 WSL 侧 vision_service.py 的 TCP 控制通道）
//
// 协议：纯文本行，UTF-8，\n 结尾
//   下发： START        开始"起飞 -> 视觉引导降落"
//          RETURN       返航入槽（飞机已在空中，伴飞端带回 home 上空再视觉降落）
//          ABORT        中止（悬停后切 LAND）
//   上报： PHASE <阶段> ALT <m> ERR <m> RANGE <m> [TAG big|small]
//          DONE <说明>
// TAG 是双尺度热切换的当前用码（旧版伴飞端不发该键，保持空串 → 面板显示 "—"）。
//
// 设计约定（与方案文档第 7 节一致）：地面站只负责任务级开关与状态显示，
// 制导/检测全部在伴飞端完成，地面站不参与内环。
class VisionLink : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool connected READ isConnected NOTIFY changed)
    Q_PROPERTY(QString phase READ phase NOTIFY changed)
    // 任务是否处于进行中（START/RETURN 已成功下发，直到 DONE/IDLE）。
    // 与 connected 解耦：8765 断线时任务可能仍在机上运行，视觉中止按钮
    // 必须保持可见（G7），离线点击走 m_abortPending 重连补发。
    Q_PROPERTY(bool taskActive READ taskActive NOTIFY changed)
    // 当前使用的标记尺度（big/small，双尺度热切换）——面板显示用
    Q_PROPERTY(QString activeTag READ activeTag NOTIFY changed)
    // 本次任务耗时（秒）：start 时清零计时，DONE 定格
    Q_PROPERTY(int taskSeconds READ taskSeconds NOTIFY changed)
    Q_PROPERTY(double altM READ altM NOTIFY changed)
    Q_PROPERTY(double errM READ errM NOTIFY changed)
    Q_PROPERTY(double rangeM READ rangeM NOTIFY changed)
    Q_PROPERTY(QString lastMessage READ lastMessage NOTIFY changed)
    Q_PROPERTY(QString endpoint READ endpoint WRITE setEndpoint NOTIFY endpointChanged)

public:
    explicit VisionLink(QObject *parent = nullptr);
    // 析构显式 abort：socket 带着 Connected/Closing 状态进入成员析构会走
    // disconnectFromHost 的完整收尾，Qt 5.12(MinGW) 在该路径已观测到堆
    // 校验崩溃（gdb 栈：~QTcpServer → ~QTcpSocket → disconnectFromHost）。
    // 产品里本对象随 app 存活、几乎不析构，这里按防御性清理处理。
    ~VisionLink() override;

    bool isConnected() const;
    QString phase() const { return m_phase; }
    bool taskActive() const { return m_taskActive; }
    QString activeTag() const { return m_tag; }
    int taskSeconds() const { return m_taskSeconds; }
    double altM() const { return m_alt; }
    double errM() const { return m_err; }
    double rangeM() const { return m_range; }
    QString lastMessage() const { return m_last; }
    QString endpoint() const { return m_endpoint; }
    void setEndpoint(const QString &endpoint);

    // QML 入口
    Q_INVOKABLE void connectToService();
    Q_INVOKABLE void startVisionLanding();
    // 返航入槽（方案 v1.1 2.③）：伴飞端把飞机从外面 GUIDED 带回 home 上空
    // （home = 机槽中心 = EKF 原点），再交视觉对准/下降段。地面站侧必须
    // 经 requestControl("dock") 门禁与确认框后才调用本方法。
    // 返回是否真正写出：未连接时返回 false，调用方必须显示失败而不是
    // 先报"已下发"（2026-12-09 返航入槽无响应修复）。
    Q_INVOKABLE bool startReturnDocking();
    Q_INVOKABLE void abortVision();

signals:
    void changed();
    void endpointChanged();

private slots:
    void onConnected();
    void onDisconnected();
    void onReadyRead();
    void onSocketError();

private:
    // 返回是否真正写出：未连接时返回 false（调用方必须据此改写提示，
    // 不能先报"已下发"再丢弃命令——2026-12-02 审查 S-06）
    bool sendLine(const QByteArray &line);
    void handleLine(const QString &line);
    void splitEndpoint(QString *host, quint16 *port) const;

    QTcpSocket m_socket;
    QTimer m_retry;
    QTimer m_tick;               // 任务计时心跳（1 s 刷新 taskSeconds，DONE 停表）
    QTimer m_keepAlive;          // STATUS 保活：检测半开连接并同步阶段
    QElapsedTimer m_lastRx;      // 最近一次收到服务端 PHASE/DONE 的时刻
    QString m_endpoint;          // "host:port"
    // COM-02：与伴飞端 UAV_CTRL_TOKEN 对应；空 = 旧行为（首行 STATUS）。
    QString m_token;
    QString m_phase;
    bool m_taskActive = false;
    QString m_tag;
    QElapsedTimer m_taskClock;
    int m_taskSeconds = 0;
    QString m_last;
    // 断线期间收到的 ABORT：中止是逃生动作，不能丢——重连成功后补发一次
    bool m_abortPending = false;
    double m_alt;
    double m_err;
    double m_range;
};

#endif // VISIONLINK_H
