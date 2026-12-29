package main

import (
	"context"
	"crypto/tls"
	"database/sql"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"hwm/internal/server"
	"hwm/internal/store"
)

type rotatingWriter struct {
	mu       sync.Mutex
	path     string
	maxBytes int64
	backups  int
	file     *os.File
	size     int64
}

func newRotatingWriter(path string, maxBytes int64, backups int) (*rotatingWriter, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o640)
	if err != nil {
		return nil, err
	}
	st, _ := f.Stat()
	size := int64(0)
	if st != nil {
		size = st.Size()
	}
	return &rotatingWriter{path: path, maxBytes: maxBytes, backups: backups, file: f, size: size}, nil
}

func (w *rotatingWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.size+int64(len(p)) > w.maxBytes {
		w.file.Close()
		for i := w.backups; i >= 1; i-- {
			src := w.path
			if i > 1 {
				src = fmt.Sprintf("%s.%d", w.path, i-1)
			}
			dst := fmt.Sprintf("%s.%d", w.path, i)
			_ = os.Rename(src, dst)
		}
		f, err := os.OpenFile(w.path, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o640)
		if err != nil {
			return 0, err
		}
		w.file = f
		w.size = 0
	}
	n, err := w.file.Write(p)
	w.size += int64(n)
	return n, err
}

func (w *rotatingWriter) Close() error { return w.file.Close() }

