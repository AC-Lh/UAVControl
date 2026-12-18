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

} // namespace StartupConfig
