#include "videocontroller.h"

#include "../core/startupconfig.h"
#include "avdecoder.h"
#include "clocksync.h"
#include "rtpsession.h"
#include "srtreceiver.h"
#include "videorecorder.h"

#include <QDebug>
#include <QDateTime>
#include <QHostAddress>
#include <QNetworkInterface>
#include <QUrlQuery>

#ifdef HAVE_FFMPEG
#include <libavcodec/avcodec.h>
#endif

// 码流枚举漂移守卫（S-30）：Depacketizer / AvDecoder / Recorder 三处枚举
// 目前同构，转换点按名字桥接；编号一旦漂移，任何残留的 int 转换都会静默
// 走错分支——这里让漂移在编译期就失败
static_assert(int(RtpDepacketizer::H264) == int(AvDecoder::H264)
              && int(RtpDepacketizer::H265) == int(AvDecoder::H265)
              && int(RtpDepacketizer::AAC) == int(AvDecoder::AAC),
              "video codec enums drifted: update conversion sites");
static_assert(int(VideoRecorder::CodecH264) == int(RtpDepacketizer::H264)
              && int(VideoRecorder::CodecH265) == int(RtpDepacketizer::H265),
              "recorder codec enum drifted: update onFrame call");

// 重连退避与无帧看门狗阈值见 StartupConfig（PLANMAP_RECONNECT_* /
// PLANMAP_NOFRAME_TIMEOUT_MS，默认值 2000 / 30000 / 5000 不变）。

// 无画面超时阈值秒数：StartupConfig 允许 500~999ms，整数除法会截断成
// "0 秒"（误导为未设置超时）。整秒保持整数，亚秒显示一位小数（不带单位，
// 单位由调用处模板统一给出）。
static QString noFrameTimeoutSeconds(int ms)
{
    if (ms % 1000 == 0)
        return QString::number(ms / 1000);
    return QString::number(ms / 1000.0, 'f', 1);
}

QString VideoController::failureHint() const
{
    // CQ-5：分类来自源头枚举，不再解析中文错误文本。
    switch (m_failureCode) {
    case VideoFailure::Url:
        return QStringLiteral(
            "地址需以 rtsp://、srt:// 或 udp:// 开头；组播需带 localaddr=<本机 IP>");
    case VideoFailure::Network:
        return QStringLiteral(
            "检查设备 IP、端口与网络连通性：先 ping 树莓派，并确认推流端口已监听");
    case VideoFailure::Auth:
        return QStringLiteral(
            "检查 RTSP 账号密码/服务端鉴权；可先用 VLC 打开同一地址验证");
    case VideoFailure::Decoder:
        return QStringLiteral(
            "当前包缺少 third_party/ffmpeg，重装完整发布包后再试");
    case VideoFailure::NoVideo:
        return QStringLiteral(
            "该地址没有视频轨：确认推流服务输出的是视频流，而不是纯音频/空流");
    case VideoFailure::Timeout:
        return QStringLiteral(
            "已建立连接但没有画面：确认推流端在发流，或换 A/B 预设试一次");
    case VideoFailure::Media:
    case VideoFailure::Protocol:
        return QStringLiteral(
            "推流服务结束了媒体流或探测失败：重启推流服务后重试");
    case VideoFailure::None:
        return QString();
    default:
        return QStringLiteral(
            "查看消息中心/日志，或打开设置核对地址与传输模式");
    }
}

