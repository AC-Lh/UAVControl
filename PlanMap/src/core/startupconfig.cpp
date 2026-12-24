#include "core/startupconfig.h"

#include <QCoreApplication>
#include <QDebug>
#include <QGuiApplication>
#include <QSslSocket>
#include <QSurfaceFormat>

namespace {

// 读整型环境变量并做范围校验：未配置/非数字/越界一律回退默认值，
// 保证外化配置不因一个坏值破坏既有行为。
int envIntInRange(const char *name, int fallback, int minValue, int maxValue)
{
    bool ok = false;
    const int value = qEnvironmentVariableIntValue(name, &ok);
    if (!ok || value < minValue || value > maxValue)
        return fallback;
    return value;
}

double envDoubleInRange(const char *name, double fallback,
                        double minValue, double maxValue)
{
    bool ok = false;
    const double value = qEnvironmentVariable(name).trimmed().toDouble(&ok);
    if (!ok || !qIsFinite(value) || value < minValue || value > maxValue)
        return fallback;
    return value;
}

} // namespace

namespace StartupConfig {

// PlanMap.exe.manifest 声明了 dpiAware=true，即由程序自己承担缩放。
// 必须在构造 QGuiApplication 之前开启，否则高 DPI 屏上界面会异常偏小。
void applyUiAttributes()
{
    QGuiApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication::setAttribute(Qt::AA_UseHighDpiPixmaps);

    // 抗锯齿（2026-10-23 组件锯齿修复）：Qt Quick 场景窗口默认 0 samples、
    // 无 MSAA，而 Qt 5 的两处绘制全依赖帧缓冲多重采样做边缘 AA——
    //   · QtQuick.Shapes（GeometryRenderer）：Qt 5 自身不做边缘 AA，罗盘
    //     指针（CompassGauge）的 PathSvg 全靠它；
    //   · 所有旋转图元：姿态仪天地/地平线/刻度梯（DronePFD）是滚转旋转
    //     的矩形，非轴向直边在 0 sample 下硬边锯齿 + 滚转时闪烁爬行。
    // 8x MSAA 在桌面 GPU 上开销可忽略（整窗一块多重采样 FBO，非逐元素）。
    // 现场核显/4K 可经 PLANMAP_MSAA=0/2/4 降档（0 = 关闭）。
    QSurfaceFormat fmt = QSurfaceFormat::defaultFormat();
    int msaaSamples = 8;
    bool msaaOk = false;
    const int envSamples = qEnvironmentVariableIntValue("PLANMAP_MSAA", &msaaOk);
    if (msaaOk && (envSamples == 0 || envSamples == 2
                   || envSamples == 4 || envSamples == 8)) {
        msaaSamples = envSamples;
    }
    fmt.setSamples(msaaSamples);
    QSurfaceFormat::setDefaultFormat(fmt);
}

void applyApplicationIdentity()
{
    QCoreApplication::setOrganizationName(QStringLiteral("PlanMap"));
    QCoreApplication::setApplicationName(QStringLiteral("PlanMap"));
}

void logSslSupport()
{
    qInfo() << "[SSL] supportsSsl   =" << QSslSocket::supportsSsl();
    qInfo() << "[SSL] build-time ver=" << QSslSocket::sslLibraryBuildVersionString();
    qInfo() << "[SSL] runtime  ver=" << QSslSocket::sslLibraryVersionString();
    if (!QSslSocket::supportsSsl()) {
        qWarning() << "[SSL] NOT AVAILABLE -- online tiles will all fail to load"
                   << "(offline MBTiles is unaffected). Put OpenSSL DLLs matching the"
                   << "build-time version above next to the exe.";
    }
}

quint16 mavlinkUdpPort()
{
    bool portOk = false;
    const int configuredPort = qEnvironmentVariableIntValue("MAVLINK_PORT", &portOk);
    if (portOk && configuredPort > 0 && configuredPort <= 65535)
        return static_cast<quint16>(configuredPort);
    return 14550;
}

QString videoUrlFromEnv()
{
    return qEnvironmentVariable("PLANMAP_VIDEO_URL");
}

int visionRetryIntervalMs()
{
    return envIntInRange("PLANMAP_VISION_RETRY_MS", 3000, 100, 600000);
}

int visionKeepAliveMs()
{
    return envIntInRange("PLANMAP_VISION_KEEPALIVE_MS", 5000, 100, 600000);
}

int visionKeepAliveTimeoutMs()
{
    return envIntInRange("PLANMAP_VISION_KEEPALIVE_TIMEOUT_MS", 15000,
                         1000, 3600000);
}

int flightAckTimeoutMs()
{
    return envIntInRange("PLANMAP_FC_ACK_TIMEOUT_MS", 3000, 1, 600000);
}

int flightModeTimeoutMs()
{
    return envIntInRange("PLANMAP_FC_MODE_TIMEOUT_MS", 5000, 1, 600000);
}

int flightExecutingTimeoutMs()
{
    return envIntInRange("PLANMAP_FC_EXEC_TIMEOUT_MS", 15000, 1, 600000);
}

int flightMaxRetries()
{
    return envIntInRange("PLANMAP_FC_MAX_RETRIES", 2, 0, 20);
}

int srtLatencyUs()
{
    return envIntInRange("PLANMAP_SRT_LATENCY_US", 120000, 0, 60000000);
}

int srtTimeoutUs()
{
    return envIntInRange("PLANMAP_SRT_TIMEOUT_US", 3000000, 1000, 2000000000);
}

int udpReadTimeoutUs()
{
    return envIntInRange("PLANMAP_UDP_TIMEOUT_US", 5000000, 1000, 2000000000);
}

int srtDefaultPort()
{
    return envIntInRange("PLANMAP_SRT_PORT", 8890, 1, 65535);
}

int reconnectBaseMs()
{
    return envIntInRange("PLANMAP_RECONNECT_BASE_MS", 2000, 100, 600000);
}

int reconnectCapMs()
{
    return envIntInRange("PLANMAP_RECONNECT_CAP_MS", 30000, 100, 3600000);
}

int noFrameTimeoutMs()
{
    return envIntInRange("PLANMAP_NOFRAME_TIMEOUT_MS", 5000, 500, 600000);
}

int tilePaceMs()
{
    return envIntInRange("PLANMAP_TILE_PACE_MS", 120, 0, 60000);
}

int tileRequestTimeoutMs()
{
    return envIntInRange("PLANMAP_TILE_REQUEST_TIMEOUT_MS", 15000, 500, 600000);
}

int tileRetryDelayMs()
{
    return envIntInRange("PLANMAP_TILE_RETRY_DELAY_MS", 500, 0, 60000);
}

double guidedOrbitSpeedMps()
{
    return envDoubleInRange("PLANMAP_ORBIT_SPEED_MPS", 3.0, 0.1, 30.0);
}

int guidedAckTimeoutMs()
{
    return envIntInRange("PLANMAP_GUIDED_ACK_TIMEOUT_MS", 3000, 1, 600000);
}

} // namespace StartupConfig
