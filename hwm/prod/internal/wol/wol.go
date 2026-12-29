package wol

import (
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
)

// MagicPacket 构造 102 字节 Wake-on-LAN 魔法包：6 字节 0xFF + 重复 16 次的 6 字节 MAC。
func MagicPacket(mac net.HardwareAddr) ([]byte, error) {
	if len(mac) != 6 {
		return nil, errors.New("MAC 地址必须为 6 字节")
	}
	buf := make([]byte, 6+16*len(mac))
	for i := 0; i < 6; i++ {
		buf[i] = 0xFF
	}
	for i := 0; i < 16; i++ {
		copy(buf[6+i*len(mac):], mac)
	}
	return buf, nil
}

// ParseMAC 兼容冒号、短横线与点分写法，统一解析为 6 字节 MAC。
func ParseMAC(s string) (net.HardwareAddr, error) {
	s = strings.TrimSpace(s)
	s = strings.ReplaceAll(s, "-", ":")
	if len(s) == 17 && strings.Count(s, ".") == 2 {
		parts := strings.Split(s, ".")
		if len(parts) == 3 {
			s = parts[0] + ":" + parts[0][2:] + ":" + parts[1] + ":" + parts[1][2:] + ":" + parts[2] + ":" + parts[2][2:]
		}
	}
	mac, err := net.ParseMAC(s)
	if err != nil || len(mac) != 6 {
		return nil, errors.New("MAC 地址格式不合法")
	}
	return mac, nil
}

// BroadcastFromEnv 读取 HWM_WOL_BROADCAST（支持 host 或 host:port），默认全局广播 255.255.255.255:9。
func BroadcastFromEnv() string {
	raw := strings.TrimSpace(os.Getenv("HWM_WOL_BROADCAST"))
	if raw == "" {
		return "255.255.255.255:9"
	}
	if _, _, err := net.SplitHostPort(raw); err == nil {
		return raw
	}
	return net.JoinHostPort(raw, "9")
}

// Send 向本地各 IPv4 子网广播地址及目标地址发送魔法包。
// 注意：UDP 发送成功只表示广播已发出，主机是否真正开机必须由后续心跳上线确认。
func Send(mac net.HardwareAddr, target string) error {
	pkt, err := MagicPacket(mac)
	if err != nil {
		return err
	}
	if _, _, err := net.SplitHostPort(target); err != nil {
		return fmt.Errorf("WoL 目标地址不合法 %q: %w", target, err)
	}
	targets := []string{target}
	if ifaces, err := net.Interfaces(); err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagBroadcast == 0 {
				continue
			}
			addrs, err := iface.Addrs()
			if err != nil {
				continue
			}
			for _, addr := range addrs {
				ipnet, ok := addr.(*net.IPNet)
				if !ok {
					continue
				}
				ip4 := ipnet.IP.To4()
				mask := ipnet.Mask
				if ip4 == nil || len(mask) != 4 {
					continue
				}
				bcast := make(net.IP, 4)
				for i := 0; i < 4; i++ {
					bcast[i] = ip4[i] | ^mask[i]
				}
				_, port, _ := net.SplitHostPort(target)
				if port == "" {
					port = "9"
				}
				if portNum, err := strconv.Atoi(port); err == nil && portNum > 0 && portNum <= 65535 {
					addrStr := net.JoinHostPort(bcast.String(), port)
					if !contains(targets, addrStr) {
						targets = append(targets, addrStr)
					}
				}
			}
		}
	}
	var sent int
	var lastErr error
	for _, addr := range targets {
		conn, err := net.Dial("udp", addr)
		if err != nil {
			lastErr = err
			continue
		}
		_, err = conn.Write(pkt)
		_ = conn.Close()
		if err == nil {
			sent++
		} else {
			lastErr = err
		}
	}
	if sent == 0 {
		if lastErr != nil {
			return fmt.Errorf("所有广播目标发送失败: %w", lastErr)
		}
		return errors.New("没有可用的广播目标")
	}
	return nil
}

func contains(list []string, s string) bool {
	for _, item := range list {
		if item == s {
			return true
		}
	}
	return false
}