VideoController::VideoController(QObject *parent)
    : QObject(parent)
{
    // SrtReceiver::failed 跨线程（queued）需要 metatype 已注册
    registerVideoFailureMetaType();
    m_rtsp = new RtspClient(this);
    m_rtp = new RtpSession(this);
    m_videoDepack = new RtpDepacketizer(this);
    m_videoDepack->setCodec(RtpDepacketizer::H264);
    m_audioDepack = new RtpDepacketizer(this);
    m_audioDepack->setCodec(RtpDepacketizer::AAC);
    m_videoDecoder = new AvDecoder(this);
    m_audioDecoder = new AvDecoder(this);
    m_clock = new ClockSync(this);
    connect(m_clock, &ClockSync::changed, this,
            [this]() { emit statsChanged(); });
    m_recorder = new VideoRecorder(this);
    m_recordClock.start();

    // SRT 拉流通道：srt:// URL 时替代 RTSP/RTP 整条链，
    // TS 包（Annex-B）直接喂 AvDecoder
    m_srt = new SrtReceiver(this);
    connect(m_srt, &SrtReceiver::frameReady, this,
            [this](QByteArray frame, qint64 pts, qint64 stampNs) {
        // 精确延迟：帧内嵌 Pi 采集时刻（monotonic ns），本机用同步后的
        // 偏移换算到本地时间轴；无时间戳（H.264 路A）时保持 -1。
        if (stampNs > 0 && m_clock && m_clock->valid()) {
            const qint64 localNs = ClockSync::monotonicNs();
            const double ms = double(localNs - stampNs + m_clock->offsetNs())
                              / 1e6;
            m_latencyMs = ms >= 0.0 ? ms : -1.0;
        } else if (stampNs > 0) {
            m_latencyMs = -1.0;
        }
        // 录像（2026-12-16 修复）：SrtReceiver 解复用后交出的是完整
        // Annex-B 帧/MJPEG 帧，不是 TS 包。H.264/H.265 必须走 onFrame 重新
        // 封装成合法 MPEG-TS（原先误调 onTsPacket 直写，产出其实是裸流，
        // SessionPlayer 按 mpegts 解析必然无视频轨）。时间戳用本机单调钟
        // 换算到 90kHz 刻度（相对首关键帧归零由录制器负责）。
        if (m_recorder->recording()) {
            const bool h264 = m_srtCodecName.compare(
                QLatin1String("h264"), Qt::CaseInsensitive) == 0;
            const bool hevc = m_srtCodecName.compare(
                QLatin1String("hevc"), Qt::CaseInsensitive) == 0
                || m_srtCodecName.compare(
                    QLatin1String("h265"), Qt::CaseInsensitive) == 0;
            const bool mjpeg = m_srtCodecName.compare(
                QLatin1String("mjpeg"), Qt::CaseInsensitive) == 0;
            if (h264 || hevc || mjpeg) {
                const qint64 ticks90k = m_recordClock.nsecsElapsed() * 9 / 100000;
                const VideoRecorder::StreamCodec recCodec =
                    h264 ? VideoRecorder::CodecH264
                    : hevc ? VideoRecorder::CodecH265
                           : VideoRecorder::CodecMJPEG;
                m_recorder->onFrame(recCodec, frame, ticks90k);
            } else {
                // 未知编码无法封装成合法 MPEG-TS：拒绝录像并明确告知，
                // 不能再把裸帧直接写进 .ts（回放必然无视频轨）
                m_recorder->fail(QStringLiteral("录像不支持当前视频编码：%1")
                                     .arg(m_srtCodecName.isEmpty()
                                              ? QStringLiteral("未知")
                                              : m_srtCodecName));
            }
        }
        if (m_videoDecoder->isOpen())
            m_videoDecoder->feed(frame, quint32(pts));
    });
    connect(m_srt, &SrtReceiver::failed, this,
            [this](VideoFailure code, const QString &message) {
        if (m_userStopped)
            return; // 用户已主动停止：忽略 SRT 线程收口时迟到的失败信号
        finishFailure(code, message);
    });
    // 解码器随流编码切换：Pi 路A/SRT 是 H.264，路B 是裸 MJPEG。
    // codecDetected 先于首个 frameReady 入队，喂帧前完成切换。
    connect(m_srt, &SrtReceiver::codecDetected, this,
            [this](const QString &codec) {
        m_srtCodecName = codec.trimmed();
        if (!decoderAvailable() || !m_srtMode)
            return;
        const AvDecoder::Codec want =
            codec.compare(QStringLiteral("mjpeg"), Qt::CaseInsensitive) == 0
                ? AvDecoder::MJPEG : AvDecoder::H264;
        if (m_videoDecoder->isOpen() && m_videoDecoder->codec() == want)
            return;
        QString error;
        if (!m_videoDecoder->open(want, QByteArray(), &error)) {
            finishFailure(VideoFailure::Decoder, error);
            return;
        }
        emit logMessage(QStringLiteral("[CTRL] 流编码 %1，解码器已切换")
                            .arg(codec));
    });
    connect(m_srt, &SrtReceiver::bytesReceived, this,
            [this](qint64 bytes) {
        if (m_userStopped || !m_srtMode)
            return; // stop/失败收口后的迟到信号：不污染新会话的码率窗
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        m_srtRateTotal += bytes;
        m_srtRateTimesMs.append(now);
        m_srtRateBytes.append(int(bytes));
        // 喂包路径顺手修剪 1s 窗：bitrateKbps 无人调用也不会无界增长
        const qint64 cutoff = now - 1000;
        while (!m_srtRateTimesMs.isEmpty() && m_srtRateTimesMs.first() < cutoff) {
            m_srtRateTotal -= m_srtRateBytes.first();
            m_srtRateTimesMs.removeFirst();
            m_srtRateBytes.removeFirst();
        }
    });

    m_statsTimer.setInterval(1000);
    connect(&m_statsTimer, &QTimer::timeout, this, [this]() {
        // 清理解码帧率窗（1s 滑动）
        const qint64 cutoff = QDateTime::currentMSecsSinceEpoch() - 1000;
        while (!m_frameTimesMs.isEmpty() && m_frameTimesMs.first() < cutoff)
            m_frameTimesMs.removeFirst();
        emit statsChanged();
    });

    m_reconnectTimer.setSingleShot(true);
    connect(&m_reconnectTimer, &QTimer::timeout,
            this, &VideoController::attemptReconnect);

    // 无帧看门狗（S-29）：画面冻结/推流停发时状态不能一直停在"已连接"。
    // 首帧到达前用 start 时刻做宽限起点，首帧后改用最近解码时间。
    m_frameWatchdog.setInterval(1000);
    const int noFrameTimeoutMs = StartupConfig::noFrameTimeoutMs();
    connect(&m_frameWatchdog, &QTimer::timeout, this, [this, noFrameTimeoutMs]() {
        if (m_userStopped || m_reconnectTimer.isActive())
            return;
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        const qint64 base = m_lastFrameMs > 0 ? m_lastFrameMs : m_watchdogStartMs;
        if (base <= 0 || now - base < noFrameTimeoutMs)
            return;
        finishFailure(VideoFailure::Timeout,
            m_lastFrameMs > 0
            ? QStringLiteral("图传中断：%1 秒无新画面")
                  .arg(noFrameTimeoutSeconds(noFrameTimeoutMs))
            : QStringLiteral("图传无画面：%1 秒未解码出帧")
                  .arg(noFrameTimeoutSeconds(noFrameTimeoutMs)));
    });

    // ---- RTSP 信令事件 ----
    connect(m_rtsp, &RtspClient::logMessage, this, [this](const QString &line) {
        emit logMessage(line);
    });
    connect(m_rtsp, &RtspClient::sdpReady, this,
            [this](const QVector<RtspMediaTrack> &tracks, const QString &) {
        m_sdpApplied = false;
        m_hasVideoTrack = false;
        m_videoPt = -1;
        m_audioPt = -1;
        bool videoSetup = false;
        for (const RtspMediaTrack &track : tracks) {
            if ((track.codec == QStringLiteral("H264")
                    || track.codec == QStringLiteral("H265")
                    || track.codec == QStringLiteral("HEVC"))
                    && !videoSetup) {
                m_videoPt = track.payloadType;
                m_clockRate = track.clockRate > 0 ? track.clockRate : 90000;
                m_rtp->setClockRate(m_clockRate);
                m_videoDepack->setCodec(track.codec == QStringLiteral("H265")
                                            || track.codec == QStringLiteral("HEVC")
                                        ? RtpDepacketizer::H265
                                        : RtpDepacketizer::H264);
                m_videoCodec = m_videoDepack->codecEnum();
                m_videoDepack->setFmtp(track.fmtp);
                m_videoDepack->reset();
                videoSetup = true;
                m_hasVideoTrack = true;
                emit logMessage(QStringLiteral("[CTRL] 视频轨 PT=%1 %2")
                                    .arg(track.payloadType).arg(track.codec));
            } else if (track.codec == QStringLiteral("MPEG4-GENERIC")
                       && m_audioPt < 0) {
                m_audioPt = track.payloadType;
                m_audioDepack->setFmtp(track.fmtp);
                m_audioDepack->reset();
                emit logMessage(QStringLiteral("[CTRL] 音频轨 PT=%1 AAC")
                                    .arg(track.payloadType));
            }
        }
        m_sdpApplied = true;
    });
    connect(m_rtsp, &RtspClient::setupOk, this,
            [this](const RtspMediaTrack &track, bool interleaved,
                   int interleaveChannel, int, int) {
        if (track.payloadType == m_videoPt) {
            m_videoInterleaveChannel = interleaved ? interleaveChannel : -1;
            emit logMessage(QStringLiteral("[CTRL] 视频 SETUP 完成（%1）")
                                .arg(interleaved
                                         ? QStringLiteral("interleaved ch%1")
                                               .arg(interleaveChannel)
                                         : QStringLiteral("udp")));
        }
    });
    connect(m_rtsp, &RtspClient::playOk, this, [this]() {
        m_reconnectAttempt = 0; // 连接成功，退避清零
        if (m_hasVideoTrack && !m_videoDecoder->isOpen()) {
            if (!decoderAvailable()) {
                // 无 FFmpeg：不致命——保持连接让协议栈/统计照常工作，
                // 仅无画面（不触发重连循环，否则每 2s 重试一次永远失败）
                m_statusText = QStringLiteral("已连接（解码库未启用，无画面）");
                m_failureCode = VideoFailure::Decoder;
                emit stateChanged();
                emit logMessage(QStringLiteral(
                    "[CTRL] PLAY 确认，但 HAVE_FFMPEG 未定义——无画面"));
                return;
            }
            // H26x 的 SDP 带外参数集由 depacketizer 首帧前置（Annex-B 内嵌），
            // 解码器 extradata 可空
            QString error;
            const AvDecoder::Codec codec =
                m_videoCodec == RtpDepacketizer::H265 ? AvDecoder::H265
                                                      : AvDecoder::H264;
            if (!m_videoDecoder->open(codec, QByteArray(), &error)) {
                finishFailure(VideoFailure::Decoder, error);
                return;
            }
        }
        if (m_hasVideoTrack) {
            m_statusText = QStringLiteral("等待画面…");
        } else {
            // 无视频轨（纯音频源）：对图传场景直接判失败
            finishFailure(VideoFailure::NoVideo,
                          QStringLiteral("该 RTSP 源不含视频轨"));
            return;
        }
        if (!m_streaming)
            setStreaming(true);
        emit stateChanged();
        emit logMessage(QStringLiteral("[CTRL] PLAY 确认，等待媒体流"));
    });
    connect(m_rtsp, &RtspClient::failed, this,
            [this](VideoFailure code, const QString &message) {
        finishFailure(code, message);
    });

    // ---- 传输数据入口（TCP interleaved / UDP 同一入口）----
    // RTP 与 RTCP 混流（TCP 通道帧 / UDP 复用）由 session 内部判别分流；
    // 通道与 track 的对应关系不区分（多 track 场景 PT 才是权威分派键）。
    connect(m_rtsp, &RtspClient::interleavedData, this,
            [this](int, const QByteArray &data) {
        m_rtp->feedPacket(data);
    });
    connect(m_rtsp, &RtspClient::udpPayload, this,
            [this](int, const QByteArray &data) {
        m_rtp->feedPacket(data);
    });

    // ---- RTP → 组帧 ----
    connect(m_rtp, &RtpSession::payloadReceived, this,
            [this](int payloadType, quint32, quint16, quint32 timestamp,
                   bool marker, QByteArray payload) {
        if (payloadType == m_videoPt)
            m_videoDepack->feed(payload, marker, timestamp);
        else if (payloadType == m_audioPt)
            m_audioDepack->feed(payload, marker, timestamp);
    });
    connect(m_rtp, &RtpSession::rtcpReceived, this,
            [this](int packetType, QByteArray) {
        if (packetType == 203) // BYE：服务器主动结束
            finishFailure(VideoFailure::Media,
                          QStringLiteral("服务器发送 BYE（媒体流结束）"));
    });

    // ---- 组帧 → 解码 ----
    connect(m_videoDepack, &RtpDepacketizer::frameReady, this,
            [this](QByteArray frame, quint32 timestamp) {
        // 录像（2026-10-27）：RTP 链路是 Annex-B，mux 模式（等 IDR 起录）
        if (m_recorder->recording()) {
            m_recorder->onFrame(
                m_videoCodec == RtpDepacketizer::H265
                    ? VideoRecorder::CodecH265 : VideoRecorder::CodecH264,
                frame, timestamp);
        }
        m_videoDecoder->feed(frame, timestamp);
    });
    connect(m_videoDepack, &RtpDepacketizer::malformed, this,
            [](const QString &reason) {
        qWarning() << "[RTP]" << reason;
    });
    connect(m_audioDepack, &RtpDepacketizer::frameReady, this,
            [this](QByteArray frame, quint32 timestamp) {
        m_audioDecoder->feed(frame, timestamp);
    });

    // ---- 解码输出 ----
    connect(m_videoDecoder, &AvDecoder::videoFrame, this,
            [this](const QImage &image, quint32) {
        m_frameMutex.lock();
        m_frame = image;
        m_frameMutex.unlock();
        ++m_frameId;
        ++m_frameCount;
        m_frameTimesMs.append(QDateTime::currentMSecsSinceEpoch());
        m_lastFrameMs = QDateTime::currentMSecsSinceEpoch();
        m_failureCode = VideoFailure::None;
        if (m_statusText != QStringLiteral("已连接")) {
            m_statusText = QStringLiteral("已连接");
            emit stateChanged();
        }
        if (!m_streaming)
            setStreaming(true);
        emit frameIdChanged();
        emit videoFrameDecoded(image);
    });
    connect(m_videoDecoder, &AvDecoder::decodeError, this,
            [](const QString &message) {
        qWarning() << "[DEC]" << message;
    });
    connect(m_audioDecoder, &AvDecoder::audioPcm, this,
            &VideoController::audioPcmDecoded);
}

