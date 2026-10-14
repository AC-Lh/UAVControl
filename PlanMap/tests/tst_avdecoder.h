#pragma once

#include <QObject>

class TestAvDecoder : public QObject
{
    Q_OBJECT
private slots:
    // 编译门禁：无 FFmpeg 时 open 必须失败且错误信息可读（桩语义）；
    // 有 FFmpeg 时必须能正常打开
    void openGateDependsOnLibrary();
#ifdef HAVE_FFMPEG
    // 合成 H.264 环回：x264 编码 3 帧纯色 → Annex-B → 解码 → QImage 尺寸一致
    void syntheticH264RoundTrip();
    // H.265 解码器可打开（不生成码流，验证 find_decoder）
    void h265DecoderAvailable();
    // 坏数据不断流：垃圾帧喂入只计数不崩溃
    void garbageFramesDoNotKillDecoder();
#endif
};