func loadEnvFile(path string) {
	if path == "" {
		return
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return
	}
	for _, line := range strings.Split(string(data), "\n") {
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

func envInt(name string, def, lo, hi int) int {
	raw := os.Getenv(name)
	if raw == "" {
		return def
	}
	n, err := strconv.Atoi(raw)
	if err != nil {
		return def
	}
	if n < lo {
		n = lo
	}
	if hi > 0 && n > hi {
		n = hi
	}
	return n
}

func envBool(name string, def bool) bool {
	raw := strings.ToLower(strings.TrimSpace(os.Getenv(name)))
	if raw == "" {
		return def
	}
	return raw == "1" || raw == "true" || raw == "yes" || raw == "on"
}

func buildDSN() string {
	if dsn := os.Getenv("HWM_DATABASE_URL"); dsn != "" {
		return dsn
	}
	if dsn := os.Getenv("HWM_DSN"); dsn != "" {
		return dsn
	}
	if f := os.Getenv("HWM_DB_FILE"); f != "" {
		return f
	}
	return "hwm.db"
}

func main() {
	envFile := os.Getenv("HWM_ENV_FILE")
	for i, arg := range os.Args {
		if arg == "--env-file" && i+1 < len(os.Args) {
			envFile = os.Args[i+1]
		}
	}
	loadEnvFile(envFile)

	// 占位注册：--env-file 的实际加载发生在上方（flag 解析之前）。
	// 若不注册，flag.Parse 会因未知参数直接报错退出（exit 2）。
	_ = flag.String("env-file", "", "env file path (also HWM_ENV_FILE)")

	var (
		host      = flag.String("host", envOrDefault("HWM_HOST", "127.0.0.1"), "Agent 接口监听地址")
		port      = flag.Int("port", envInt("HWM_PORT", 18443, 1, 65535), "Agent 接口监听端口")
		mgmtHost  = flag.String("mgmt-host", envOrDefault("HWM_MGMT_HOST", "127.0.0.1"), "管理口监听地址（默认仅本机）")
		mgmtPort  = flag.Int("mgmt-port", envInt("HWM_MGMT_PORT", 18444, 1, 65535), "管理口监听端口")
		dsn       = flag.String("dsn", buildDSN(), "SQLite 数据库文件路径")
		tlsCert   = flag.String("tls-cert", os.Getenv("HWM_TLS_CERT"), "TLS certificate path")
		tlsKey    = flag.String("tls-key", os.Getenv("HWM_TLS_KEY"), "TLS key path")
		logFile   = flag.String("log-file", os.Getenv("HWM_LOG_FILE"), "log file path")
		logLevel  = flag.String("log-level", envOrDefault("HWM_LOG_LEVEL", "INFO"), "log level")
		backupOut = flag.String("backup", "", "备份 SQLite 数据库到指定的新文件后退出（在线一致性备份）")
	)
	flag.Parse()

	var writers []io.Writer
	writers = append(writers, os.Stderr)
	if *logFile != "" {
		rw, err := newRotatingWriter(*logFile, 10*1024*1024, 5)
		if err != nil {
			fmt.Fprintf(os.Stderr, "open log file failed: %v\n", err)
			os.Exit(1)
		}
		defer rw.Close()
		writers = append(writers, rw)
	}
	level := slog.LevelInfo
	if strings.EqualFold(*logLevel, "DEBUG") {
		level = slog.LevelDebug
	}
	logger := slog.New(slog.NewJSONHandler(io.MultiWriter(writers...), &slog.HandlerOptions{Level: level}))
	slog.SetDefault(logger)

	mgmtToken := os.Getenv("HWM_MGMT_TOKEN")
	if (*tlsCert == "") != (*tlsKey == "") {
		fmt.Fprintln(os.Stderr, "[hwm-server] HWM_TLS_CERT 与 HWM_TLS_KEY 必须同时配置")
		os.Exit(2)
	}
	agentTLS := *tlsCert != "" && *tlsKey != ""
	// 本机回环管理口无需加密；非回环管理口才复用同一证书启用 TLS。
	mgmtUseTLS := agentTLS && !isLoopbackHost(*mgmtHost)
	if !agentTLS && !envBool("HWM_ALLOW_PLAINTEXT", false) && !isLoopbackHost(*host) {
		fmt.Fprintf(os.Stderr, "[hwm-server] 拒绝以明文 HTTP 在 Agent 口监听非回环地址 %s：请配置 TLS，或显式设置 HWM_ALLOW_PLAINTEXT=1（仅限可信内网调试）\n", *host)
		os.Exit(2)
	}
	if !isLoopbackHost(*mgmtHost) {
		if mgmtToken == "" {
			fmt.Fprintf(os.Stderr, "[hwm-server] 管理口监听非回环地址 %s 时必须设置 HWM_MGMT_TOKEN（防止无鉴权管理面暴露到网络）\n", *mgmtHost)
			os.Exit(2)
		}
		if !mgmtUseTLS && !envBool("HWM_ALLOW_PLAINTEXT", false) {
			fmt.Fprintf(os.Stderr, "[hwm-server] 拒绝在非回环管理口使用明文 HTTP：请配置 TLS（HWM_TLS_CERT/HWM_TLS_KEY）\n")
			os.Exit(2)
		}
	}
	// 生产模式（非回环监听或显式 HWM_PROD=1）必须配置审计链 HMAC 密钥，
	// 否则持有数据库文件者可重算整条无密钥 SHA-256 审计链，破坏不可抵赖性。
	if (envBool("HWM_PROD", false) || !isLoopbackHost(*host) || !isLoopbackHost(*mgmtHost)) &&
		strings.TrimSpace(os.Getenv("HWM_AUDIT_HMAC_KEY")) == "" {
		fmt.Fprintln(os.Stderr, "[hwm-server] 生产模式必须设置 HWM_AUDIT_HMAC_KEY（由 install-server 脚本自动生成，勿随意变更）")
		os.Exit(2)
	}

	st, err := store.Open(*dsn)
	if err != nil {
		logger.Error("database open failed", "err", err)
		os.Exit(1)
	}
	defer st.Close()

	if *backupOut != "" {
		if err := backupSQLite(st.DB, *backupOut); err != nil {
			logger.Error("backup failed", "err", err)
			fmt.Fprintf(os.Stderr, "[hwm-server] 备份失败: %v\n", err)
			os.Exit(1)
		}
		_ = st.Close()
		return
	}

	prodMode := envBool("HWM_PROD", false) || !isLoopbackHost(*host) || !isLoopbackHost(*mgmtHost)
	authMode := strings.ToLower(strings.TrimSpace(os.Getenv("HWM_AUTH_MODE")))
	if authMode == "" || authMode == "auto" {
		if prodMode {
			authMode = "required"
		} else {
			authMode = "optional"
		}
	}
	if authMode != "required" && authMode != "optional" {
		fmt.Fprintln(os.Stderr, "[hwm-server] HWM_AUTH_MODE 仅支持 auto/required/optional")
		os.Exit(2)
	}
	adminPassword := os.Getenv("HWM_ADMIN_PASSWORD")
	if authMode == "required" || adminPassword != "" {
		created, initialPass, err := st.EnsureAdmin(adminPassword)
		if err != nil {
			logger.Error("ensure admin failed", "err", err)
			os.Exit(1)
		}
		if created {
			fmt.Printf("[hwm-server] 已创建初始管理员 admin，口令: %s（请立即登录后修改）\n", initialPass)
		}
	}

	cfg := server.Config{
		Host: *host, Port: *port, DSN: *dsn,
		TLSCert: *tlsCert, TLSKey: *tlsKey,
		MaxBodyBytes:   int64(envInt("HWM_MAX_BODY_BYTES", 2*1024*1024, 1024, 64*1024*1024)),
		RateLimit:      envInt("HWM_RATE_LIMIT_PER_MIN", 1200, 10, 1000000),
		CORSOrigin:     os.Getenv("HWM_CORS_ORIGIN"),
		TrustedProxies: splitList(os.Getenv("HWM_TRUSTED_PROXIES")),
		MgmtToken:      mgmtToken,
		AuthMode:       authMode,
		ArtifactDir:    os.Getenv("HWM_ARTIFACT_DIR"),
	}
	srv := server.New(cfg, st, logger)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	server.RunBackground(ctx, srv)
	if agentTLS {
		srv.SetTLS(true)
	}

	agentSrv := newHTTPServer(fmt.Sprintf("%s:%d", *host, *port), srv.AgentHandler(), agentTLS)
	mgmtSrv := newHTTPServer(fmt.Sprintf("%s:%d", *mgmtHost, *mgmtPort), srv.ManagementHandler(), mgmtUseTLS)

	shutdownBoth := func() {
		shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer shutdownCancel()
		_ = agentSrv.Shutdown(shutdownCtx)
		_ = mgmtSrv.Shutdown(shutdownCtx)
	}

	serveDone := make(chan error, 2)
	go func() {
		var err error
		if agentTLS {
			err = agentSrv.ListenAndServeTLS(*tlsCert, *tlsKey)
		} else {
			err = agentSrv.ListenAndServe()
		}
		serveDone <- err
	}()
	go func() {
		var err error
		if mgmtUseTLS {
			err = mgmtSrv.ListenAndServeTLS(*tlsCert, *tlsKey)
		} else {
			err = mgmtSrv.ListenAndServe()
		}
		serveDone <- err
	}()

	logger.Info("server started", "agent_addr", agentSrv.Addr, "agent_tls", agentTLS,
		"mgmt_addr", mgmtSrv.Addr, "mgmt_tls", mgmtUseTLS, "version", server.Version)
	fmt.Printf("[hwm-server] Agent 接口 %s://%s\n", schemeOf(agentTLS), agentSrv.Addr)
	fmt.Printf("[hwm-server] 管理接口 %s://%s\n", schemeOf(mgmtUseTLS), mgmtSrv.Addr)

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	select {
	case sig := <-sigCh:
		logger.Info("shutdown signal received", "signal", sig.String())
		cancel()
		shutdownBoth()
	case serveErr := <-serveDone:
		if serveErr != nil && serveErr != http.ErrServerClosed {
			logger.Error("listener stopped with error", "err", serveErr)
			cancel()
			shutdownBoth()
			os.Exit(1)
		}
	}
	logger.Info("server stopped")
}

// backupSQLite 使用 SQLite VACUUM INTO 生成一致性快照；目标文件必须不存在。
// 可在服务端正在运行时执行，无需停止服务或安装额外 sqlite3 工具。
func backupSQLite(db *sql.DB, dest string) error {
	abs, err := filepath.Abs(dest)
	if err != nil {
		return err
	}
	if _, err := os.Stat(abs); err == nil {
		return fmt.Errorf("备份目标文件已存在（VACUUM INTO 要求新文件）: %s", abs)
	} else if !os.IsNotExist(err) {
		return err
	}
	escaped := strings.ReplaceAll(abs, "'", "''")
	if _, err := db.Exec("VACUUM INTO '" + escaped + "'"); err != nil {
		return err
	}
	fmt.Printf("[hwm-server] 备份完成: %s\n", abs)
	return nil
}

func newHTTPServer(addr string, handler http.Handler, useTLS bool) *http.Server {
	s := &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    1 << 20,
	}
	if useTLS {
		s.TLSConfig = &tls.Config{MinVersion: tls.VersionTLS12}
	}
	return s
}

func schemeOf(useTLS bool) string {
	if useTLS {
		return "https"
	}
	return "http"
}

func isLoopbackHost(host string) bool {
	h := strings.ToLower(strings.TrimSpace(host))
	if h == "localhost" || h == "::1" || h == "[::1]" {
		return true
	}
	ip := net.ParseIP(h)
	return ip != nil && ip.IsLoopback()
}

func envOrDefault(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

func splitList(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