VideoController::~VideoController()
{
    m_userStopped = true; // 析构不触发重连
    m_rtsp->abortConnection();
    m_recorder->stop();   // 录像随流收口（stop 幂等）
}

QObject *VideoController::recorder() const
{
    return m_recorder;
}

void VideoController::setSourceUrl(const QString &url)
{
    if (m_sourceUrl == url)
        return;
    m_sourceUrl = url;
    emit sourceUrlChanged();
}

QString VideoController::transportText() const
{
    return m_transport == RtspClient::TcpInterleaved
        ? QStringLiteral("tcp") : QStringLiteral("udp");
}

void VideoController::setTransportText(const QString &text)
{
    const RtspClient::Transport next =
        text.compare(QStringLiteral("udp"), Qt::CaseInsensitive) == 0
            ? RtspClient::UdpUnicast : RtspClient::TcpInterleaved;
    if (next == m_transport)
        return;
    m_transport = next;
    emit transportChanged();
}

int VideoController::bitrateKbps() const
{
    // 只读：窗口修剪已下沉到喂包路径（bytesReceived）与 1s 统计定时器，
    // getter 不得带副作用（QML 绑定重算会改数据，2026-12-02 审查 S-29）
    if (m_srtMode) {
        return int(m_srtRateTotal * 8 / 1000);
    }
    return m_rtp->bitrateKbps();
}

