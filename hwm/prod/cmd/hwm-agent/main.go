package main

import (
	"bytes"
	"context"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"

	"golang.org/x/text/encoding/simplifiedchinese"

	"hwm/internal/agent"
)

type stringList []string

func (s *stringList) String() string { return strings.Join(*s, ",") }
func (s *stringList) Set(v string) error {
	for _, p := range strings.Split(v, string(os.PathListSeparator)) {
		p = strings.TrimSpace(p)
		if p != "" {
			*s = append(*s, p)
		}
	}
	return nil
}

func envOr(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

func loadEnvFile(path string) {
	if path == "" {
		return
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return
	}
	for _, line := range strings.Split(decodeEnvText(data), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.SplitN(line, "=", 2)
		if len(parts) != 2 {
			continue
		}
		key := strings.TrimSpace(parts[0])
		val := strings.Trim(strings.TrimSpace(parts[1]), `"'`)
		if key != "" {
			if _, exists := os.LookupEnv(key); !exists {
				_ = os.Setenv(key, val)
			}
		}
	}
}

// decodeEnvText 兼容不同来源的配置文件编码：UTF-8（含 BOM）直接使用；
// 否则按 GBK 解码（中文 Windows 记事本、Inno Setup 安装器的 ANSI 输出）。
func decodeEnvText(data []byte) string {
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})
	if utf8.Valid(data) {
		return string(data)
	}
	if dec, err := simplifiedchinese.GBK.NewDecoder().Bytes(data); err == nil {
		return string(dec)
	}
	return string(data)
}

func main() {
	envFile := os.Getenv("HWM_ENV_FILE")
	for i, arg := range os.Args {
		if arg == "--env-file" && i+1 < len(os.Args) {
			envFile = os.Args[i+1]
		}
	}
	loadEnvFile(envFile)
	var roots stringList
	if envRoots := os.Getenv("HWM_ALLOWED_ROOTS"); envRoots != "" {
		_ = roots.Set(envRoots)
	}
	_ = flag.String("env-file", envFile, "env file path")
	server := flag.String("server", envOr("HWM_SERVER", "https://127.0.0.1:18443"), "server base URL (https)")
	token := flag.String("token", os.Getenv("HWM_AGENT_TOKEN"), "enrollment token")
	name := flag.String("name", os.Getenv("HWM_AGENT_NAME"), "node name")
	nodeType := flag.String("type", envOr("HWM_AGENT_TYPE", "host"), "host or workstation")
	group := flag.String("group", envOr("HWM_AGENT_GROUP", "未分组"), "node group")
	labels := flag.String("labels", os.Getenv("HWM_AGENT_LABELS"), "node labels")
	version := flag.String("version", "0.3.0", "agent version")
	interval := flag.Duration("interval", 2*time.Second, "heartbeat interval")
	dataDir := flag.String("data-dir", envOr("HWM_AGENT_DATA_DIR", filepath.Join(homeDir(), ".hwm-agent")), "data directory")
	caCert := flag.String("ca-cert", os.Getenv("HWM_CA_CERT"), "CA certificate path")
	logFile := flag.String("log-file", os.Getenv("HWM_AGENT_LOG"), "log file path")
	logLevel := flag.String("log-level", envOr("HWM_LOG_LEVEL", "INFO"), "log level")
	noTray := flag.Bool("no-tray", false, "run as background process without system tray (Windows)")
	flag.Var(&roots, "allowed-root", "allowed config root (repeatable)")
	flag.Parse()

	if *name == "" {
		fmt.Fprintln(os.Stderr, "--name 或 HWM_AGENT_NAME 必填")
		os.Exit(2)
	}
	if *nodeType != "host" && *nodeType != "workstation" {
		fmt.Fprintln(os.Stderr, "--type 必须是 host 或 workstation")
		os.Exit(2)
	}
	if len(roots) == 0 {
		roots = append(roots, filepath.Join(*dataDir, "files"))
	}

	useTray := runtime.GOOS == "windows" && !*noTray
	if *logFile == "" && useTray {
		if absData, err := filepath.Abs(*dataDir); err == nil {
			*logFile = filepath.Join(absData, "logs", "hwm-agent.log")
		}
	}

	var out *os.File = os.Stderr
	if *logFile != "" {
		_ = os.MkdirAll(filepath.Dir(*logFile), 0o755)
		if f, err := os.OpenFile(*logFile, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o640); err == nil {
			out = f
			defer f.Close()
		}
	}
	level := slog.LevelInfo
	if strings.EqualFold(*logLevel, "DEBUG") {
		level = slog.LevelDebug
	}
	logger := slog.New(slog.NewJSONHandler(out, &slog.HandlerOptions{Level: level}))
	slog.SetDefault(logger)

	ag, err := agent.New(agent.Config{
		Server: *server, Token: *token, Name: *name, Type: *nodeType,
		Group: *group, Labels: *labels, Version: *version,
		DataDir: *dataDir, AllowedRoots: roots, CACert: *caCert,
		Interval: *interval, LogFile: *logFile, LogLevel: *logLevel,
	}, logger)
	if err != nil {
		logger.Error("agent init failed", "err", err)
		os.Exit(1)
	}
	if useTray {
		if err := runTray(ag, trayOptions{LogFile: *logFile, DataDir: *dataDir}); err != nil {
			logger.Error("agent tray stopped with error", "err", err)
			os.Exit(1)
		}
		return
	}
	if err := runAgentDirect(ag); err != nil {
		logger.Error("agent stopped with error", "err", err)
		os.Exit(1)
	}
}

func runAgentDirect(ag *agent.Agent) error {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
		<-sigCh
		logger := slog.Default()
		logger.Info("shutdown signal received")
		cancel()
	}()
	return ag.Run(ctx)
}

func homeDir() string {
	if h, err := os.UserHomeDir(); err == nil {
		return h
	}
	return "."
}
