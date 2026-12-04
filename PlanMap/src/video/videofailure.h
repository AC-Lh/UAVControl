#pragma once

#include <QMetaType>
#include <QString>

// 视频链路统一失败分类（CQ-5 2026-12-04）。
// 由 RtspClient / SrtReceiver 在失败源头产生，VideoController 只做
// 枚举 → QML 字符串/处置建议的映射，禁止再解析中文错误文本。
enum class VideoFailure {
    None = 0,
    Url,
    Network,
    Auth,
    NoVideo,
    Timeout,
    Media,
    Decoder,
    Protocol,
    Unknown
};

Q_DECLARE_METATYPE(VideoFailure)

// 跨线程信号（SrtReceiver 工作线程 → VideoController GUI 线程）需要
// 在启动时注册一次；实现见 videofailure.cpp。
void registerVideoFailureMetaType();

// 保持既有 failureKind 的 8 个字符串不变；Protocol 归入 media，
// 避免新增 QML 分支。新增枚举值时先在这里明确 UI 语义。
inline QString videoFailureKind(VideoFailure code)
{
    switch (code) {
    case VideoFailure::None:
        return QStringLiteral("none");
    case VideoFailure::Url:
        return QStringLiteral("url");
    case VideoFailure::Network:
        return QStringLiteral("network");
    case VideoFailure::Auth:
        return QStringLiteral("auth");
    case VideoFailure::NoVideo:
        return QStringLiteral("noVideo");
    case VideoFailure::Timeout:
        return QStringLiteral("timeout");
    case VideoFailure::Media:
    case VideoFailure::Protocol:
        return QStringLiteral("media");
    case VideoFailure::Decoder:
        return QStringLiteral("decoder");
    default:
        return QStringLiteral("unknown");
    }
}
