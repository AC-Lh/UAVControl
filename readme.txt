
20261228（遥测链路冷启动死锁修复）
zf
1、定位并修复遥测链路冷启动死锁：mavlink-router gcs-radio（UDP Client 出口）等地面站
   先发包锁定单播目标，PlanMap 等 router 先发包学习 peer——双方互等，重启后遥测零数据
   （2026-12-24 现场分析结论落地）。修复：MavlinkLink 无 peer 时 GCS 心跳不再被
   "no peer learned" 门禁吞掉，改为喊话发出（QGC 同款做法）——仅 IP 锁定
   （MAVLINK_PEER=ip）时定向 ip:<本链路端口>，完全无 peer 时受限广播
   255.255.255.255:<本链路端口>（不跨网段）；已学习 peer 行为不变。
2、配套回环过滤：广播/定向心跳会被本机同端口套接字收回（Windows 回环），判据为
   "源端口 == 自身监听端口 且 来源为本机 IPv4"双条件——不解析不学习不计数，防止
   自指 peer 与自身心跳冒充飞行状态；真实对端（router 出口临时源端口）不受影响。
3、测试：tst_linkmanager 新增 2 用例（无 peer 心跳照发 messageSent 可观测、仅 IP
   锁定定向发 + 回环不跃迁），全量 24 类回归通过。
4、地址配置界面人性化（impeccable 审计八项）：
   流地址即时探针（协议徽标 + 格式反馈，连接前可见，VideoSource.js probe 单一真相）；
   设备地址 IPv4 即时校验；手输 srt:// 时传输模式下拉自动锁定禁用（修复手输不联动
   显示误导性 tcp 的不一致）；组播实际生效网卡展示（localaddr 已在 sourceUrl，亮出
   来即可）；链路卡补"拒收 N"（packetsRejected 数据一直在、UI 此前未显示）与
   "监听 0.0.0.0:<端口>"；Bound 态文案按传输类型区分（UDP="等待对端（心跳广播中）"）；
   预设下拉与快切弹层行内加协议标签（ThemeComboBox 新增 tagRole 通用属性）。
   顺带修一个既有隐患：Theme 三块主题板均缺 accentDeepPressed 键，回放列表
   「播放器」按钮按压态赋 undefined（惰性复现报 Unable to assign to QColor），
   已按各主题板按压方向惯例补齐。tst_mapqml 新增契约断言，全量回归通过，
   真窗口 stderr QML 报错清零。
5、图传顶部叠层删减：质量 chip 从三项收为两项（fps · 延迟）——原 RTT 是
   数传链路读数压在图传画面上语义错位且加宽顶条，链路页签已有完整展示，
   移除不丢功能（跳变闪提示一并移除，latencyReadout 保留）。预设/录像/
   连接/状态 chip 与键盘可达性不动。契约测试同步（G5 三项改两项，新增
   "VideoStage 不得再消费 rttMs" 反向断言）。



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