# MAVLink v2 C 库（vendored，请勿手工编辑）

本目录是**第三方生成代码的副本**，不要手工修改。改动会在下次同步时被覆盖。

例外：本目录的 `README.md` 与 `COPYING` 是**人工维护**的、不属于生成物。
`tools/sync-mavlink-headers.ps1` 会把它们排除在清空范围之外，并在同步后校验其存活。

## 来源

- 来源路径：仿真机 `192.168.150.101` 的
  `/home/yxh/ardupilot/build/sitl/libraries/GCS_MAVLink/include/mavlink/v2.0/`
  （Windows 侧即 `Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0\`）
- 由 ArduPilot 构建 SITL 时的 mavgen 生成，**与 SITL 二进制同版本**
- ArduPilot 提交：`665c0deeecd438c9a6bc5207790985d4c267d144`
  （`git describe` = `ArduPilot-4.6.0-beta1-8627-g665cdeeec`）
- mavlink 子模块：`71d925850d7ddb01d0e56defc1046f9d9d3bf8ae`（`1.0.12-560-g71d92585`）
- 线协议版本：`MAVLINK_WIRE_PROTOCOL_VERSION` = `"2.0"`
- 生成时间戳：`MAVLINK_BUILD_DATE` = `"Fri Sep 18 2026"`

## 顶层方言

代码统一使用 **`ardupilotmega`**（`#include <ardupilotmega/mavlink.h>`），
不用 `common`：ArduPilot 专有指令（如 `MAV_CMD_COMPONENT_ARM_DISARM`）只在 `ardupilotmega` 中。

## 内容

`tools/sync-mavlink-headers.ps1` 同步的是**裁剪闭包**：顶层 7 个头文件，加上
`ardupilotmega` 及其级联引用到的兄弟方言（`common`、`standard`、`minimal` 等）。

方言清单以脚本里的 `$dialects` 为**唯一来源**（见
`tools/sync-mavlink-headers.ps1` 的 `$dialects`），本文不再复述该列表——
复述一次就已经开始漂移（两处的成员与顺序不一致），维护时只改脚本即可。

规模量级：裁剪闭包约 344 个文件 / 7.7 MB；整棵树（`-Full`）约 428 个文件 / 9.2 MB。
精确数字由脚本每次运行时打印，此处只作量级参考。

## 重新同步

ArduPilot 升级后（或换了仿真机）执行：

```powershell
cd D:\UAVControl\tools
.\sync-mavlink-headers.ps1          # 裁剪闭包
.\sync-mavlink-headers.ps1 -Full    # 若报缺少方言，改同步整棵树
```

同步结束后脚本会扫描目标树里所有 `"../<方言>/"` 形式的 include，凡是被引用
却没同步的方言目录都会让它直接报错并列名。按提示把方言名加入 `$dialects`
（或改用 `-Full`）即可，不需要人工比对。

`-Target` 只接受**仓库内最后一级名为 `mavlink`** 的目录：该目录会被递归清空，
指错会毁掉整棵树，所以脚本在任何删除之前就会拒绝越界目标。想先看会做什么，
用 `.\sync-mavlink-headers.ps1 -WhatIf`。

## 许可

- 本目录的 C 代码是 mavlink **生成器**（generator）的**输出**。生成器本身以
  **(L)GPL v3** 发布，而**生成代码经例外条款以 MIT 许可**发布；该例外的条件是
  MIT 声明必须随代码副本一并分发。
- 因此 MIT 声明原文（含例外条款与 LGPL v3 全文）已随代码 vendored 到本目录：
  见 [`COPYING`](COPYING)（来自仿真机 `Z:\ardupilot\modules\mavlink\COPYING`，原样复制）。
- **例外**：`mavlink_sha256.h` 不是 MIT。它基于 Heimdal 源码，文件头部的注释块
  携带 KTH（Kungliga Tekniska Högskolan，瑞典皇家理工学院）的 BSD 三条款式声明，
  使用时须遵守该声明的条件。
