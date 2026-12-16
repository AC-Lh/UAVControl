#-------------------------------------------------
# planmap_deps.pri —— 可选依赖探测的单一真相（B0 基线）
#-------------------------------------------------
# PlanMap/PlanMap.pro 与 PlanMap/tests/tests.pro 共同 include 本文件，
# 保证「应用」与「测试」对同一台机器得出同一份功能集。
#
# 为什么要有这个文件（改造前的三个问题）：
#   1. 两个 .pro 各写一份 exists() 探测，规则靠人工同步，改一处漏一处；
#   2. 依赖缺失时只 message() 一行，构建照常"成功"：缺 FFmpeg 时测试从
#      214 项掉到 211 项（AvDecoder 6 → 3），同一 commit 的功能集随机器漂移；
#   3. 没有任何一处输出能回答"这次构建到底带没带视频解码/遥测"，
#      基线无法比对，CI 也无法断言。
#
# 现在的约定：
#   · 每条依赖探测都输出一行机器可读的报告：
#         PLANMAP-DEP|<名字>|<状态>|<细节>
#     状态只有三种：
#         OK       依赖齐备，功能开启（定义 HAVE_* 宏）
#         DEGRADED 可选依赖未安装 —— 明确降级，功能关闭，构建继续
#         ERROR    半装状态 / 本应存在却缺失 —— 直接 error()，不猜测
#     tools/common.ps1 解析这些行，写成 build-release/build-info.txt，
#     作为 B1 门禁"同一 commit 必须同一功能集"的比对依据。
#   · 编译期开关只由**显式输入**决定，不由机器碰巧装了什么决定。
#
# 输入（环境变量，qmake 用 $$(VAR) 读取；也可用 `qmake VAR=值` 传）：
#   PLANMAP_FFMPEG_DIR            FFmpeg 根目录，默认 <PlanMap>/third_party/ffmpeg
#   PLANMAP_MAVLINK_DIR           MAVLink 根目录，默认 <PlanMap>/src/link/mavlink
#   PLANMAP_OPENSSL_DIR           OpenSSL DLL 目录，默认 <PlanMap>/third_party/openssl/bin
#   PLANMAP_REQUIRE_FFMPEG=1      FFmpeg 缺失即 error()（门禁/发布构建用）
#   PLANMAP_ALLOW_MISSING_MAVLINK=1  允许 MAVLink 缺失降级（只编译骨架时用）
#
# 输出（供 includer 使用）：
#   PLANMAP_HAVE_FFMPEG / PLANMAP_HAVE_MAVLINK   1 / 0
#   PLANMAP_DEP_LINES                            报告行（已同时 message 打印）
#   HAVE_FFMPEG / HAVE_MAVLINK 宏、INCLUDEPATH、LIBS 已由本文件追加
#
# 消息一律 ASCII：Windows 控制台按 GBK 解码，中文 message 会变乱码。
# 细节字段内用逗号分隔，**不要用分号**（qmake 把分号当语句/列表分隔符）。
#-------------------------------------------------

isEmpty(PLANMAP_ROOT): error("planmap_deps.pri: PLANMAP_ROOT is not set (must point to the PlanMap/ project dir)")

PLANMAP_DEP_LINES =

#-------------------------------------------------
# FFmpeg —— 可选依赖（缺失 = 视频解码关闭，协议栈与监控照常）
# 判据必须同时看头文件与导入库：只有头文件时能编译通过、链接期才炸，
# 那种"半装"状态要在 qmake 阶段就拦住，而不是留到链接器报一堆 undefined。
#-------------------------------------------------
PLANMAP_FFMPEG_DIR_P = $$(PLANMAP_FFMPEG_DIR)
isEmpty(PLANMAP_FFMPEG_DIR_P): PLANMAP_FFMPEG_DIR_P = $$PLANMAP_FFMPEG_DIR
isEmpty(PLANMAP_FFMPEG_DIR_P): PLANMAP_FFMPEG_DIR_P = $$PLANMAP_ROOT/third_party/ffmpeg

