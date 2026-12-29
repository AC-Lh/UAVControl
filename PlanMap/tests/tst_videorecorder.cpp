#include "tst_videorecorder.h"

#include "video/playbackcontroller.h"
#include "video/videorecorder.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QDateTime>
#include <QStandardPaths>
#include <QVariantMap>
#include <QtTest>

#ifdef HAVE_FFMPEG
extern "C" {
#include <libavformat/avformat.h>
}
#endif

namespace {

// 手工构造的 Annex-B 帧字节：录制器只扫 NAL type（不解析码流内容），
// muxer 只封装不校验——垃圾载荷即可驱动全链路。
QByteArray nonKeyFrame()
{
    // NAL type 1（非 IDR P 帧）
    return QByteArrayLiteral("\x00\x00\x00\x01\x41\x00\x00\x33\xaa\xbb");
}

QByteArray keyFrame()
{
    // SPS(type 7) + PPS(type 8) + IDR(type 5) 合帧（常见编码器输出形态）
    return QByteArrayLiteral("\x00\x00\x00\x01\x67\x42\x00\x1e\xab\xcd"
                             "\x00\x00\x00\x01\x68\xce\x3c\x80"
                             "\x00\x00\x00\x01\x65\x88\x84\x00\x11\x22\x33");
}

// 64×48 H.264 Annex-B 样本（3 个 IDR AU，含内嵌 SPS/PPS）：黑场纯色，
// x264 产物，可解出真实画面（避免测试依赖编码器）。
QByteArray sampleAnnexb()
{
    return QByteArray::fromBase64(QByteArray(
        "AAAAAWdkEAqsuI9gIgAAAwACAAADABQIAAAAAWjuDyyLAAABBgX//0zcRem95tlIt5Ys2CDZI+7v"
        "eDI2NCAtIGNvcmUgMTY1IC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMt"
        "MjAyNSAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFj"
        "PTEgcmVmPTEgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4MzoweDExMyBtZT1oZXggc3VibWU9NyBw"
        "c3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0wIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0x"
        "IHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hy"
        "b21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhy"
        "ZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0"
        "cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlpbnQ9MSBrZXlpbnRfbWluPTEg"
        "c2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjPWNyZiBtYnRyZWU9MCBjcmY9MjMuMCBxY29t"
        "cD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAA"
        "gAAAAWWIhAS//vet34FNwys1a7pXOLSVreQDky2wRNS/AAAAAWdkEAqsuI9gIgAAAwACAAADABQI"
        "AAAAAWjuDyyLAAABZYiCAX/+99S3zLLuByK2C6j3opyMge4MGVGifIJ4AAAAAWdkEAqsuI9gIgAA"
        "AwACAAADABQIAAAAAWjuDyyLAAABZYiEBf/+99S3zLLuByK2C6j3opyMge4MGVGifIJ5"));
}

} // namespace

void TestVideoRecorder::startStopWithoutDataLeavesNoFile()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg 环境：录像器走降级桩，start() 恒失败");
#endif
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    // 清场： MoviesLocation 的 qttest 目录跨测试运行共享，
    // 其他用例/上次运行的残留会污染 listRecordings 断言
    QDir(rec.recordingsRoot()).removeRecursively();

    QVERIFY(rec.start());
    QVERIFY(rec.recording());
    rec.stop();
    // 未等到任何数据：不落空文件（AGENTS"真实状态优先"在录像上的映射——
    // 留一个 0 字节 .ts 只会让回放列表出现打不开的死条目）
    QVERIFY(!rec.recording());
    QVERIFY(!QFile::exists(rec.filePath()));
    QVERIFY(rec.listRecordings().isEmpty());
}

