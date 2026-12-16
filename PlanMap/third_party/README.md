# 第三方依赖放置说明

FFmpeg 与 MAVLink 由 `PlanMap/planmap_deps.pri` 自动探测（**应用与测试共用同一份规则**）。
缺失时的行为是**显式**的，不再"只打一行 message 然后静默降级"：

- FFmpeg 未安装 → `PLANMAP-DEP|FFMPEG|DEGRADED` 告警，视频解码关闭，构建继续；
  加 `PLANMAP_REQUIRE_FFMPEG=1`（或脚本 `-RequireFFmpeg`）则直接失败。
- FFmpeg 半装（有头无库）→ 直接 `error()`，不再拖到链接期才炸。
- MAVLink 头缺失 → 默认 `error()`（仓库自带，缺失说明 checkout 不完整）；
  只编骨架时才用 `PLANMAP_ALLOW_MISSING_MAVLINK=1` 允许降级。
- 路径可用环境变量覆盖：`PLANMAP_FFMPEG_DIR` / `PLANMAP_MAVLINK_DIR` / `PLANMAP_OPENSSL_DIR`。

每次构建的结论会落盘到 `build-release/build-info.txt` 或 `build-tests/build-info.txt`。
OpenSSL 不参与编译，但**运行时必需**，见下。

---

## 0. OpenSSL —— 运行时必需（否则在线地图全白）

Qt 官方**不附带** OpenSSL 二进制，`windeployqt` **也不会**拷贝。而高德瓦片是
HTTPS-only，TLS 是硬依赖。缺失时的表现是**地图全白且没有任何报错**——
`main.cpp` 里加了启动自检，专门用来暴露这件事：

```
[SSL] supportsSsl   = true
[SSL] build-time ver= "OpenSSL 1.1.1k  25 Mar 2021"   <- Qt 按这个版本链接
[SSL] runtime  ver  = "OpenSSL 1.1.1w  11 Sep 2023"   <- 实际加载的
```

Qt 5.12.12 的 build-time 版本是 **1.1.1k**，需要放在 `PlanMap.exe` 同级：

```
build-release/release/
├── libssl-1_1-x64.dll
└── libcrypto-1_1-x64.dll
```

⚠️ **注意不是** 1.0.2 那对 `libeay32.dll` / `ssleay32.dll`（旧 Qt 5.12.2 构建里是那对，
拷过来无效，已实测）。

### 关于"必须用 1.1.1 的最新补丁版"

不要用 1.1.1g（2020-04）之类的旧补丁版。我们是用 TLS 拉远程瓦片的，
1.1.1h 之前缺 **CVE-2022-0778** 等修复 —— 那个漏洞**解析恶意证书即可触发死循环**，
正好落在我们的攻击面上。1.1.1 系列的最终版是 **1.1.1w（2023-09）**。

### 开发期 vs 发布

目前 `build-release/release/` 里的那对是**从本机第三方应用里取的，仅供开发期解封**。
**发布版本必须换成可信来源**（官方 OpenSSL 发行版，或可信的 Win64 构建），
并记录**版本号 + SHA256 哈希**，纳入发布清单 —— 不要把一个来源不明的二进制
塞进交付给客户的无人机地面站。

建议把可信版本放进 `third_party/openssl/bin/`，发布脚本从中拷贝到 exe 同级
（`.gitignore` 已为该目录留了 `*.dll` 例外）。

### 现在由脚本负责，不要再手工拷贝

`tools/deploy.ps1` 负责补齐运行时，并**强制校验**上面那条版本规则：

```powershell
cd D:\UAVControl\tools
.\build.ps1              # 只构建
.\deploy.ps1             # windeployqt + 拷 OpenSSL + 真的启动一次自检
.\build.ps1 -Deploy      # 构建完顺带部署
```

- 来源优先级：`-OpenSslSource` 参数 > `PLANMAP_OPENSSL_DIR` 环境变量 >
  仓库内 `third_party/openssl/bin`。三者都没有时 `deploy.ps1` **直接报错**，
  不再回落到任何本机目录（发布产物必须能由仓库内容复现）。