# 链接库清单由 includer 决定（应用多链一个 swresample，测试沿用历史口径）。
isEmpty(PLANMAP_FFMPEG_LIBS): PLANMAP_FFMPEG_LIBS = avformat avcodec avutil swscale swresample

PLANMAP_FFMPEG_HEADERS = libavcodec/avcodec.h libavformat/avformat.h libavutil/avutil.h libavutil/frame.h libswscale/swscale.h

PLANMAP_FFMPEG_MISSING_HEADERS =
PLANMAP_FFMPEG_FOUND_HEADERS =
for(planmap_h, PLANMAP_FFMPEG_HEADERS) {
    exists($$PLANMAP_FFMPEG_DIR_P/include/$$planmap_h) {
        PLANMAP_FFMPEG_FOUND_HEADERS += $$planmap_h
    } else {
        PLANMAP_FFMPEG_MISSING_HEADERS += $$planmap_h
    }
}

PLANMAP_FFMPEG_MISSING_LIBS =
for(planmap_n, PLANMAP_FFMPEG_LIBS) {
    PLANMAP_TMP_FOUND = 0
    exists($$PLANMAP_FFMPEG_DIR_P/lib/lib$${planmap_n}.dll.a): PLANMAP_TMP_FOUND = 1
    exists($$PLANMAP_FFMPEG_DIR_P/lib/lib$${planmap_n}.a): PLANMAP_TMP_FOUND = 1
    exists($$PLANMAP_FFMPEG_DIR_P/lib/$${planmap_n}.lib): PLANMAP_TMP_FOUND = 1
    equals(PLANMAP_TMP_FOUND, 0): PLANMAP_FFMPEG_MISSING_LIBS += $$planmap_n
}

# OK = 头与库都齐，ABSENT = 头文件一个都没有（等于没装），PARTIAL = 其余半装态
# ABSENT 用"找到的头文件数 = 0"判定，不写死头文件清单长度（改清单不会静默失配）。
PLANMAP_FFMPEG_STATUS =
count(PLANMAP_FFMPEG_MISSING_HEADERS, 0):count(PLANMAP_FFMPEG_MISSING_LIBS, 0): PLANMAP_FFMPEG_STATUS = OK
count(PLANMAP_FFMPEG_FOUND_HEADERS, 0): PLANMAP_FFMPEG_STATUS = ABSENT
isEmpty(PLANMAP_FFMPEG_STATUS): PLANMAP_FFMPEG_STATUS = PARTIAL

#-------------------------------------------------
# FFmpeg 最低版本：5.1 —— 判据取自代码真正用到的东西，而不是版本号字符串
# src/video/avdecoder.cpp 用 AVFrame::ch_layout（FFmpeg 5.1 起取代 channels/channel_layout）。
# 4.x 的 libavutil/frame.h 里没有这个成员，编到那一行才报 "no member"，
# 报错位置与真实原因（版本太老）相隔很远 —— 所以在 qmake 阶段就判掉。
# 为什么不用读 version.h 的数字：qmake 的 cat()/replace() 以行为单位处理，
# 行首 '#' 会被当成注释截断（已实测），数字解析不可靠；而"有没有 ch_layout"是直判。
#-------------------------------------------------
equals(PLANMAP_FFMPEG_STATUS, OK) {
    PLANMAP_FFMPEG_FRAME_H = $$cat($$PLANMAP_FFMPEG_DIR_P/include/libavutil/frame.h)
    !contains(PLANMAP_FFMPEG_FRAME_H, ".*ch_layout.*") {
        error("PLANMAP-DEP|FFMPEG|ERROR|too old at $$PLANMAP_FFMPEG_DIR_P -- include/libavutil/frame.h has no AVFrame::ch_layout, which src/video/avdecoder.cpp requires. FFmpeg 5.1 or newer is REQUIRED. See docs/env-setup.md section 2.4.")
    }
}

PLANMAP_HAVE_FFMPEG = 0