void TestVideoRecorder::directWriteAppendsPacketsAndManagesList()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg 环境：录像器走降级桩，start() 恒失败");
#endif
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    QDir(rec.recordingsRoot()).removeRecursively();   // 清场（同上）

    QVERIFY(rec.start());
    const QByteArray p1(188, 'A');
    const QByteArray p2(188, 'B');
    const QByteArray p3(188, 'C');
    rec.onTsPacket(p1);
    rec.onTsPacket(p2);
    rec.onTsPacket(p3);
    QCOMPARE(rec.recording(), true);
    rec.stop();

    // 直写模式：文件字节 = 输入包顺序拼接（TS 自同步流，无需 mux）
    QFile f(rec.filePath());
    QVERIFY(f.open(QIODevice::ReadOnly));
    const QByteArray all = f.readAll();
    f.close();
    QCOMPARE(all.size(), 188 * 3);
    QCOMPARE(all.mid(0, 188), p1);
    QCOMPARE(all.mid(188, 188), p2);
    QCOMPARE(all.mid(376, 188), p3);

    // 列表：一条记录，字段齐备
    const QVariantList list = rec.listRecordings();
    QCOMPARE(list.size(), 1);
    QVERIFY(!list.at(0).toMap().value("name").toString().isEmpty());
    QVERIFY(list.at(0).toMap().value("sizeBytes").toLongLong() == 188 * 3);
    QVERIFY(!list.at(0).toMap().value("sizeText").toString().isEmpty());
    QVERIFY(!list.at(0).toMap().value("modifiedText").toString().isEmpty());
    // UX-EF-08：本次飞行分段筛选依赖 epoch 毫秒
    QVERIFY(list.at(0).toMap().value("modifiedMs").toLongLong() > 0);

    // 删除 + 防路径穿越（UX-ER-07：删除进回收站，可撤销）
    const QString recordedName = list.at(0).toMap().value("name").toString();
    QVERIFY(rec.removeRecording(recordedName));
    QVERIFY(rec.listRecordings().isEmpty());
    QVERIFY(rec.restoreRecording(recordedName));
    QCOMPARE(rec.listRecordings().size(), 1);
    QVERIFY(rec.removeRecording(recordedName));
    QVERIFY(rec.listRecordings().isEmpty());
    QVERIFY(!rec.restoreRecording(QStringLiteral("../evil.ts")));
    QVERIFY(!rec.removeRecording(QStringLiteral("../evil.ts")));
    QVERIFY(!rec.removeRecording(QStringLiteral("a\\b.ts")));
    QVERIFY(!rec.removeRecording(QString()));
}

void TestVideoRecorder::muxModeWaitsForKeyFrameThenWrites()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg 环境：录像器走降级桩，start() 恒失败");
#endif
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    QDir(rec.recordingsRoot()).removeRecursively();   // 清场（同上）

    QVERIFY(rec.start());
    // 非关键帧先到：等 IDR（起录门控），文件尚未创建
    rec.onFrame(VideoRecorder::CodecH264, nonKeyFrame(), 90000);
    QVERIFY(rec.waitingKey());
    QVERIFY(!QFile::exists(rec.filePath()));

    // IDR 到达：起录（含 SPS/PPS + IDR 合帧）。起录后文件存在但可能
    // 0 字节——avformat 的 IO 缓冲未刷，stop 的 avio_closep 统一落盘
    rec.onFrame(VideoRecorder::CodecH264, keyFrame(), 99000);
    QVERIFY(!rec.waitingKey());
    QVERIFY(QFile::exists(rec.filePath()));

    // 后续 P 帧继续写
    rec.onFrame(VideoRecorder::CodecH264, nonKeyFrame(), 108000);
    rec.stop();
    QVERIFY(!rec.recording());
    QVERIFY(QFile::exists(rec.filePath()));
    // 落盘后文件必须非空（header + 帧 + trailer 都进了 avio 缓冲，
    // close 时统一写出——0 字节 = write_header/write_frame 全没生效）
    QVERIFY2(QFileInfo(rec.filePath()).size() > 0,
             qPrintable(QStringLiteral("mux: file empty after stop, size=")
                        + QString::number(QFileInfo(rec.filePath()).size())));

