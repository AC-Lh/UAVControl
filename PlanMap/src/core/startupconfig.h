#pragma once

#include <QString>

// 启动期环境/身份配置（2026-12-16 自 main.cpp 迁出，拆分方案见
// docs/main架构拆分分析-20261216.md）。
// 全部为无状态自由函数：只承载"读环境变量 / 设应用标识 / 诊断输出"，
// 不含任何服务装配逻辑——接线一律留在 main.cpp / AppServices。
namespace StartupConfig {

// HiDPI 缩放 + MSAA 抗锯齿档。必须在构造 QGuiApplication 之前调用，
// 否则高 DPI 屏上界面会异常偏小。
void applyUiAttributes();

// QSettings 组织/应用标识：不设这两个值，Qt.labs.settings 的持久化
// 全部静默失效。
void applyApplicationIdentity();

// TLS 可用性诊断：在线瓦片是 HTTPS-only，缺 OpenSSL 表现为
// 「地图全白且无任何报错」——启动就把实情打出来。
// 日志一律用 ASCII：Windows 控制台默认按 GBK 解码，中文 qInfo 会乱码。
void logSslSupport();

// 读 MAVLINK_PORT 环境变量（1-65535 合法），未配置/非法回退 14550。
quint16 mavlinkUdpPort();

// 读 PLANMAP_VIDEO_URL 环境变量（现场部署预配置图传地址），
// 未配置返回空串。
QString videoUrlFromEnv();

// ---- 运行期行为参数（2026-12-22：原硬编码常量外化为环境变量，默认值不变）----
// 视觉伴飞链路：断线重连间隔 / STATUS 保活间隔 / 无下行判离线超时（ms）。
// 环境变量：PLANMAP_VISION_RETRY_MS / _KEEPALIVE_MS / _KEEPALIVE_TIMEOUT_MS
int visionRetryIntervalMs();
int visionKeepAliveMs();
int visionKeepAliveTimeoutMs();

// 飞控控制指令：ACK 超时 / 模式确认超时 / 执行中确认超时（ms）/ 未收 ACK 重发次数。
// 环境变量：PLANMAP_FC_ACK_TIMEOUT_MS / _MODE_TIMEOUT_MS / _EXEC_TIMEOUT_MS / _MAX_RETRIES
int flightAckTimeoutMs();
int flightModeTimeoutMs();
int flightExecutingTimeoutMs();
int flightMaxRetries();

// 图传接收：SRT latency / SRT URL timeout / UDP 读超时（µs）与 SRT 缺省端口。
// 环境变量：PLANMAP_SRT_LATENCY_US / PLANMAP_SRT_TIMEOUT_US /
//           PLANMAP_UDP_TIMEOUT_US / PLANMAP_SRT_PORT
int srtLatencyUs();
int srtTimeoutUs();
int udpReadTimeoutUs();
int srtDefaultPort();

// 图传重连与无帧看门狗：退避基数 / 封顶 / 无帧超时（ms）。
// 环境变量：PLANMAP_RECONNECT_BASE_MS / _CAP_MS / PLANMAP_NOFRAME_TIMEOUT_MS
int reconnectBaseMs();
int reconnectCapMs();
int noFrameTimeoutMs();

// 离线瓦片预下载：节流间隔 / 单瓦片请求超时 / 失败重试延时（ms）。
// 环境变量：PLANMAP_TILE_PACE_MS / PLANMAP_TILE_REQUEST_TIMEOUT_MS /
//           PLANMAP_TILE_RETRY_DELAY_MS
int tilePaceMs();
int tileRequestTimeoutMs();
int tileRetryDelayMs();

// 引导绕点：圆周地速（m/s）与指令 ACK 超时（ms）。
// 环境变量：PLANMAP_ORBIT_SPEED_MPS / PLANMAP_GUIDED_ACK_TIMEOUT_MS
double guidedOrbitSpeedMps();
int guidedAckTimeoutMs();

} // namespace StartupConfig