equals(PLANMAP_FFMPEG_STATUS, OK) {
    PLANMAP_HAVE_FFMPEG = 1
    DEFINES     += HAVE_FFMPEG
    INCLUDEPATH += $$PLANMAP_FFMPEG_DIR_P/include
    PLANMAP_FFMPEG_LINK = -L$$PLANMAP_FFMPEG_DIR_P/lib
    for(planmap_n, PLANMAP_FFMPEG_LIBS) {
        PLANMAP_FFMPEG_LINK += -l$$planmap_n
    }
    LIBS += $$PLANMAP_FFMPEG_LINK
    PLANMAP_FFMPEG_REPORT = "PLANMAP-DEP|FFMPEG|OK|dir=$$PLANMAP_FFMPEG_DIR_P,libs=$$PLANMAP_FFMPEG_LIBS,min_version_satisfied=5.1"
    message($$PLANMAP_FFMPEG_REPORT)
    PLANMAP_DEP_LINES += $$PLANMAP_FFMPEG_REPORT
}

equals(PLANMAP_FFMPEG_STATUS, ABSENT) {
    PLANMAP_REQUIRE_FFMPEG_P = $$(PLANMAP_REQUIRE_FFMPEG)
    isEmpty(PLANMAP_REQUIRE_FFMPEG_P): PLANMAP_REQUIRE_FFMPEG_P = $$PLANMAP_REQUIRE_FFMPEG
    equals(PLANMAP_REQUIRE_FFMPEG_P, 1) {
        error("PLANMAP-DEP|FFMPEG|ERROR|required but not found at $$PLANMAP_FFMPEG_DIR_P (PLANMAP_REQUIRE_FFMPEG=1)")
    }
    # 每条依赖只输出**一行**带标记的结论（用 warning 而不是 message：可选依赖缺失要显眼），
    # 否则同一结论会同时出现在 MESSAGE 与 WARNING 里，汇总时重复计数。
    PLANMAP_FFMPEG_REPORT = "PLANMAP-DEP|FFMPEG|DEGRADED|not installed at $$PLANMAP_FFMPEG_DIR_P -- video decoding OFF (HAVE_FFMPEG not defined). Install include/ + lib/ + bin/ into third_party/ffmpeg, or set PLANMAP_FFMPEG_DIR. Set PLANMAP_REQUIRE_FFMPEG=1 to make this fatal."
    warning($$PLANMAP_FFMPEG_REPORT)
    PLANMAP_DEP_LINES += $$PLANMAP_FFMPEG_REPORT
}

equals(PLANMAP_FFMPEG_STATUS, PARTIAL) {
    error("PLANMAP-DEP|FFMPEG|ERROR|incomplete install at $$PLANMAP_FFMPEG_DIR_P -- missing headers [$$PLANMAP_FFMPEG_MISSING_HEADERS] missing libs [$$PLANMAP_FFMPEG_MISSING_LIBS]. Headers without import libs only fail at link time, so this is rejected here: fix the layout (include/ + lib/ + bin/) or remove the directory to build without video decoding.")
}

#-------------------------------------------------
# MAVLink —— 随仓库分发的 vendored 头文件
# 缺失 = 仓库不完整（遥测、控制、任务全废），默认 error() 而不是静默降级：
# 一个"能编译但收不到遥测"的地面站比构建失败更危险。
# 只编骨架时可用 PLANMAP_ALLOW_MISSING_MAVLINK=1 显式允许降级。
#-------------------------------------------------
PLANMAP_MAVLINK_DIR_P = $$(PLANMAP_MAVLINK_DIR)
isEmpty(PLANMAP_MAVLINK_DIR_P): PLANMAP_MAVLINK_DIR_P = $$PLANMAP_MAVLINK_DIR
isEmpty(PLANMAP_MAVLINK_DIR_P): PLANMAP_MAVLINK_DIR_P = $$PLANMAP_ROOT/src/link/mavlink