- 版本**低于 1.1.1h 会被拒绝**并按 CVE-2022-0778 说明原因；不是 1.1.1w 会告警。
  两个 DLL **先整体校验再统一拷贝**，所以被拒时不会留下"只换了一个"的半成品部署。
- 脚本会打印两个 DLL 的 **SHA256**，便于纳入发布清单。
- 它最后会**真的启动一次应用**，断言进程存活、`supportsSsl = true`、无 `TLS initialization failed`
  —— 验证的是"用户能不能打开"，而不是"构建是否通过"。

⚠️ **不要用 `build.ps1 -Purge`**：它会删除整个 `build-release\`，连部署一起清空
（必须显式加 `-Force`，且之后必须重新运行 `deploy.ps1`）。普通的 `-Clean` 是**安全的**，
它只删构建产物（`*.o`、`moc_*`、`qrc_*`、`*.exe`、`Makefile*`），不会碰部署的 DLL 与插件目录。

---

## 1. FFmpeg —— **5.1 及以上**（M5 视频解码需要）

⚠️ **最低版本 5.1，不是建议而是硬要求**：`src/video/avdecoder.cpp` 用了
`AVFrame::ch_layout`（FFmpeg 5.1 起取代 `channels`/`channel_layout`）。
4.x 的头文件里没有这个成员，编到那一行才报 "no member"，离真正原因很远。
`planmap_deps.pri` 会读 `include/libavcodec/version.h` 与 `libavutil/version.h`，
主版本低于 59 / 57 时**直接 `error()`** 并指出原因。

已验证可用的版本：**5.1**（文档基线）与 **9.1**（实测编译+链接+AvDecoder 6 项全过）。
**4.4 及更早不再支持**。

必须用 **MinGW 版共享库（shared）**，不要用 MSVC 版（`.lib`），也不要 static 版
（static 版需自行链接 `-lws2_32 -lsecur32` 等一堆系统库）。

下载 win64 版解压后按此结构放置：

```
third_party/ffmpeg/
├── include/          # libavcodec/avcodec.h, libswscale/swscale.h ...
│   ├── libavcodec/
│   ├── libavformat/
│   ├── libavutil/
│   └── libswscale/
├── lib/              # libavcodec.dll.a ...（导入库）
└── bin/              # avcodec-*.dll, avformat-*.dll ...（运行时）
```

- 编译期：`.pro` 用 `-Lthird_party/ffmpeg/lib -lavcodec -lavformat -lavutil -lswscale -lswresample`
- **运行期**：`bin/` 里的 `*.dll` 必须拷到 `PlanMap.exe` 同级目录，否则程序起不来。

### 版本建议

选 **FFmpeg 5.1 及以上** 的 `win64-shared` 包（基线 5.1，实测到 9.1）。不要在代码里用
`avcodec_decode_video2` / `av_register_all` / `avcodec_register_all` —— 这些老 API
在 FFmpeg 4.0~6.0 期间陆续被移除。统一用现代 API
（`avcodec_send_packet` / `avcodec_receive_frame`），即可在 4.x / 5.x / 6.x / 7.x
上通用，避免日后升级踩坑。

---

## 2. MAVLink —— M3 遥测需要

MAVLink 的 C 实现是 **header-only**，不需要编译成库，只要把生成的目录加到
`INCLUDEPATH` 即可（`.pro` 已配好）。

用 pymavlink 的 mavgen 从官方 `common.xml` 生成，输出到 `src/link/mavlink/`：

```bash
pip install pymavlink

# 在 mavlink 仓库根目录执行（需先 git clone https://github.com/mavlink/mavlink）
python -m pymavlink.tools.mavgen \
    --lang=C \
    --wire-protocol=2.0 \
    --output=src/link/mavlink/common \
    message_definitions/v1.0/common.xml
```

生成后应存在 `src/link/mavlink/common/mavlink.h`，`.pro` 探测到它就会定义
`HAVE_MAVLINK`。

> 若日后改用自研方言，只需换掉 `--output` 与 XML 文件名，其余代码不变。
