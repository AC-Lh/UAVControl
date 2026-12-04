#include "rcinput.h"

#include <QDebug>
#include <QtGlobal>

#ifdef Q_OS_WIN
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  include <mmsystem.h>
#  include <xinput.h>
#endif

namespace {

constexpr int kPollMs = 50;        // 20 Hz：虚拟摇杆 10 Hz 回显够用，开销可忽略
constexpr int kEnumMs = 1000;      // 设备枚举节流（插拔识别）
constexpr double kAxisEpsilon = 0.001;
constexpr char kAxisLetters[] = "xyzruv";

#ifdef Q_OS_WIN
using XInputGetStateFn = DWORD(WINAPI *)(DWORD, XINPUT_STATE *);

// XInput 动态加载（2026-11-30）：xinput1_4 只在 Win8+ 存在，1_3 覆盖 Win7，
// 9_1_0 是 Windows 自带的兜底。直接链接会让缺 DLL 的机器连程序都起不来。
XInputGetStateFn xinputGetState()
{
    static const XInputGetStateFn fn = []() -> XInputGetStateFn {
        const wchar_t *names[] = {L"xinput1_4.dll", L"xinput1_3.dll",
                                  L"xinput9_1_0.dll"};
        for (const wchar_t *name : names) {
            HMODULE module = ::LoadLibraryW(name);
            if (!module)
                continue;
            auto proc = reinterpret_cast<XInputGetStateFn>(
                ::GetProcAddress(module, "XInputGetState"));
            if (proc)
                return proc;
            ::FreeLibrary(module);
        }
        return nullptr;
    }();
    return fn;
}
#endif

} // namespace

RcInput::RcInput(QObject *parent)
    : QObject(parent)
    , m_axisMapText(QStringLiteral("x,y,z,r"))
{
    m_map = parseAxisMap(m_axisMapText);
    m_enumClock.start();
    m_timer.setInterval(kPollMs);
    connect(&m_timer, &QTimer::timeout, this, &RcInput::poll);
    m_timer.start();
    enumerateDevice();
}

void RcInput::setEnabled(bool enabled)
{
    if (m_enabled == enabled)
        return;
    m_enabled = enabled;
    qInfo("[RC] 遥控器输入 %s", m_enabled ? "已启用" : "已停用");
    emit enabledChanged();
}

void RcInput::setAxisMap(const QString &text)
{
    const AxisMap map = parseAxisMap(text);
    const QString canonical = axisMapText(map);
    if (canonical == m_axisMapText)
        return;
    m_map = map;
    m_axisMapText = canonical;
    emit configChanged();
    updateMapped();
}

void RcInput::setDeadbandPercent(int percent)
{
    const int clamped = qBound(0, percent, 30);
    if (clamped == m_deadbandPercent)
        return;
    m_deadbandPercent = clamped;
    emit configChanged();
    updateMapped();
}

QVariantList RcInput::rawAxes() const
{
    QVariantList list;
    for (int i = 0; i < 6; ++i)
        list.append(m_axes[i]);
    return list;
}

RcInput::AxisMap RcInput::parseAxisMap(const QString &text)
{
    AxisMap map;
    const QStringList parts = text.split(QLatin1Char(','));
    const QString letters = QString::fromLatin1(kAxisLetters);
    for (int i = 0; i < 4; ++i) {
        QString token = parts.value(i).trimmed().toLower();
        const bool invert = token.startsWith(QLatin1Char('-'));
        if (invert)
            token = token.mid(1);
        const int index = token.size() == 1 ? letters.indexOf(token.at(0)) : -1;
        // 非法段回落到该功能的默认轴：单段写错不整串作废（映射串是持久化值）
        map.axis[i] = index < 0 ? i : index;
        map.invert[i] = index < 0 ? false : invert;
    }
    return map;
}

QString RcInput::axisMapText(const AxisMap &map)
{
    QStringList parts;
    for (int i = 0; i < 4; ++i) {
        QString token = QString(QChar::fromLatin1(kAxisLetters[map.axis[i]]));
        if (map.invert[i])
            token.prepend(QLatin1Char('-'));
        parts.append(token);
    }
    return parts.join(QLatin1Char(','));
}