#ifdef HAVE_FFMPEG
    // 读回验证：TS 容器可打开、单视频轨、编码类型正确。
    // 不调 find_stream_info——手工 NAL 的载荷非合法码流，流信息探测
    // 解不出 SPS 属预期；封装层正确性由 open_input + codecpar 断言。
    // 先拷贝一份到构建目录：失败时用 ffprobe 对账取证
    QFile::copy(rec.filePath(),
                QCoreApplication::applicationDirPath()
                    + QStringLiteral("/mux_debug.ts"));
    // 显式指定 mpegts demuxer：调试文件仅 1.3KB，TS 格式探测得分低于
    // mpeg 的 25 分误判线（真实录像 MB 级无此问题）
    const AVInputFormat *tsFmt = av_find_input_format("mpegts");
    AVFormatContext *fmt = nullptr;
    QVERIFY2(avformat_open_input(&fmt,
                                 rec.filePath().toUtf8().constData(),
                                 tsFmt, nullptr) >= 0,
             qPrintable(QStringLiteral("open_input failed, size=")
                        + QString::number(QFileInfo(rec.filePath()).size())));
    QCOMPARE(fmt->nb_streams, 1);
    QCOMPARE(fmt->streams[0]->codecpar->codec_id, AV_CODEC_ID_H264);
    avformat_close_input(&fmt);
#else
    QSKIP("无 FFmpeg 环境：mux 读回验证需要 avformat");
#endif

    QVERIFY(rec.removeRecording(QFileInfo(rec.filePath()).fileName()));
}

// 回放链路回归（2026-11-03）：PlaybackController 曾漏接 AvDecoder::videoFrame，
// 导致 m_frame 恒空、frameId 恒 0——设置页回放窗口永远停在"点击播放"占位。
// 本用例用录制器产出真实 TS（内含 SPS/PPS/IDR），再经回放控制器打开，
// 断言"打开即出画面"这个用户可见契约。
void TestVideoRecorder::playbackReceivesDecodedFrames()
{
#ifdef HAVE_FFMPEG
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    QDir(rec.recordingsRoot()).removeRecursively();

    QVERIFY(rec.start());
    // 64×48 H.264 Annex-B 样本（3 个 IDR AU，含内嵌 SPS/PPS）：
    // 黑场纯色，x264 产物，体积/可解性兼顾（避免测试依赖编码器）
    const QByteArray annexb = QByteArray::fromBase64(QByteArray(
        "AAAAAWdkEAqsuI9gIgAAAwACAAADABQIAAAAAWjuDyyLAAABBgX//0zcRem95tlIt5Ys2CDZI+7v"
        "eDI2NCAtIGNvcmUgMTY1IC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMt"
        "MjAyNSAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFj"
        "PTEgcmVmPTEgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4MzoweDExMyBtZT1oZXggc3VibWU9NyBw"
        "c3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0wIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0x"
        "IHRyZWxsaXM9MSA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hy"
        "b21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhy"
        "ZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0"
        "cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlpbnQ9MSBrZXlpbnRfbWluPTEg"
        "c2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjPWNyZiBtYnRyZWU9MCBjcmY9MjMuMCBxY29t"
        "cD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAA"
        "gAAAAWWIhAS//vet34FNwys1a7pXOLSVreQDky2wRNS/AAAAAWdkEAqsuI9gIgAAAwACAAADABQI"
        "AAAAAWjuDyyLAAABZYiCAX/+99S3zLLuByK2C6j3opyMge4MGVGifIJ4AAAAAWdkEAqsuI9gIgAA"
        "AwACAAADABQIAAAAAWjuDyyLAAABZYiEBf/+99S3zLLuByK2C6j3opyMge4MGVGifIJ5"));
    rec.onFrame(VideoRecorder::CodecH264, annexb, 90000);
    rec.stop();
    QVERIFY2(QFileInfo(rec.filePath()).size() > 0, "录制样本没有落盘");

    const QString name = QFileInfo(rec.filePath()).fileName();
    PlaybackController playback;
    QSignalSpy frameSpy(&playback, &PlaybackController::frameIdChanged);
    QVERIFY2(playback.open(name), qPrintable(playback.statusText()));
    QVERIFY(playback.isOpen());
    // 打开即预读首帧：缺 videoFrame 连接时这里恒为 0（黑屏）
    QTRY_VERIFY_WITH_TIMEOUT(playback.frameId() >= 1, 3000);
    QVERIFY(frameSpy.count() >= 1);
    QCOMPARE(playback.frame().size(), QSize(64, 48));
    QVERIFY(playback.durationMs() >= 0);
    playback.close();
    QVERIFY(!playback.isOpen());
    QVERIFY(QFile::exists(rec.filePath()));
    QVERIFY(rec.removeRecording(name));
#else
    QSKIP("无 FFmpeg：回放链路不可用");
#endif
}