PLANMAP_HAVE_MAVLINK = 0
exists($$PLANMAP_MAVLINK_DIR_P/common/mavlink.h) {
    PLANMAP_HAVE_MAVLINK = 1
    DEFINES     += HAVE_MAVLINK
    INCLUDEPATH += $$PLANMAP_MAVLINK_DIR_P
    PLANMAP_MAVLINK_REPORT = "PLANMAP-DEP|MAVLINK|OK|dir=$$PLANMAP_MAVLINK_DIR_P"
    message($$PLANMAP_MAVLINK_REPORT)
    PLANMAP_DEP_LINES += $$PLANMAP_MAVLINK_REPORT
} else {
    PLANMAP_ALLOW_MISSING_MAVLINK_P = $$(PLANMAP_ALLOW_MISSING_MAVLINK)
    isEmpty(PLANMAP_ALLOW_MISSING_MAVLINK_P): PLANMAP_ALLOW_MISSING_MAVLINK_P = $$PLANMAP_ALLOW_MISSING_MAVLINK
    equals(PLANMAP_ALLOW_MISSING_MAVLINK_P, 1) {
        PLANMAP_MAVLINK_REPORT = "PLANMAP-DEP|MAVLINK|DEGRADED|headers missing at $$PLANMAP_MAVLINK_DIR_P -- telemetry, control and mission are OFF. Skeleton build only (allowed by PLANMAP_ALLOW_MISSING_MAVLINK=1)."
        warning($$PLANMAP_MAVLINK_REPORT)
        PLANMAP_DEP_LINES += $$PLANMAP_MAVLINK_REPORT
    } else {
        error("PLANMAP-DEP|MAVLINK|ERROR|headers missing at $$PLANMAP_MAVLINK_DIR_P (vendored in repo, so this means an incomplete checkout). Run tools/sync-mavlink-headers.ps1 or restore src/link/mavlink. Set PLANMAP_ALLOW_MISSING_MAVLINK=1 only for a telemetry-less skeleton.")
    }
}

#-------------------------------------------------
# OpenSSL —— 不参与编译，但运行时必需（在线瓦片走 TLS）
# 这里只探测"仓内是否备好了那对 DLL"，让构建期就能看出部署会不会缺；
# 真正的版本校验与拷贝在 tools/deploy.ps1（1.1.1h 以下直接拒绝）。
#-------------------------------------------------
PLANMAP_OPENSSL_DIR_P = $$(PLANMAP_OPENSSL_DIR)
isEmpty(PLANMAP_OPENSSL_DIR_P): PLANMAP_OPENSSL_DIR_P = $$PLANMAP_OPENSSL_DIR
isEmpty(PLANMAP_OPENSSL_DIR_P): PLANMAP_OPENSSL_DIR_P = $$PLANMAP_ROOT/third_party/openssl/bin

PLANMAP_OPENSSL_MISSING =
!exists($$PLANMAP_OPENSSL_DIR_P/libssl-1_1-x64.dll): PLANMAP_OPENSSL_MISSING += libssl-1_1-x64.dll
!exists($$PLANMAP_OPENSSL_DIR_P/libcrypto-1_1-x64.dll): PLANMAP_OPENSSL_MISSING += libcrypto-1_1-x64.dll

count(PLANMAP_OPENSSL_MISSING, 0) {
    PLANMAP_OPENSSL_REPORT = "PLANMAP-DEP|OPENSSL|OK|dir=$$PLANMAP_OPENSSL_DIR_P,runtime-only"
    message($$PLANMAP_OPENSSL_REPORT)
    PLANMAP_DEP_LINES += $$PLANMAP_OPENSSL_REPORT
} else {
    PLANMAP_OPENSSL_REPORT = "PLANMAP-DEP|OPENSSL|DEGRADED|missing [$$PLANMAP_OPENSSL_MISSING] in $$PLANMAP_OPENSSL_DIR_P -- runtime only, build unaffected, but online tiles will be blank. deploy.ps1 needs -OpenSslSource <dir> with OpenSSL 1.1.1h or newer."
    warning($$PLANMAP_OPENSSL_REPORT)
    PLANMAP_DEP_LINES += $$PLANMAP_OPENSSL_REPORT
}