double RcInput::normalizeRaw(quint32 raw, quint32 minimum, quint32 maximum)
{
    if (maximum <= minimum)
        return 0.0;
    const double t = (static_cast<double>(raw) - static_cast<double>(minimum))
                     / (static_cast<double>(maximum) - static_cast<double>(minimum));
    return qBound(-1.0, t * 2.0 - 1.0, 1.0);
}

double RcInput::applyDeadband(double value, double deadband)
{
    if (deadband <= 0.0)
        return value;
    return qAbs(value) <= deadband ? 0.0 : value;
}

void RcInput::refreshDevice()
{
    m_enumClock.restart();
    enumerateDevice();
    if (m_connected)
        readAxes();
    updateMapped();
}

void RcInput::poll()
{
    if (m_enumClock.elapsed() >= kEnumMs) {
        m_enumClock.restart();
        enumerateDevice();
    }
    if (m_connected)
        readAxes();
    updateMapped();
}

void RcInput::enumerateDevice()
{
    const DeviceCaps caps = readCapabilities();
    if (!caps.found) {
        const bool changed = m_connected;
        m_connected = false;
        m_active = false;
        m_deviceName.clear();
        m_backend.clear();
        m_xinputSlot = -1;
        m_usingXinput = false;
        for (int i = 0; i < 6; ++i)
            m_axes[i] = 0.0;
        if (changed) {
            qInfo("[RC] 未检测到遥控器/手柄");
            emit deviceChanged();
        }
        return;
    }

    const bool changed = !m_connected || caps.name != m_deviceName
                         || caps.backend != m_backend;
    applyCapabilities(caps);
    if (changed) {
        qInfo("[RC] 设备已连接: %s (%s)", qPrintable(caps.name),
              qPrintable(caps.backend));
        emit deviceChanged();
    }
}

// 平台探测：XInput 优先（轴序固定，映射最可预期），否则 WinMM HID 摇杆
//（RC 发射机的 USB 摇杆模式走这条，XInput 看不到普通 HID 摇杆）。
// 只填能力，不改任何成员状态。
RcInput::DeviceCaps RcInput::readCapabilities() const
{
    DeviceCaps caps;

#ifdef Q_OS_WIN
    if (XInputGetStateFn getState = xinputGetState()) {
        for (DWORD i = 0; i < 4 && !caps.found; ++i) {
            XINPUT_STATE state{};
            if (getState(i, &state) == ERROR_SUCCESS) {
                caps.slot = static_cast<int>(i);
                caps.usingXinput = true;
                caps.found = true;
                caps.name = QStringLiteral("XInput 手柄 %1").arg(i + 1);
                caps.backend = QStringLiteral("XInput");
            }
        }
    }
    // 普通 HID 摇杆（RC 发射机 USB 摇杆模式）走 WinMM 老接口
    if (!caps.found) {
        JOYCAPSW winmmCaps{};
        if (::joyGetDevCapsW(JOYSTICKID1, &winmmCaps,
                             sizeof(winmmCaps)) == JOYERR_NOERROR) {
            JOYINFOEX info{};
            info.dwSize = sizeof(info);
            info.dwFlags = JOY_RETURNALL;
            if (::joyGetPosEx(JOYSTICKID1, &info) == JOYERR_NOERROR) {
                caps.found = true;
                caps.name = QString::fromWCharArray(winmmCaps.szPname).trimmed();
                if (caps.name.isEmpty())
                    caps.name = QStringLiteral("USB 摇杆");
                caps.backend = QStringLiteral("WinMM");
                caps.axisMin[0] = winmmCaps.wXmin; caps.axisMax[0] = winmmCaps.wXmax;
                caps.axisMin[1] = winmmCaps.wYmin; caps.axisMax[1] = winmmCaps.wYmax;
                caps.axisMin[2] = winmmCaps.wZmin; caps.axisMax[2] = winmmCaps.wZmax;
                caps.axisMin[3] = winmmCaps.wRmin; caps.axisMax[3] = winmmCaps.wRmax;
                caps.axisMin[4] = winmmCaps.wUmin; caps.axisMax[4] = winmmCaps.wUmax;
                caps.axisMin[5] = winmmCaps.wVmin; caps.axisMax[5] = winmmCaps.wVmax;
                caps.supported[0] = true;
                caps.supported[1] = true;
                caps.supported[2] = (winmmCaps.wCaps & JOYCAPS_HASZ) != 0;
                caps.supported[3] = (winmmCaps.wCaps & JOYCAPS_HASR) != 0;
                caps.supported[4] = (winmmCaps.wCaps & JOYCAPS_HASU) != 0;
                caps.supported[5] = (winmmCaps.wCaps & JOYCAPS_HASV) != 0;
            }
        }
    }
#endif
    return caps;
}

