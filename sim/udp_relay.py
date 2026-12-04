"""
Windows 侧双向 UDP 中继：桥接 VMware 虚拟机上的 ArduPilot SITL 与 WSL2 内的 Gazebo 插件。

拓扑：
    SITL(192.168.150.101:9003) --servo--> Windows:9002
        --中继(改用 9003 源端口)--> WSL2:<wsl_ip>:9002 (插件)
    Gazebo 插件 --FDM(JSON)--> 172.17.64.1:9003
        --中继--> 192.168.150.101:9003 (SITL)

关键点：ardupilot_gazebo 插件把「最后收到的 servo 包的源地址」当作 FDM 回送目标，
所以转发 servo 时必须让源端口保持为 9003，否则插件会把 FDM 发回 9002 造成回环。

用法：
    python udp_relay.py <WSL_IP> <SITL_IP> [日志文件]

示例：
    python udp_relay.py 172.17.79.181 192.168.150.101 D:\\sim\\udp_relay.log
"""
import socket
import sys
import threading
import time

wsl_ip = (sys.argv[1] if len(sys.argv) > 1 else "172.17.79.181").strip()
sitl_ip = (sys.argv[2] if len(sys.argv) > 2 else "192.168.150.101").strip()
log_path = sys.argv[3] if len(sys.argv) > 3 else "udp_relay.log"

log_lock = threading.Lock()


def log(msg):
    line = "[%s] %s" % (time.strftime("%H:%M:%S"), msg)
    with log_lock:
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(line + "\n")


# 9002: 接收 SITL 的 servo 包
servo_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
servo_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
servo_sock.bind(("0.0.0.0", 9002))

# 9003: 收发两种用途
#   - 发送: 把 servo 转发给 WSL2（源端口就是 9003，供插件学习回送地址）
#   - 接收: 插件发来的 FDM(JSON)，再转发给 SITL
fdm_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
fdm_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
fdm_sock.bind(("0.0.0.0", 9003))


def servo_loop():
    log("servo-relay started: 0.0.0.0:9002 -> %s:9002 (源端口伪装 9003)" % wsl_ip)
    count = 0
    seen = None
    while True:
        try:
            data, addr = servo_sock.recvfrom(8192)
        except Exception as exc:
            log("servo recv error: %s" % exc)
            continue
        try:
            fdm_sock.sendto(data, (wsl_ip, 9002))
        except Exception as exc:
            log("servo forward error: %s" % exc)
            continue
        count += 1
        if addr[:2] != seen:
            seen = addr[:2]
            log("SITL->Gazebo 来源 %s:%d len=%d，转发到 %s:9002" % (addr[0], addr[1], len(data), wsl_ip))
        if count % 200 == 1:
            log("servo 第 %d 包 len=%d" % (count, len(data)))


def fdm_loop():
    log("fdm-relay started: 0.0.0.0:9003 -> %s:9003" % sitl_ip)
    count = 0
    seen = None
    while True:
        try:
            data, addr = fdm_sock.recvfrom(8192)
        except Exception as exc:
            log("fdm recv error: %s" % exc)
            continue
        # 只转发来自 WSL2 的包（即插件发来的 FDM），避免把 SITL 自己的包绕回去
        if addr[0] != wsl_ip:
            continue
        try:
            fdm_sock.sendto(data, (sitl_ip, 9003))
        except Exception as exc:
            log("fdm forward error: %s" % exc)
            continue
        count += 1
        if count <= 3 or count % 200 == 0:
            head = data[:40].decode("utf-8", "replace")
            log("Gazebo->SITL 第 %d 包 len=%d 头部=%s" % (count, len(data), head))


t1 = threading.Thread(target=servo_loop, daemon=True)
t2 = threading.Thread(target=fdm_loop, daemon=True)
t1.start()
t2.start()

log("=== 双向中继已启动 (WSL=%s, SITL=%s) ===" % (wsl_ip, sitl_ip))
while True:
    time.sleep(3600)