double VideoController::packetLossPercent() const
{
    return m_rtp->packetLossPercent();
}

quint64 VideoController::packetsReceived() const
{
    return m_rtp->packetsReceived();
}

quint64 VideoController::packetsLost() const
{
    return m_rtp->packetsLost();
}

double VideoController::jitterMs() const
{
    return m_rtp->jitterMs();
}

QImage VideoController::frame() const
{
    // 读侧在 QML 渲染线程（requestImage），写侧主线程（解码输出）——
    // 帧指针交接加锁（M7）；QImage 浅拷贝在锁内完成，像素缓冲 COW 共享
    QMutexLocker locker(&m_frameMutex);
    return m_frame;
}

int VideoController::decodeFps() const
{
    return m_frameTimesMs.size();
}

bool VideoController::decoderAvailable() const
{
#ifdef HAVE_FFMPEG
    return true;
#else
    return false;
#endif
}

bool VideoController::rtpActive() const
{
    return m_rtp->hasStream();
}

void VideoController::setClockHost(const QString &host)
{
    const QString trimmed = host.trimmed();
    if (trimmed == m_clockHost)
        return;
    m_clockHost = trimmed;
    emit clockHostChanged();
    if (m_srtMode && m_streaming) {
        m_latencyMs = -1.0;
        if (!m_clockHost.isEmpty()) {
            m_clock->setTarget(m_clockHost);
            m_clock->start();
        } else {
            m_clock->stop();
        }
        emit statsChanged();
    }
}