// 能力快照落到成员（逐轴范围/支持位只在 WinMM 路径有实际值）。
void RcInput::applyCapabilities(const DeviceCaps &caps)
{
    m_connected = true;
    m_deviceName = caps.name;
    m_backend = caps.backend;
    m_xinputSlot = caps.slot;
    m_usingXinput = caps.usingXinput;
    for (int i = 0; i < 6; ++i) {
        m_axisMin[i] = caps.axisMin[i];
        m_axisMax[i] = caps.axisMax[i];
        m_axisSupported[i] = caps.supported[i];
    }
}

void RcInput::readAxes()
{
    bool ok = false;
#ifdef Q_OS_WIN
    if (m_usingXinput && m_xinputSlot >= 0) {
        if (XInputGetStateFn getState = xinputGetState()) {
            XINPUT_STATE state{};
            if (getState(static_cast<DWORD>(m_xinputSlot), &state) == ERROR_SUCCESS) {
                const XINPUT_GAMEPAD &pad = state.Gamepad;
                m_axes[0] = qBound(-1.0, pad.sThumbLX / 32767.0, 1.0);
                m_axes[1] = qBound(-1.0, pad.sThumbLY / 32767.0, 1.0);
                m_axes[2] = qBound(-1.0, pad.sThumbRY / 32767.0, 1.0);
                m_axes[3] = qBound(-1.0, pad.sThumbRX / 32767.0, 1.0);
                m_axes[4] = pad.bLeftTrigger / 127.5 - 1.0;
                m_axes[5] = pad.bRightTrigger / 127.5 - 1.0;
                ok = true;
            }
        }
    } else {
        JOYINFOEX info{};
        info.dwSize = sizeof(info);
        info.dwFlags = JOY_RETURNALL;
        if (::joyGetPosEx(JOYSTICKID1, &info) == JOYERR_NOERROR) {
            const DWORD raw[6] = {info.dwXpos, info.dwYpos, info.dwZpos,
                                  info.dwRpos, info.dwUpos, info.dwVpos};
            for (int i = 0; i < 6; ++i) {
                m_axes[i] = m_axisSupported[i]
                    ? normalizeRaw(raw[i], m_axisMin[i], m_axisMax[i]) : 0.0;
            }
            ok = true;
        }
    }
#endif
    if (!ok)
        setDisconnected();
}

void RcInput::setDisconnected()
{
    if (!m_connected)
        return;
    m_connected = false;
    m_active = false;
    m_usingXinput = false;
    m_xinputSlot = -1;
    for (int i = 0; i < 6; ++i)
        m_axes[i] = 0.0;
    qInfo("[RC] 设备已断开");
    emit deviceChanged();
}

void RcInput::updateMapped()
{
    const double deadband = m_deadbandPercent / 100.0;
    const auto axisValue = [this](int fn) {
        const double value = m_axes[m_map.axis[fn]];
        return m_map.invert[fn] ? -value : value;
    };
    const double roll = applyDeadband(axisValue(0), deadband);
    const double pitch = applyDeadband(axisValue(1), deadband);
    const double yaw = applyDeadband(axisValue(3), deadband);
    double throttle = (axisValue(2) + 1.0) * 0.5;
    // 油门中位 = 悬停：中位附近同样扣死区，避免静止漂移把 500 推成 49x
    if (qAbs(throttle - 0.5) <= deadband * 0.5)
        throttle = 0.5;
    const bool active = roll != 0.0 || pitch != 0.0 || yaw != 0.0
                        || throttle != 0.5;

    const bool changed = qAbs(roll - m_roll) > kAxisEpsilon
        || qAbs(pitch - m_pitch) > kAxisEpsilon
        || qAbs(throttle - m_throttle) > kAxisEpsilon
        || qAbs(yaw - m_yaw) > kAxisEpsilon
        || active != m_active;
    m_roll = roll;
    m_pitch = pitch;
    m_throttle = throttle;
    m_yaw = yaw;
    m_active = active;
    if (changed)
        emit axesChanged();
}
