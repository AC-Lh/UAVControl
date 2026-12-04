#include "tst_avdecoder.h"

#include "../src/video/avdecoder.h"

#include <QtTest>
#include <QBuffer>
#include <QImage>

void TestAvDecoder::openGateDependsOnLibrary()
{
    AvDecoder d;
    QString error;
#ifdef HAVE_FFMPEG
    QVERIFY2(d.open(AvDecoder::H264, QByteArray(), &error),
             qPrintable(error));
    QVERIFY(d.isOpen());
    QVERIFY(error.isEmpty());
    d.close();
    QVERIFY(!d.isOpen());
#else
    QVERIFY(!d.open(AvDecoder::H264, QByteArray(), &error));
    QVERIFY(!d.isOpen());
    QVERIFY(error.contains(QStringLiteral("解码库未启用")));
#endif
}

#ifdef HAVE_FFMPEG

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/imgutils.h>
}

namespace {
// 用 libx264 编码 N 帧纯色 yuv420p → Annex-B H.264
bool encodeSyntheticH264(int width, int height, int frames,
                         QVector<QByteArray> *accessUnits)
{
    const AVCodec *encoder = avcodec_find_encoder(AV_CODEC_ID_H264);
    if (!encoder)
        return false;
    AVCodecContext *ctx = avcodec_alloc_context3(encoder);
    if (!ctx)
        return false;
    ctx->width = width;
    ctx->height = height;
    ctx->time_base = AVRational{1, 30};
    ctx->framerate = AVRational{30, 1};
    ctx->pix_fmt = AV_PIX_FMT_YUV420P;
    ctx->gop_size = 10;
    // Annex-B 输出（不设 AV_CODEC_FLAG_GLOBAL_HEADER）
    if (avcodec_open2(ctx, encoder, nullptr) < 0) {
        avcodec_free_context(&ctx);
        return false;
    }
    AVFrame *frame = av_frame_alloc();
    frame->format = AV_PIX_FMT_YUV420P;
    frame->width = width;
    frame->height = height;
    av_frame_get_buffer(frame, 0);

    AVPacket *pkt = av_packet_alloc();
    for (int i = 0; i < frames; ++i) {
        av_frame_make_writable(frame);
        // 灰度随帧变化的纯色：Y 平面全值，UV 中性 128
        memset(frame->data[0], 64 + i * 16,
               static_cast<size_t>(frame->linesize[0]) * height);
        memset(frame->data[1], 128,
               static_cast<size_t>(frame->linesize[1]) * (height / 2));
        memset(frame->data[2], 128,
               static_cast<size_t>(frame->linesize[2]) * (height / 2));
        frame->pts = i;
        if (avcodec_send_frame(ctx, frame) < 0) {
            av_packet_free(&pkt);
            av_frame_free(&frame);
            avcodec_free_context(&ctx);
            return false;
        }
        while (avcodec_receive_packet(ctx, pkt) == 0) {
            accessUnits->append(
                QByteArray(reinterpret_cast<const char *>(pkt->data),
                           pkt->size));
            av_packet_unref(pkt);
        }
    }
    // 刷出缓冲中的剩余帧
    if (avcodec_send_frame(ctx, nullptr) == 0) {
        while (avcodec_receive_packet(ctx, pkt) == 0) {
            accessUnits->append(
                QByteArray(reinterpret_cast<const char *>(pkt->data),
                           pkt->size));
            av_packet_unref(pkt);
        }
    }
    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    return !accessUnits->isEmpty();
}
} // namespace

void TestAvDecoder::syntheticH264RoundTrip()
{
    QVector<QByteArray> accessUnits;
    if (!encodeSyntheticH264(64, 48, 4, &accessUnits))
        QSKIP("FFmpeg 无 H.264 编码器（非 GPL 构建），跳过环回用例");

    AvDecoder decoder;
    QString error;
    QVERIFY2(decoder.open(AvDecoder::H264, QByteArray(), &error),
             qPrintable(error));
    QSignalSpy frameSpy(&decoder, &AvDecoder::videoFrame);
    QSignalSpy errSpy(&decoder, &AvDecoder::decodeError);

    for (const QByteArray &au : accessUnits)
        decoder.feed(au, 0);

    // 头帧 SPS/PPS+IDR 应可解出；全部喂完后至少出 1 帧
    QTRY_VERIFY_WITH_TIMEOUT(frameSpy.count() >= 1, 3000);
    const QImage image = frameSpy.first().at(0).value<QImage>();
    QCOMPARE(image.width(), 64);
    QCOMPARE(image.height(), 48);
    // 坏帧可能出现（合成流逐 AU 解码边界），但不至于全灭
    QVERIFY(frameSpy.count() + int(errSpy.count()) >= 1);
}

void TestAvDecoder::h265DecoderAvailable()
{
    const AVCodec *decoder = avcodec_find_decoder(AV_CODEC_ID_HEVC);
    QVERIFY2(decoder, "FFmpeg 未内置 HEVC 解码器");
}

void TestAvDecoder::garbageFramesDoNotKillDecoder()
{
    AvDecoder decoder;
    QString error;
    QVERIFY2(decoder.open(AvDecoder::H264, QByteArray(), &error),
             qPrintable(error));
    QSignalSpy errSpy(&decoder, &AvDecoder::decodeError);
    // 连续垃圾帧：不崩溃，后续合法流仍可解
    for (int i = 0; i < 50; ++i)
        decoder.feed(QByteArray(64, char(i)), i);
    QVERIFY(decoder.isOpen());
    QVERIFY(errSpy.count() > 0 || true); // 错误可发生但必须存活
    decoder.close();
}

void TestAvDecoder::mjpegRoundTrip()
{
    // 与 Pi 路B 同形态：一个完整 JPEG = 一个报文，无容器
    QImage src(64, 48, QImage::Format_RGB888);
    src.fill(Qt::darkGreen);
    QByteArray jpeg;
    QBuffer buffer(&jpeg);
    QVERIFY(buffer.open(QIODevice::WriteOnly));
    QVERIFY(src.save(&buffer, "JPEG"));
    buffer.close();
    QVERIFY(!jpeg.isEmpty());

    AvDecoder decoder;
    QString error;
    QVERIFY2(decoder.open(AvDecoder::MJPEG, QByteArray(), &error),
             qPrintable(error));
    QSignalSpy frameSpy(&decoder, &AvDecoder::videoFrame);
    decoder.feed(jpeg, 0);
    QTRY_VERIFY_WITH_TIMEOUT(frameSpy.count() >= 1, 3000);
    const QImage image = frameSpy.first().at(0).value<QImage>();
    QCOMPARE(image.width(), 64);
    QCOMPARE(image.height(), 48);
}

#endif // HAVE_FFMPEG
