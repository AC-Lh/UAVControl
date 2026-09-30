
20260930（仿真链路修复）
zf
1、定位仿真链路根因：VM 内 SITL 经 mavproxy 转发到 Windows 地面站的链路上，
   mavproxy 缺少 --daemon。不带时 mavproxy 进入交互式控制台，在非交互式 SSH
   下 stdin 是管道，EOF 后立即退出 —— 表现为 mav.tlog 为 0 字节、仿真"看起来
   起来了"却一个 MAVLink 都发不出。同时该脚本也丢了 nohup 与 < /dev/null。
2、仿真脚本纳入仓库 tools/sim/（原先只存在于 VM 家目录，无法随项目交接）：
   start_sim.sh      统一启动器：残留清理 / 就绪轮询 / 四项自检 / 日志落共享
   stop_sim.sh       干净停止并确认端口释放
   check_sim.sh      链路一键诊断，含四个已知坑的自动结论
   deploy-to-vm.ps1  部署到 VM：自动规范化 LF、备份旧脚本、chmod、建兼容软链
3、消除日志盲区：车辆控制台原先由 run_in_terminal_window.sh 写往
   /tmp/ArduCopter.log（不在 Samba 共享内，Windows 侧无法诊断），现通过 TMPDIR
   指到 ~/logs/<时间戳>/tmp/ 内，共享里直接可见。
4、修复 tools/udp_probe.py 的 MAVLink 判定缺陷：原用 data[:2].hex()（4 个十六
   进制字符，如 "fd09"）去比对单字节的 "fd"，永远不可能命中；改为按首字节判定
   并校验长度自洽性，另加限时、日志落盘、消息类型统计与退出码。
5、删除被中断下载留下的 0 字节地形文件 N39E116.DAT，北京位置地形已自动重新
   拉取（2.8 MB）。
6、实测验证：20 秒收到 2194 个数据报，全部为 MAVLink v2（109.5 包/秒），
   HEARTBEAT / ATTITUDE / GLOBAL_POSITION_INT / VFR_HUD 均在链路上；Windows
   防火墙无需额外放行规则。日志见 tools/sim/logs/verify.log。
7、按决定卸载并清理 Gazebo（gazebo 模式暂不使用）：
   第一步移除 121 个 gz-*/libgz-*/sdformat 包与 OSRF apt 源，释放 156 MB；
   第二步删除 ardupilot_gazebo 插件与模型（110 MB）、~/.gz 与 ~/.sdformat（96 MB）、
   历史日志与旧脚本备份、~/.cache（102 MB）。至此 Gazebo 仿现无法恢复
   （插件源码目录早已丢失，且 VM 访问不到 github；Gazebo 本体仍可从 OSRF 源重装）。
   保留未动：~/ardupilot/**（BIN 飞行日志、mav.parm、地形、build）、仓库管理脚本、
   ~/.mavproxy；apt 孤儿依赖 164 个（约 471 MB，含 Qt5 运行库）未清理。
   清理前后均复测 SITL 链路正常（清理后 15 秒 385 个 MAVLink v2 包，四类报文齐全）；
   start_sim.sh 的 gazebo 模式改为前置检查并以退出码 3 明确报错。
   新增脚本：tools/sim/uninstall-gazebo.sh、tools/sim/cleanup-artifacts.sh（默认 dry-run）。
8、修正两处工具缺陷：
   deploy-to-vm.ps1 的旧脚本备份改为默认跳过（-BackupLegacy 才备份）—— 原先只要发现
   .bak 缺失就重建，等于把清理动作撤销；
   check_sim.sh 的进程检测改为「排除本诊断自身及其父进程链」并对 arducopter 用
   pgrep -x 精确匹配，修掉 pgrep -f 命令行子串造成的假阳性（实测外层命令含
   arducopter / gz sim 字样时会误报"在跑"）；Gazebo 已卸载后不再对 9002 报红。

20260930
zf
1、增加退出按钮，引入雅黑字体，区域互相切换



20260929
zf
1、使用高德地图实现了地图缩放，移动等基本功能
2、能够在地图上画点画线
3、主窗体使用qml方式布局，主窗体分为左右2部分。
   默认左边为地图，右边又分为上下2部分，上部为视频图形区域，下部为显示控制区域。