#pragma once

#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QVariantList>

// 遥控器 / 手柄输入（2026-11-30）
//
// 为什么需要它：引导飞行的手动通道是 MAVLink MANUAL_CONTROL（ArduCopter 把它
// 转成 RC 通道覆盖），而虚拟摇杆只能鼠标拖。现场要用手柄或 RC 发射机
//（USB 摇杆模式）飞，必须把物理杆量接进同一条通道。
//
// 后端两种，按可用性自动选（仅 Windows；其它平台 connected 恒 false 保证可编）：
//   · XInput —— Xbox 兼容手柄，xinput1_4/1_3/9_1_0 动态加载（缺库不崩，
//     直接链接会让缺 DLL 的机器连程序都起不来）；
//   · WinMM 摇杆 —— joyGetPosEx，HID 游戏控制器；RC 发射机的 USB 摇杆模式
//     走这条（XInput 看不到普通 HID 摇杆）。
//
// 轴约定：内部统一成 6 个归一化轴 x/y/z/r/u/v ∈ [-1,1]
//   XInput：x=左摇杆横 y=左摇杆纵 z=右摇杆纵 r=右摇杆横 u=LT v=RT
//   WinMM ：x/y/z/r/u/v = 设备上报的同名轴（按 JOYCAPS 的 min/max 归一化，
//           设备没报的轴保持中立 0）
// 功能映射 = 轴映射串（roll,pitch,throttle,yaw 四段），段内 `<轴>` 或 `-<轴>`
//（负号 = 取反），默认 "x,y,z,r"。发射机轴序随厂商不同，所以映射可配
//（QML 摇杆面板提供下拉，持久化在 appSettings.rcAxisMap）。
//
// 本类只负责"读设备 → 归一化"，不发送任何 MAVLink 报文：与虚拟摇杆的仲裁在
// QML 侧单一 10Hz 发送器（enabled 且 active 时遥控器接管，摇杆盘只做回显）。
class RcInput : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool enabled READ enabled WRITE setEnabled NOTIFY enabledChanged)
    Q_PROPERTY(bool connected READ connected NOTIFY deviceChanged)
    Q_PROPERTY(QString deviceName READ deviceName NOTIFY deviceChanged)
    Q_PROPERTY(QString backend READ backend NOTIFY deviceChanged)
    Q_PROPERTY(double roll READ roll NOTIFY axesChanged)
    Q_PROPERTY(double pitch READ pitch NOTIFY axesChanged)
    Q_PROPERTY(double throttle READ throttle NOTIFY axesChanged)
    Q_PROPERTY(double yaw READ yaw NOTIFY axesChanged)
    // 杆量是否离开中位（已扣死区）：遥控器 enabled 且 active 才接管虚拟摇杆
    Q_PROPERTY(bool active READ active NOTIFY axesChanged)
    Q_PROPERTY(QString axisMap READ axisMap WRITE setAxisMap NOTIFY configChanged)
    Q_PROPERTY(int deadbandPercent READ deadbandPercent WRITE setDeadbandPercent
               NOTIFY configChanged)
    // 诊断：6 个归一化轴的原始值（面板显示，用来核对轴序）
    Q_PROPERTY(QVariantList rawAxes READ rawAxes NOTIFY axesChanged)

public:
    // 功能顺序固定：0 横滚 / 1 俯仰 / 2 油门 / 3 偏航
    struct AxisMap {
        int axis[4] = {0, 1, 2, 3};
        bool invert[4] = {false, false, false, false};
    };

    explicit RcInput(QObject *parent = nullptr);

    bool enabled() const { return m_enabled; }
    void setEnabled(bool enabled);
    bool connected() const { return m_connected; }
    QString deviceName() const { return m_deviceName; }
    QString backend() const { return m_backend; }
    double roll() const { return m_roll; }
    double pitch() const { return m_pitch; }
    double throttle() const { return m_throttle; }
    double yaw() const { return m_yaw; }
    bool active() const { return m_active; }
    QString axisMap() const { return m_axisMapText; }
    void setAxisMap(const QString &text);
    int deadbandPercent() const { return m_deadbandPercent; }
    void setDeadbandPercent(int percent);
    QVariantList rawAxes() const;

    // 轴映射串解析/序列化：非法段回落到该功能的默认轴，不整串作废
    static AxisMap parseAxisMap(const QString &text);
    static QString axisMapText(const AxisMap &map);
    // 设备原始值 → [-1,1]（WinMM 按 JOYCAPS 的 min/max 传入）
    static double normalizeRaw(quint32 raw, quint32 minimum = 0,
                               quint32 maximum = 65535);
    static double applyDeadband(double value, double deadband);

    // 立刻重新探测设备（插拔后免等 1s 枚举节流）
    Q_INVOKABLE void refreshDevice();

signals:
    void enabledChanged();
    void deviceChanged();
    void axesChanged();
    void configChanged();

private:
    // 设备能力快照（R13 2026-12-03 拆分）：readCapabilities 只负责"平台探测 +
    // 填能力"，applyCapabilities 只负责"写成员 + 发 deviceChanged"，
    // 探测失败/热插拔的状态复位仍留在 enumerateDevice。
    struct DeviceCaps {
        QString name;
        QString backend;
        int slot = -1;
        bool usingXinput = false;
        bool found = false;
        quint32 axisMin[6] = {0, 0, 0, 0, 0, 0};
        quint32 axisMax[6] = {65535, 65535, 65535, 65535, 65535, 65535};
        bool supported[6] = {true, true, true, true, true, true};
    };

    void poll();
    DeviceCaps readCapabilities() const;
    void applyCapabilities(const DeviceCaps &caps);
    void enumerateDevice();
    void readAxes();
    void setDisconnected();
    void updateMapped();

    QTimer m_timer;
    QElapsedTimer m_enumClock;
    AxisMap m_map;
    QString m_axisMapText;
    int m_deadbandPercent = 8;
    bool m_enabled = false;
    bool m_connected = false;
    bool m_active = false;
    QString m_deviceName;
    QString m_backend;
    double m_axes[6] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
    // WinMM 逐轴范围/支持位（enumerate 时取 JOYCAPS），XInput 不用
    quint32 m_axisMin[6] = {0, 0, 0, 0, 0, 0};
    quint32 m_axisMax[6] = {65535, 65535, 65535, 65535, 65535, 65535};
    bool m_axisSupported[6] = {true, true, true, true, true, true};
    double m_roll = 0.0;
    double m_pitch = 0.0;
    double m_throttle = 0.5;
    double m_yaw = 0.0;
    int m_xinputSlot = -1;
    bool m_usingXinput = false;
};
