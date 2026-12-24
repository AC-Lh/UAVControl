package main

import (
	"context"
	"crypto/tls"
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
	host := os.Getenv("HWM_DB_HOST")
	if host == "" {
		host = "127.0.0.1"
	}
	port := envInt("HWM_DB_PORT", 5432, 1, 65535)
	user := os.Getenv("HWM_DB_USER")
	if user == "" {
		user = "postgres"
	}
	dbname := os.Getenv("HWM_DB_NAME")
	if dbname == "" {
		dbname = "hwm"
	}
	password := os.Getenv("HWM_DB_PASSWORD")
	sslmode := os.Getenv("HWM_DB_SSLMODE")
	if sslmode == "" {
		sslmode = "disable"
	}
	parts := []string{
		fmt.Sprintf("host=%s", host), fmt.Sprintf("port=%d", port),
		fmt.Sprintf("user=%s", user), fmt.Sprintf("dbname=%s", dbname),
		fmt.Sprintf("sslmode=%s", sslmode),
	}
	if password != "" {
		parts = append(parts, fmt.Sprintf("password=%s", password))
	}
	return strings.Join(parts, " ")
}

func main() {
	envFile := os.Getenv("HWM_ENV_FILE")
	for i, arg := range os.Args {
		if arg == "--env-file" && i+1 < len(os.Args) {
			envFile = os.Args[i+1]
		}
	}
	loadEnvFile(envFile)

	var (
		host     = flag.String("host", envOrDefault("HWM_HOST", "127.0.0.1"), "listen host")
		port     = flag.Int("port", envInt("HWM_PORT", 18443, 1, 65535), "listen port")
		dsn      = flag.String("dsn", buildDSN(), "PostgreSQL DSN")
		tlsCert  = flag.String("tls-cert", os.Getenv("HWM_TLS_CERT"), "TLS certificate path")
		tlsKey   = flag.String("tls-key", os.Getenv("HWM_TLS_KEY"), "TLS key path")
		logFile  = flag.String("log-file", os.Getenv("HWM_LOG_FILE"), "log file path")
		logLevel = flag.String("log-level", envOrDefault("HWM_LOG_LEVEL", "INFO"), "log level")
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

	st, err := store.Open(*dsn)
	if err != nil {
		logger.Error("database open failed", "err", err)
		os.Exit(1)
	}
	defer st.Close()
	st.SessionTTL = time.Duration(envInt("HWM_SESSION_TTL_SEC", 12*3600, 300, 7*86400)) * time.Second

	cfg := server.Config{
		Host: *host, Port: *port, DSN: *dsn,
		TLSCert: *tlsCert, TLSKey: *tlsKey,
		MaxBodyBytes:   int64(envInt("HWM_MAX_BODY_BYTES", 2*1024*1024, 1024, 64*1024*1024)),
		RateLimit:      envInt("HWM_RATE_LIMIT_PER_MIN", 1200, 10, 1000000),
		LoginMaxFail:   envInt("HWM_LOGIN_MAX_FAIL", 10, 3, 1000),
		LoginLockSec:   envInt("HWM_LOGIN_LOCK_SEC", 300, 10, 86400),
		CORSOrigin:     os.Getenv("HWM_CORS_ORIGIN"),
		SessionTTL:     st.SessionTTL,
		TrustedProxies: splitList(os.Getenv("HWM_TRUSTED_PROXIES")),
	}
	srv := server.New(cfg, st, logger)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	server.RunBackground(ctx, srv)

	httpSrv := &http.Server{
		Addr:              fmt.Sprintf("%s:%d", *host, *port),
		Handler:           srv,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
		MaxHeaderBytes:    1 << 20,
	}
	scheme := "http"
	if (*tlsCert == "") != (*tlsKey == "") {
		fmt.Fprintln(os.Stderr, "[hwm-server] HWM_TLS_CERT 与 HWM_TLS_KEY 必须同时配置")
		os.Exit(2)
	}
	if *tlsCert != "" && *tlsKey != "" {
		httpSrv.TLSConfig = &tls.Config{MinVersion: tls.VersionTLS12}
		srv.SetTLS(true)
		scheme = "https"
	} else if !envBool("HWM_ALLOW_PLAINTEXT", false) && !isLoopbackHost(*host) {
		// 2026-12-23 审查：管理面默认拒绝在非回环地址上明文 HTTP
		fmt.Fprintf(os.Stderr, "[hwm-server] 拒绝以明文 HTTP 监听非回环地址 %s：请配置 HWM_TLS_CERT/HWM_TLS_KEY，或显式设置 HWM_ALLOW_PLAINTEXT=1（不推荐）\n", *host)
		os.Exit(2)
	} else if *tlsCert == "" {
		logger.Warn("plaintext HTTP enabled without TLS", "host", *host)
	}

	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
		<-sigCh
		logger.Info("shutdown signal received")
		cancel()
		shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer shutdownCancel()
		_ = httpSrv.Shutdown(shutdownCtx)
	}()

	logger.Info("server started", "scheme", scheme, "addr", httpSrv.Addr, "version", server.Version)
	fmt.Printf("[hwm-server] listening %s://%s  version=%s\n", scheme, httpSrv.Addr, server.Version)
	var serveErr error
	if scheme == "https" {
		serveErr = httpSrv.ListenAndServeTLS(*tlsCert, *tlsKey)
	} else {
		serveErr = httpSrv.ListenAndServe()
	}
	if serveErr != nil && serveErr != http.ErrServerClosed {
		logger.Error("server stopped with error", "err", serveErr)
		os.Exit(1)
	}
	logger.Info("server stopped")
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