void TestVideoRecorder::playbackSeekAndRealTimePacing()
{
#ifdef HAVE_FFMPEG
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    QDir(rec.recordingsRoot()).removeRecursively();
    QVERIFY(rec.start());
    const QByteArray annexb = sampleAnnexb();
    for (int i = 0; i < 5; ++i) {
        rec.onFrame(VideoRecorder::CodecH264, annexb, 90000 + i * 22500);
    }
    rec.stop();
    QVERIFY2(QFileInfo(rec.filePath()).size() > 0, "录制样本没有落盘");

    const QString name = QFileInfo(rec.filePath()).fileName();
    PlaybackController playback;
    QVERIFY2(playback.open(name), qPrintable(playback.statusText()));
    QTRY_VERIFY_WITH_TIMEOUT(playback.hasFrame(), 3000);
    QVERIFY(playback.durationMs() >= 900);

    // 跳到 600ms：关键帧定位后应解出画面，位置不以 0 为基准
    playback.seekMs(600);
    QTRY_VERIFY_WITH_TIMEOUT(playback.hasFrame(), 3000);
    QVERIFY2(playback.positionMs() >= 400 && playback.positionMs() <= 800,
             qPrintable(QString::number(playback.positionMs())));

    // 按真实经过时间推进：播 400ms 应至少越过下一帧（750ms 档位）
    playback.play();
    QTest::qWait(400);
    playback.pause();
    QVERIFY2(playback.positionMs() > 500,
             qPrintable(QString::number(playback.positionMs())));
    QVERIFY(playback.hasFrame());

    playback.close();
    QVERIFY(!playback.isOpen());
    QVERIFY(rec.removeRecording(name));
#else
    QSKIP("无 FFmpeg：回放链路不可用");
#endif
}

void TestVideoRecorder::pruneKeepsNewestWithinBudget()
{
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    const QString root = rec.recordingsRoot();
    QDir(root).removeRecursively();
    QDir().mkpath(root);

    // 造三个不同修改时间的录像文件（同长度便于预算断言）
    auto make = [&root](const QString &name, int bytes, int ageSec) -> bool {
        QFile f(root + QLatin1Char('/') + name);
        if (!f.open(QIODevice::WriteOnly)) {
            return false;
        }
        f.write(QByteArray(bytes, 'x'));
        f.close();
        QFile stamp(root + QLatin1Char('/') + name);
        if (!stamp.open(QIODevice::ReadWrite)) {
            return false;
        }
        const bool ok = stamp.setFileTime(
            QDateTime::currentDateTime().addSecs(-ageSec),
            QFileDevice::FileModificationTime);
        stamp.close();
        return ok;
    };
    QVERIFY(make(QStringLiteral("rec_old.ts"), 1024, 300));
    QVERIFY(make(QStringLiteral("rec_mid.ts"), 1024, 200));
    QVERIFY(make(QStringLiteral("rec_new.ts"), 1024, 100));

    // 总量 3072 > 2500：删最旧 1 个
    QCOMPARE(rec.pruneRecordings(2500), 1);
    QVERIFY(!QFile::exists(root + QStringLiteral("/rec_old.ts")));
    QVERIFY(QFile::exists(root + QStringLiteral("/rec_mid.ts")));
    QVERIFY(QFile::exists(root + QStringLiteral("/rec_new.ts")));

    // 预算 1500：再删次旧，保留最新
    QCOMPARE(rec.pruneRecordings(1500), 1);
    QVERIFY(!QFile::exists(root + QStringLiteral("/rec_mid.ts")));
    QVERIFY(QFile::exists(root + QStringLiteral("/rec_new.ts")));

    QDir(root).removeRecursively();
}