QString VideoController::selectLocalForDevice(const QString &deviceHost)
{
    const QHostAddress device(deviceHost.trimmed());
    if (device.isNull() || device.protocol() != QAbstractSocket::IPv4Protocol)
        return QString();
    const auto interfaces = QNetworkInterface::allInterfaces();
    for (const QNetworkInterface &iface : interfaces) {
        if (!(iface.flags() & QNetworkInterface::IsUp)
                || !(iface.flags() & QNetworkInterface::IsRunning)
                || (iface.flags() & QNetworkInterface::IsLoopBack))
            continue;
        const auto entries = iface.addressEntries();
        for (const QNetworkAddressEntry &entry : entries) {
            const QHostAddress local = entry.ip();
            if (local.protocol() != QAbstractSocket::IPv4Protocol)
                continue;
            if (local.isInSubnet(device, entry.prefixLength()))
                return local.toString();
        }
    }
    return QString();
}

QUrl VideoController::normalizeMulticastUrl(const QUrl &url) const
{
    const QString group = url.host();
    if (group.isEmpty())
        return url; // udp://@:5000 监听全部网卡，不补 localaddr
    const QHostAddress groupAddr(group);
    if (groupAddr.isNull() || !groupAddr.isMulticast())
        return url; // 单播 UDP 不需要组播接口绑定

    QUrlQuery query(url);
    if (query.hasQueryItem(QStringLiteral("localaddr")))
        return url; // 用户显式指定优先，不覆盖

    // 用设备地址（clockHost 与视频设备同源）匹配本机同网段网卡；
    // 例如 deviceHost=192.168.1.20、本机 192.168.1.102/24。
    const QString best = selectLocalForDevice(m_clockHost);
    if (best.isEmpty())
        return url; // 匹配不到时交给操作系统，保持原有行为

    query.addQueryItem(QStringLiteral("localaddr"), best);
    QUrl out(url);
    out.setQuery(query);
    qInfo() << "[CTRL] 组播接收自动绑定网卡" << best << "设备" << m_clockHost;
    return out;
}

