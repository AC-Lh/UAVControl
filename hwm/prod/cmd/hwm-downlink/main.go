// hwm-downlink 工作机下行通道控制工具：记录并查询下行视频/数据通道状态。
// 真实业务可在策略中通过 start_command / stop_command 替换为推流或数据发送程序。
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type channelState struct {
	Running   bool           `json:"running"`
	Config    map[string]any `json:"config,omitempty"`
	StartedAt string         `json:"started_at,omitempty"`
	UpdatedAt string         `json:"updated_at"`
}

type stateFile struct {
	Video channelState `json:"video"`
	Data  channelState `json:"data"`
}

func defaultStatePath() string {
	if p := strings.TrimSpace(os.Getenv("HWM_DOWNLINK_STATE")); p != "" {
		return p
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return "hwm-downlink-state.json"
	}
	return filepath.Join(home, ".hwm-downlink", "state.json")
}

func loadState(path string) stateFile {
	var st stateFile
	if b, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(b, &st)
	}
	return st
}

func saveState(path string, st stateFile) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	b, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func main() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "usage: hwm-downlink <video|data> <start|stop|restart|status> [--protocol ...] [--state file]")
		os.Exit(2)
	}
	channel := strings.ToLower(os.Args[1])
	action := strings.ToLower(os.Args[2])
	if channel != "video" && channel != "data" {
		fmt.Fprintf(os.Stderr, "unknown channel: %s (want video or data)\n", channel)
		os.Exit(2)
	}
	switch action {
	case "start", "stop", "restart", "status":
	default:
		fmt.Fprintf(os.Stderr, "unknown action: %s (want start/stop/restart/status)\n", action)
		os.Exit(2)
	}

	defaultProto := "udp"
	if channel == "data" {
		defaultProto = "tcp"
	}
	fs := flag.NewFlagSet("hwm-downlink", flag.ContinueOnError)
	protocol := fs.String("protocol", defaultProto, "transport protocol")
	host := fs.String("host", "0.0.0.0", "bind host")
	port := fs.Int("port", 0, "bind port")
	path := fs.String("path", "", "stream path")
	codec := fs.String("codec", "", "video codec")
	bitrate := fs.Int("bitrate", 0, "video bitrate kbps")
	fps := fs.Int("fps", 0, "video fps")
	interval := fs.Int("interval", 0, "data interval ms")
	statePath := fs.String("state", defaultStatePath(), "state file")
	if err := fs.Parse(os.Args[3:]); err != nil {
		os.Exit(2)
	}

	cfg := map[string]any{"protocol": *protocol, "host": *host}
	if *port > 0 {
		cfg["port"] = *port
	}
	if *path != "" {
		cfg["path"] = *path
	}
	if channel == "video" {
		if *codec != "" {
			cfg["codec"] = *codec
		}
		if *bitrate > 0 {
			cfg["bitrate_kbps"] = *bitrate
		}
		if *fps > 0 {
			cfg["fps"] = *fps
		}
	} else if *interval > 0 {
		cfg["interval_ms"] = *interval
	}

	st := loadState(*statePath)
	now := time.Now().Format(time.RFC3339)
	var cur *channelState
	if channel == "video" {
		cur = &st.Video
	} else {
		cur = &st.Data
	}
	switch action {
	case "start", "restart":
		if action == "restart" || !cur.Running {
			cur.StartedAt = now
		}
		cur.Running = true
		cur.Config = cfg
		cur.UpdatedAt = now
		if err := saveState(*statePath, st); err != nil {
			fmt.Fprintf(os.Stderr, "save state: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("%s downlink %s: %s\n", channel, action, describeConfig(channel, cfg))
	case "stop":
		cur.Running = false
		cur.StartedAt = ""
		cur.UpdatedAt = now
		if err := saveState(*statePath, st); err != nil {
			fmt.Fprintf(os.Stderr, "save state: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("%s downlink stopped\n", channel)
	case "status":
		if !cur.Running {
			fmt.Printf("%s downlink: stopped\n", channel)
			return
		}
		fmt.Printf("%s downlink: running (%s)\n", channel, describeConfig(channel, cur.Config))
		fmt.Printf("started_at: %s\n", cur.StartedAt)
	}
}

func describeConfig(channel string, cfg map[string]any) string {
	protocol, _ := cfg["protocol"].(string)
	host, _ := cfg["host"].(string)
	path, _ := cfg["path"].(string)
	port := intVal(cfg["port"])
	if channel == "video" {
		codec, _ := cfg["codec"].(string)
		return fmt.Sprintf("%s://%s:%d%s codec=%s bitrate=%dkbps fps=%d",
			protocol, host, port, path, codec, intVal(cfg["bitrate_kbps"]), intVal(cfg["fps"]))
	}
	return fmt.Sprintf("%s://%s:%d%s interval=%dms", protocol, host, port, path, intVal(cfg["interval_ms"]))
}

func intVal(v any) int {
	switch n := v.(type) {
	case int:
		return n
	case float64:
		return int(n)
	default:
		return 0
	}
}