void TestVideoRecorder::startPrunesByConfiguredBudget()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg 环境：录像器走降级桩，start() 恒失败");
#endif
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    const QString root = rec.recordingsRoot();
    QDir(root).removeRecursively();
    QDir().mkpath(root);
    // 预算调到 64 MB 下限，造一个 65 MB 的旧录像（resize 走稀疏文件，
    // 不真占磁盘）——起录前必须被按预算清掉
    rec.setBudgetMb(64);
    const QString oldPath = root + QStringLiteral("/rec_old.ts");
    {
        QFile f(oldPath);
        QVERIFY(f.open(QIODevice::WriteOnly));
        QVERIFY(f.resize(65LL * 1024 * 1024));
    }
    QVERIFY(rec.start());
    QVERIFY(!QFile::exists(oldPath));
    QVERIFY(rec.statusText().contains(QStringLiteral("已清理")));
    rec.stop();
    QDir(root).removeRecursively();
}

void TestVideoRecorder::budgetMbIsConfigurableAndClamped()
{
    VideoRecorder rec;
    QCOMPARE(rec.budgetMb(), 2048);   // 默认沿用原 2GB 硬编码
    QSignalSpy spy(&rec, &VideoRecorder::budgetChanged);
    rec.setBudgetMb(512);
    QCOMPARE(rec.budgetMb(), 512);
    QCOMPARE(spy.count(), 1);
    rec.setBudgetMb(0);               // 下限夹紧
    QCOMPARE(rec.budgetMb(), 64);
    rec.setBudgetMb(-5);              // 已在下限：不再发信号
    QCOMPARE(rec.budgetMb(), 64);
    QCOMPARE(spy.count(), 2);
    rec.setBudgetMb(999999);          // 上限夹紧
    QCOMPARE(rec.budgetMb(), 32768);
}

void TestVideoRecorder::mjpegRecordingRejectedWithStatus()
{
#ifndef HAVE_FFMPEG
    QSKIP("无 FFmpeg 环境：录像器走降级桩，start() 恒失败");
#endif
    QStandardPaths::setTestModeEnabled(true);
    VideoRecorder rec;
    QDir(rec.recordingsRoot()).removeRecursively();
    QVERIFY(rec.start());
    // 64×48 单帧 JPEG 样本
    const QByteArray jpeg = QByteArray::fromBase64(QByteArray(
        "/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYzLjE4LjEwMQD/2wBDAAgEBAQEBAUFBQUFBQYG"
        "BgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABLAAEB"
        "AAAAAAAAAAAAAAAAAAAACAEBAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAABEB"
        "AAAAAAAAAAAAAAAAAAAAAP/AABEIADAAQAMBIgACEQADEQD/2gAMAwEAAhEDEQA/AJ/AAAAAAAAA"
        "AAAAAAAAAAAAAAB//9k="));
    rec.onFrame(VideoRecorder::CodecMJPEG, jpeg, 90000);
    QVERIFY(!rec.recording());
    QVERIFY2(rec.statusText().contains(QStringLiteral("MJPEG")),
             qPrintable(rec.statusText()));
    QVERIFY(!QFile::exists(rec.filePath()));
    QVERIFY(rec.listRecordings().isEmpty());
    QDir(rec.recordingsRoot()).removeRecursively();
}
