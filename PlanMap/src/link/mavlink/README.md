# MAVLink v2 C 库（vendored，请勿手工编辑）

本目录是**第三方生成代码的副本**，不要手工修改。改动会在下次同步时被覆盖。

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

裁剪闭包，344 个文件 / 7.72 MB：顶层 7 个头文件 +
`ardupilotmega`、`common`、`uAvionix`、`csAirLink`、`cubepilot`、`icarous`、`loweheiser`、
`minimal`、`standard`。完整树为 428 文件 / 9.19 MB。

## 重新同步

ArduPilot 升级后（或换了仿真机）执行：

```powershell
cd D:\UAVControl\tools
.\sync-mavlink-headers.ps1          # 裁剪闭包
.\sync-mavlink-headers.ps1 -Full    # 若报缺少方言，改同步整棵树
```

若编译报某个方言头文件缺失，把该方言名加入 `sync-mavlink-headers.ps1` 的 `$dialects` 数组。

## 许可

MAVLink 的 C 库由 mavlink 项目以 MIT 许可发布；本目录仅作原样副本使用。