void VideoController::start(const QUrl &url)
{
    stop();
    m_userStopped = false;

    QUrl target = url.isValid() && !url.isEmpty() ? url : QUrl(m_sourceUrl);
    const bool isSrt = target.scheme().compare(QStringLiteral("srt"),
                                                Qt::CaseInsensitive) == 0;
    // udp:// 走同一条 FFmpeg 直收通道（MPEG-TS），host 允许为空（@ 表示监听任意地址）
    const bool isUdp = target.scheme().compare(QStringLiteral("udp"),
                                                Qt::CaseInsensitive) == 0;
    if (isUdp)
        target = normalizeMulticastUrl(target);
    if (!target.isValid() || (!isUdp && target.host().isEmpty())
            || (!isSrt && !isUdp
                && target.scheme().compare(QStringLiteral("rtsp"),
                                            Qt::CaseInsensitive) != 0)) {
        m_statusText = QStringLiteral("地址无效（需要 rtsp:// / srt:// / udp://...）");
        m_failureCode = VideoFailure::Url;
        emit stateChanged();
        return;
    }
    if (!decoderAvailable()) {
        m_statusText = QStringLiteral("解码库未启用（缺 third_party/ffmpeg）");
        m_failureCode = VideoFailure::Decoder;
        emit stateChanged();
        emit logMessage(QStringLiteral(
            "[CTRL] HAVE_FFMPEG 未定义：协议栈可测，画面不可出"));
        // 继续连接（协议栈/指标仍工作），解码端 feed 是空操作
    }
    setSourceUrl(target.toString());
    m_url = target;
    m_srtMode = isSrt || isUdp;
    m_latencyMs = -1.0;
    if (m_srtMode && !m_clockHost.isEmpty()) {
        m_clock->setTarget(m_clockHost);
        m_clock->start();
    } else {
        m_clock->stop();
    }
    m_statusText = QStringLiteral("连接中…");
    armWatchdog();
    emit stateChanged();

    if (isSrt || isUdp) {
        startDirect(target, isSrt);
        return;
    }
    startRtsp(target);
}

