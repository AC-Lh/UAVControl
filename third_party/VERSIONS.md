# PlanMap 依赖版本清单（2026-12-04）

> 用途：让构建/部署可复现。二进制不入库；本文件记录来源、版本与校验和。
> 更新规则：升级 FFmpeg/Qt/MAVLink 时同步本文件与 `CHANGELOG.md`，并在 CI 中校验 SHA256。

## 工具链

| 依赖 | 版本 | 来源/安装位置 | 备注 |
|---|---|---|---|
| Qt | 5.12.12 mingw73_64 | `D:\Qt\5.12.12\mingw73_64`（可用 `PLANMAP_QT_BIN` 覆盖） | Qt 5.12 已 EOL；Qt 6 迁移单独评估 |
| MinGW | 7.3.0 64-bit | `D:\Qt\Tools\mingw730_64`（可用 `PLANMAP_MINGW_BIN` 覆盖） | qmake + mingw32-make |
| C++ 标准 | C++14 | `PlanMap.pro` / `tests.pro` | Qt 6 迁移时升 C++17 |

## FFmpeg（运行时）

- 版本：`N-127271-gba987fe24d-20261010`
- 构建：BtbN `win64-gpl-shared`，gcc 16.2.0
- 位置：`PlanMap/third_party/ffmpeg/`（不入库）
- 运行时 DLL 由 `tools/run-tests.ps1` / `tools/deploy.ps1` 拷到 exe 旁。

| 文件 | SHA256 |
|---|---|
| avcodec-63.dll | `339f9b6dea3c589613d72b9bb33237020a110075821ce2a34ad9ed249d0926f1` |
| avdevice-63.dll | `19256e5ce46025e5a79abc627d32e0ffb0928b6e4f461b34af2627563d1da5c1` |
| avfilter-12.dll | `32ef9bc712a956d1bb1d2160d99cb7b8f10f297c3b6e1269482d1529a44c2d20` |
| avformat-63.dll | `262bc2e29ce951edaea80497cc868f57d90149da6eea8688758e59d3cbbff606` |
| avutil-61.dll | `60e362fdbeb3d721210100d2d29ec26092d4f29dd7d54c6ee57e7eefa0965ab9` |
| swresample-7.dll | `6bdaa13305f0feeeec9c3badf31325eba93200733951d163aca7bca6998d2352` |
| swscale-10.dll | `ad8abe793e5f1166454768fec64d30b71e7b3f3d5b9946e46712e77813af2ea7` |
| ffmpeg.exe | `7eb023a5399f3738f88822bd92322d8eec276b6dbbacc5716a17b5a07190cd6a` |
| ffplay.exe | `5d89b1834e39ced519cd354db43b4ed62b590a5b2b1a78a52f5236ec4a2f6452` |
| ffprobe.exe | `1621d8f7596d77da9abd33231bdce51b96e0c2de0f2981b2d34370f33aaa5575` |

## MAVLink

- 生成代码：`PlanMap/src/link/mavlink/`（`ardupilotmega` 方言 + `common`）。
- 来源：ArduPilot/MAVLink 官方 XML 生成；**禁止手改**。
- 同步脚本：`tools/sync-mavlink-headers.ps1`（升级时记录源版本/commit）。

## OpenSSL

- 运行时 DLL 手工部署（`libssl-*.dll` / `libcrypto-*.dll`），不入库。
- 部署位置：`build-release\release\`，由 `tools/deploy.ps1` 检查/复制。

## 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-04 | 首次建立清单；记录 Qt 5.12.12 / MinGW 7.3.0 / FFmpeg N-127271 与 SHA256 |