void VideoController::armWatchdog()
{
    // 看门狗重新计时：首帧前的宽限从本次 start 起算（S-29）
    m_lastFrameMs = 0;
    m_watchdogStartMs = QDateTime::currentMSecsSinceEpoch();
    m_frameWatchdog.start();
}

void VideoController::startDirect(const QUrl &target, bool isSrt)
{
    // SRT / UDP 直收模式：FFmpeg 拉流直喂解码器（无 RTSP 信令）。udp:// 是
    // 裸 UDP 直收（PlanMap 填 udp://@:端口 / 组播地址）。编码不再假定
    // H.264：SrtReceiver 探测到真实 codec（h264 / mjpeg）后由
    // codecDetected 切换解码器；这里先开 H.264 兜底首帧前状态。
    if (decoderAvailable() && !m_videoDecoder->isOpen()) {
        QString error;
        if (!m_videoDecoder->open(AvDecoder::H264, QByteArray(), &error)) {
            finishFailure(VideoFailure::Decoder, error);
            return;
        }
    }
    m_statusText = QStringLiteral("等待画面…");
    emit stateChanged();
    // 日志脱敏：user:pass 只用于协议认证，绝不能进 message center/日志
    emit logMessage(QStringLiteral("[CTRL] start %1 (%2)")
                        .arg(target.toString(QUrl::RemoveUserInfo),
                             isSrt ? QStringLiteral("srt")
                                   : QStringLiteral("udp")));
    if (!m_srt->start(target)) {
        // 旧线程未收口：不能停在"等待画面…"的死态，走统一失败/重连
        finishFailure(VideoFailure::Timeout,
                      QStringLiteral("接收器未就绪，正在重试"));
        return;
    }
}

void VideoController::startRtsp(const QUrl &target)
{
    m_rtsp->setUrl(target);
    m_rtsp->setTransport(m_transport);
    m_rtsp->setTimeoutMs(5000);
    emit logMessage(QStringLiteral("[CTRL] start %1 (%2)")
                        .arg(target.toString(QUrl::RemoveUserInfo),
                             transportText()));
    m_rtsp->connectToHost();
}

void VideoController::stop()
{
    m_userStopped = true;
    m_reconnectTimer.stop();
    m_frameWatchdog.stop();
    m_clock->stop();
    m_latencyMs = -1.0;
    const bool hadFailure = m_failureCode != VideoFailure::None;
    m_failureCode = VideoFailure::None;
    resetPipeline();
    m_rtsp->abortConnection();
    m_srt->stop(); // SRT 置停止标志（迟到信号由 bytesReceived 守卫过滤）
    if (m_streaming || m_statusText != QStringLiteral("未连接") || hadFailure) {
        m_statusText = QStringLiteral("未连接");
        setStreaming(false);
        emit stateChanged();
    }
}

void VideoController::clearFrame()
{
    {
        // 渲染线程可能正在 requestImage 读 m_frame（S-29）
        QMutexLocker locker(&m_frameMutex);
        m_frame = QImage();
    }
    m_frameCount = 0;
    m_frameTimesMs.clear();
    // frameId 是 QML 的 cache-buster（"image://video/<id>"）：复位为 0 可能
    // 命中 QQuickPixmapCache 里的陈旧 URL 而不触发重取，清屏落空。
    // 推进到新 id 保证清屏画面真实刷新
    ++m_frameId;
    emit frameIdChanged();
}

void VideoController::resetPipeline()
{
    // 流断开/重连联动录像收口（2026-10-27）：录制会话跟随流生命周期，
    // 不跨断流续录——TS 逐包直写/逐帧 mux 在断流处天然截断，续录会
    // 产生时间戳断裂的新会话，交给操作员重新点录制更清晰
    m_recorder->stop();
    m_rtp->resetStats();
    m_videoDepack->reset();
    m_audioDepack->reset();
    m_videoDecoder->close();
    m_audioDecoder->close();
    m_videoPt = -1;
    m_audioPt = -1;
    m_sdpApplied = false;
    m_srtMode = false;
    m_srtCodecName.clear();
    m_srtRateTimesMs.clear();
    m_srtRateBytes.clear();
    m_srtRateTotal = 0;
}

void VideoController::finishFailure(VideoFailure code, const QString &message)
{
    m_frameWatchdog.stop();
    m_rtsp->abortConnection();
    m_srt->stop(); // SRT 通道同步收口（幂等）
    resetPipeline();
    m_lastFailure = message;
    m_failureCode = code;
    if (m_streaming)
        setStreaming(false);
    // 保留最后一帧画面（ImageProvider 仍可显示），状态明示断流
    m_statusText = message;
    emit stateChanged();
    emit logMessage(QStringLiteral("[CTRL] FAILED: %1").arg(message));
    if (!m_userStopped)
        scheduleReconnect(message);
}

void VideoController::scheduleReconnect(const QString &reason)
{
    if (m_userStopped)
        return;
    ++m_reconnectAttempt;
    // 默认 2s、4s、8s … 30s 封顶；基数/封顶可经 PLANMAP_RECONNECT_* 覆盖
    const int baseMs = StartupConfig::reconnectBaseMs();
    const int capMs = StartupConfig::reconnectCapMs();
    int delay = baseMs << qMin(m_reconnectAttempt - 1, 4);
    delay = qMin(delay, capMs);
    m_statusText = QStringLiteral("重连中（第 %1 次，%2s 后）：%3")
        .arg(m_reconnectAttempt).arg(delay / 1000).arg(reason);
    emit stateChanged();
    m_reconnectTimer.start(delay);
}

void VideoController::attemptReconnect()
{
    if (m_userStopped)
        return;
    emit logMessage(QStringLiteral("[CTRL] 重连第 %1 次").arg(m_reconnectAttempt));
    start(m_url);
}

void VideoController::setStreaming(bool on)
{
    if (m_streaming == on)
        return;
    m_streaming = on;
    if (on)
        m_statsTimer.start();
    else
        m_statsTimer.stop();
    emit stateChanged();
}
