package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/shirou/gopsutil/v4/disk"

	"hwm/internal/store"
)

const Version = "0.3.0"

type Config struct {
	Host           string
	Port           int
	DSN            string
	TLSCert        string
	TLSKey         string
	MaxBodyBytes   int64
	RateLimit      int
	LoginMaxFail   int
	LoginLockSec   int
	CORSOrigin     string
	SessionTTL     time.Duration
	TrustedProxies []string
}

type Server struct {
	cfg     Config
	store   *store.Store
	logger  *slog.Logger
	started time.Time

	mu             sync.Mutex
	rateBuckets    map[string][]time.Time
	loginFails     map[string][]time.Time
	loginLockUntil map[string]time.Time
	loginStreak    map[string]int
	metrics        map[string]float64
	metricsMutex   sync.Mutex
	tlsEnabled     bool
	trustedIPs     map[string]bool
	trustedNets    []*net.IPNet
}

func New(cfg Config, st *store.Store, logger *slog.Logger) *Server {
	if logger == nil {
		logger = slog.Default()
	}
	trustedIPs := map[string]bool{}
	var trustedNets []*net.IPNet
	for _, raw := range cfg.TrustedProxies {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			continue
		}
		if ip := net.ParseIP(raw); ip != nil {
			trustedIPs[ip.String()] = true
			continue
		}
		if _, network, err := net.ParseCIDR(raw); err == nil {
			trustedNets = append(trustedNets, network)
		}
	}
	return &Server{
		cfg: cfg, store: st, logger: logger, started: time.Now(),
		rateBuckets:    map[string][]time.Time{},
		loginFails:     map[string][]time.Time{},
		loginLockUntil: map[string]time.Time{},
		loginStreak:    map[string]int{},
		metrics:        map[string]float64{},
		trustedIPs:     trustedIPs,
		trustedNets:    trustedNets,
	}
}

func (s *Server) SetTLS(enabled bool) { s.tlsEnabled = enabled }

func (s *Server) bumpMetric(name string, delta float64) {
	s.metricsMutex.Lock()
	s.metrics[name] += delta
	s.metricsMutex.Unlock()
}

func (s *Server) metricsSnapshot() map[string]float64 {
	s.metricsMutex.Lock()
	defer s.metricsMutex.Unlock()
	out := make(map[string]float64, len(s.metrics))
	for k, v := range s.metrics {
		out[k] = v
	}
	return out
}

func (s *Server) clientIP(r *http.Request) string {
	host := r.RemoteAddr
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.Trim(host, "[]")
	if !s.isTrustedProxy(host) {
		return host
	}
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		parts := strings.Split(xff, ",")
		for i := len(parts) - 1; i >= 0; i-- {
			ip := strings.TrimSpace(parts[i])
			if ip == "" || net.ParseIP(ip) == nil {
				continue
			}
			if !s.isTrustedProxy(ip) {
				return ip
			}
		}
	}
	if real := strings.TrimSpace(r.Header.Get("X-Real-IP")); real != "" && net.ParseIP(real) != nil {
		return real
	}
	return host
}

func (s *Server) isTrustedProxy(ip string) bool {
	if len(s.cfg.TrustedProxies) == 0 {
		return false
	}
	parsed := net.ParseIP(ip)
	if parsed == nil {
		return false
	}
	if s.trustedIPs[parsed.String()] {
		return true
	}
	for _, network := range s.trustedNets {
		if network.Contains(parsed) {
			return true
		}
	}
	return false
}

func (s *Server) allowRequest(ip string) bool {
	return s.allowKey(ip, s.cfg.RateLimit)
}

func (s *Server) allowKey(key string, limit int) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	cutoff := now.Add(-time.Minute)
	bucket := s.rateBuckets[key]
	kept := bucket[:0]
	for _, t := range bucket {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	if len(kept) >= limit {
		s.rateBuckets[key] = kept
		return false
	}
	kept = append(kept, now)
	s.rateBuckets[key] = kept
	if len(s.rateBuckets) > 10000 {
		for k, v := range s.rateBuckets {
			if len(v) == 0 || v[len(v)-1].Before(cutoff) {
				delete(s.rateBuckets, k)
			}
		}
	}
	return true
}

func loginKeys(ip, username string) []string {
	u := strings.ToLower(strings.TrimSpace(username))
	keys := []string{ip + "|" + u}
	if u != "" {
		// 按用户名全局计数：反代/多 IP 轮换仍无法绕过，防单 IP 绕过锁定
		keys = append(keys, "u|"+u)
	}
	return keys
}

func (s *Server) loginFailLimit(key string) int {
	limit := s.cfg.LoginMaxFail
	if limit < 1 {
		limit = 10
	}
	if strings.HasPrefix(key, "u|") {
		// 全局用户名阈值放宽一倍，降低被恶意锁死管理员的 DoS 影响
		return limit * 2
	}
	return limit
}

func (s *Server) loginBackoffLocked(key string) time.Duration {
	base := s.cfg.LoginLockSec
	if base < 1 {
		base = 300
	}
	extra := s.loginStreak[key] - 1
	if extra < 0 {
		extra = 0
	}
	if extra > 4 {
		extra = 4 // 最多 16 倍，避免长期锁死
	}
	return time.Duration(base) * time.Second << extra
}

func (s *Server) loginLocked(ip, username string) bool {
	now := time.Now()
	cutoff := now.Add(-time.Duration(s.cfg.LoginLockSec) * time.Second)
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, key := range loginKeys(ip, username) {
		if until, ok := s.loginLockUntil[key]; ok {
			if now.Before(until) {
				return true
			}
			delete(s.loginLockUntil, key)
		}
		kept := s.loginFails[key][:0]
		for _, t := range s.loginFails[key] {
			if t.After(cutoff) {
				kept = append(kept, t)
			}
		}
		s.loginFails[key] = kept
		if len(kept) >= s.loginFailLimit(key) {
			s.loginStreak[key]++
			s.loginLockUntil[key] = now.Add(s.loginBackoffLocked(key))
			return true
		}
	}
	return false
}

func (s *Server) recordLoginFail(ip, username string) bool {
	now := time.Now()
	cutoff := now.Add(-time.Duration(s.cfg.LoginLockSec) * time.Second)
	s.mu.Lock()
	defer s.mu.Unlock()
	locked := false
	for _, key := range loginKeys(ip, username) {
		kept := []time.Time{}
		for _, t := range s.loginFails[key] {
			if t.After(cutoff) {
				kept = append(kept, t)
			}
		}
		kept = append(kept, now)
		s.loginFails[key] = kept
		if len(kept) >= s.loginFailLimit(key) {
			s.loginStreak[key]++
			s.loginLockUntil[key] = now.Add(s.loginBackoffLocked(key))
			locked = true
		}
	}
	return locked
}

func (s *Server) clearLoginFail(ip, username string) {
	s.mu.Lock()
	for _, key := range loginKeys(ip, username) {
		delete(s.loginFails, key)
		delete(s.loginLockUntil, key)
		delete(s.loginStreak, key)
	}
	s.mu.Unlock()
}

type statusWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusWriter) WriteHeader(code int) {
	w.status = code
	w.ResponseWriter.WriteHeader(code)
}

func (w *statusWriter) Write(b []byte) (int, error) {
	if w.status == 0 {
		w.status = 200
	}
	return w.ResponseWriter.Write(b)
}

func (s *Server) securityHeaders(w http.ResponseWriter, reqID string) {
	h := w.Header()
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("Cache-Control", "no-store")
	h.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
	h.Set("X-Request-Id", reqID)
	if s.cfg.CORSOrigin != "" {
		h.Set("Access-Control-Allow-Origin", s.cfg.CORSOrigin)
		h.Set("Access-Control-Allow-Headers", "Content-Type, Authorization, Idempotency-Key")
		h.Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
	}
}

func writeJSON(w http.ResponseWriter, status int, obj any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(obj)
}

func writeErr(w http.ResponseWriter, err error, reqID string) {
	var apiErr *store.APIError
	if errors.As(err, &apiErr) {
		writeJSON(w, apiErr.Status, map[string]any{"code": apiErr.Code, "message": apiErr.Message, "request_id": reqID})
		return
	}
	var conflict *store.ConflictError
	if errors.As(err, &conflict) {
		writeJSON(w, 409, map[string]any{"code": "VERSION_CONFLICT", "message": "策略版本冲突，请刷新后重试",
			"current": conflict.Current, "request_id": reqID})
		return
	}
	writeJSON(w, 500, map[string]any{"code": "INTERNAL", "message": "服务内部错误", "request_id": reqID})
}

func (s *Server) decodeBody(r *http.Request) (map[string]any, error) {
	r.Body = http.MaxBytesReader(nil, r.Body, s.cfg.MaxBodyBytes)
	dec := json.NewDecoder(r.Body)
	var body map[string]any
	if err := dec.Decode(&body); err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			return nil, store.Err(413, "PAYLOAD_TOO_LARGE", "请求体过大")
		}
		if errors.Is(err, io.EOF) {
			return map[string]any{}, nil
		}
		return nil, store.Err(400, "BAD_REQUEST", "请求体不是合法 JSON 对象")
	}
	if body == nil {
		return nil, store.Err(400, "BAD_REQUEST", "请求体必须是 JSON 对象")
	}
	return body, nil
}

func bearerToken(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if strings.HasPrefix(h, "Bearer ") {
		return strings.TrimSpace(h[7:])
	}
	return ""
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	reqID := fmt.Sprintf("%x", time.Now().UnixNano())[:16]
	sw := &statusWriter{ResponseWriter: w}
	s.securityHeaders(sw, reqID)
	if r.Method == http.MethodOptions {
		sw.WriteHeader(204)
		return
	}
	path := strings.TrimSuffix(r.URL.Path, "/")
	if path == "" {
		path = "/"
	}
	userName := ""
	defer func() {
		if rec := recover(); rec != nil {
			s.logger.Error("panic recovered", "request_id", reqID, "method", r.Method, "path", path, "panic", fmt.Sprint(rec))
			if sw.status == 0 {
				writeJSON(sw, 500, map[string]any{"code": "INTERNAL", "message": "服务内部错误", "request_id": reqID})
			}
		}
		status := sw.status
		if status == 0 {
			status = 200
		}
		s.bumpMetric("requests_total", 1)
		if status >= 400 {
			s.bumpMetric("requests_errors", 1)
		}
		s.logger.Info("http_request", "request_id", reqID, "method", r.Method, "path", path,
			"status", status, "duration_ms", math.Round(float64(time.Since(start).Microseconds())/10)/100,
			"client", s.clientIP(r), "user", userName)
	}()

	ip := s.clientIP(r)
	isAgentPath := strings.HasPrefix(path, "/api/v1/agent/")
	// 登录与注册使用独立低限额桶：防口令爆破与令牌枚举（H4/H14）
	if path == "/api/v1/auth/login" && r.Method == http.MethodPost {
		loginLimit := s.cfg.RateLimit / 10
		if loginLimit < 20 {
			loginLimit = 20
		}
		if !s.allowKey("login|"+ip, loginLimit) {
			s.bumpMetric("rate_limited", 1)
			writeJSON(sw, 429, map[string]any{"code": "RATE_LIMITED", "message": "登录请求过于频繁，请稍后重试", "request_id": reqID})
			return
		}
	}
	if path == "/api/v1/agent/enroll" {
		if !s.allowKey("enroll|"+ip, 30) {
			s.bumpMetric("rate_limited", 1)
			writeJSON(sw, 429, map[string]any{"code": "RATE_LIMITED", "message": "注册请求过于频繁，请稍后重试", "request_id": reqID})
			return
		}
	}
	if path != "/healthz" && path != "/readyz" && path != "/metrics" &&
		path != "/api/v1/auth/login" && path != "/api/v1/agent/enroll" &&
		!(isAgentPath && path != "/api/v1/agent/enroll") {
		if !s.allowRequest(ip) {
			s.bumpMetric("rate_limited", 1)
			writeJSON(sw, 429, map[string]any{"code": "RATE_LIMITED", "message": "请求过于频繁，请稍后重试", "request_id": reqID})
			return
		}
	}
	if path == "/healthz" || path == "/readyz" {
		s.handleHealth(sw, reqID)
		return
	}
	if path == "/metrics" && r.Method == http.MethodGet {
		s.handleMetrics(sw)
		return
	}
	if path == "/api/v1/auth/login" && r.Method == http.MethodPost {
		s.handleLogin(sw, r, ip, reqID)
		return
	}
	if strings.HasPrefix(path, "/api/v1/agent/") {
		if err := s.handleAgent(sw, r, path); err != nil {
			writeErr(sw, err, reqID)
		}
		return
	}
	user, err := s.store.Authenticate(bearerToken(r))
	if err != nil {
		s.logger.Error("auth lookup error", "err", err)
		writeErr(sw, store.Err(503, "DB_UNAVAILABLE", "数据库暂时不可用"), reqID)
		return
	}
	if user == nil {
		writeJSON(sw, 401, map[string]any{"code": "UNAUTHORIZED", "message": "未登录或会话已过期", "request_id": reqID})
		return
	}
	userName = fmt.Sprint(user["username"])
	role := fmt.Sprint(user["role"])
	isAdmin := role == "admin"
	canWrite := isAdmin || role == "operator"

	parts := strings.Split(strings.Trim(path, "/"), "/")

	if err := s.routeManagement(sw, r, path, parts, user, isAdmin, canWrite, reqID); err != nil {
		writeErr(sw, err, reqID)
	}
}

func (s *Server) handleHealth(w http.ResponseWriter, reqID string) {
	dbOK := s.store.DB.Ping() == nil
	diskFree := -1.0
	if usage, err := disk.Usage("."); err == nil {
		diskFree = math.Round(float64(usage.Free)/(1024*1024)*10) / 10
	}
	status := "ok"
	code := 200
	if !dbOK {
		status = "degraded"
		code = 503
	}
	writeJSON(w, code, map[string]any{
		"status": status, "version": Version, "db": dbOK,
		"disk_free_mb": diskFree, "uptime_sec": math.Round(time.Since(s.started).Seconds()*10) / 10,
		"tls": s.tlsEnabled, "request_id": reqID,
	})
}

func (s *Server) handleMetrics(w http.ResponseWriter) {
	counters := s.metricsSnapshot()
	summary, _ := s.store.MetricsSummary()
	lines := []string{
		"# HELP hwm_requests_total Total HTTP requests",
		"# TYPE hwm_requests_total counter",
		fmt.Sprintf("hwm_requests_total %.0f", counters["requests_total"]),
		fmt.Sprintf("hwm_request_errors_total %.0f", counters["requests_errors"]),
		fmt.Sprintf("hwm_auth_failures_total %.0f", counters["auth_failures"]),
		fmt.Sprintf("hwm_login_locked_total %.0f", counters["login_locked"]),
		fmt.Sprintf("hwm_rate_limited_total %.0f", counters["rate_limited"]),
		fmt.Sprintf("hwm_commands_created_total %.0f", counters["commands_created"]),
		fmt.Sprintf("hwm_configs_applied_total %.0f", counters["configs_applied"]),
		fmt.Sprintf("hwm_policy_updates_total %.0f", counters["policy_updates"]),
		fmt.Sprintf("hwm_nodes_online %.0f", summary["nodes_online"]),
		fmt.Sprintf("hwm_nodes_total %.0f", summary["nodes_total"]),
		fmt.Sprintf("hwm_alerts_firing %.0f", summary["alerts_firing"]),
		fmt.Sprintf("hwm_sessions_active %.0f", summary["sessions_active"]),
		fmt.Sprintf("hwm_audit_records %.0f", summary["audit_records"]),
		fmt.Sprintf("hwm_uptime_seconds %.1f", time.Since(s.started).Seconds()),
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	w.WriteHeader(200)
	_, _ = w.Write([]byte(strings.Join(lines, "\n") + "\n"))
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request, ip, reqID string) {
	body, err := s.decodeBody(r)
	if err != nil {
		writeErr(w, err, reqID)
		return
	}
	username := fmt.Sprint(body["username"])
	if s.loginLocked(ip, username) {
		s.bumpMetric("login_locked", 1)
		writeJSON(w, 429, map[string]any{"code": "LOGIN_LOCKED", "message": "登录失败次数过多，请稍后重试", "request_id": reqID})
		return
	}
	resp, err := s.store.Login(username, fmt.Sprint(body["password"]))
	if err != nil {
		s.bumpMetric("auth_failures", 1)
		if s.recordLoginFail(ip, username) {
			s.bumpMetric("login_locked", 1)
		}
		writeErr(w, err, reqID)
		return
	}
	s.clearLoginFail(ip, username)
	resp["request_id"] = reqID
	writeJSON(w, 200, resp)
}

func (s *Server) handleAgent(w http.ResponseWriter, r *http.Request, path string) error {
	if path == "/api/v1/agent/enroll" {
		if r.Method != http.MethodPost {
			return store.Err(405, "METHOD_NOT_ALLOWED", "方法不允许")
		}
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		resp, err := s.store.Enroll(body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	}
	// 除注册外，所有 Agent 接口必须携带节点专属 Agent 令牌
	node, err := s.store.AuthenticateAgent(bearerToken(r))
	if err != nil {
		return err
	}
	if node == nil {
		return store.Err(401, "AGENT_UNAUTHORIZED", "Agent 未认证或令牌无效")
	}
	authNodeID := fmt.Sprint(node["id"])
	agentLimit := s.cfg.RateLimit * 10
	if agentLimit < 6000 {
		agentLimit = 6000
	}
	if !s.allowKey("agent:"+authNodeID, agentLimit) {
		s.bumpMetric("rate_limited", 1)
		return store.Err(429, "RATE_LIMITED", "请求过于频繁，请稍后重试")
	}
	var body map[string]any
	if r.Method == http.MethodPost {
		body, err = s.decodeBody(r)
		if err != nil {
			return err
		}
		if nid, ok := body["node_id"]; ok && fmt.Sprint(nid) != "" && fmt.Sprint(nid) != authNodeID {
			return store.Err(403, "FORBIDDEN", "节点身份不匹配")
		}
		body["node_id"] = authNodeID
	}
	if path != "/api/v1/agent/heartbeat" {
		if st := fmt.Sprint(node["status"]); st == "pending" || st == "rejected" || st == "disabled" {
			return store.Err(403, "NODE_"+strings.ToUpper(st), "节点不可用")
		}
	}
	switch path {
	case "/api/v1/agent/heartbeat":
		resp, err := s.store.Heartbeat(body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/tasks":
		qid := r.URL.Query().Get("node_id")
		if qid != "" && qid != authNodeID {
			return store.Err(403, "FORBIDDEN", "节点身份不匹配")
		}
		resp, err := s.store.AgentTasks(authNodeID)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/command-output":
		resp, err := s.store.CommandOutput(authNodeID, body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/command-result":
		resp, err := s.store.CommandResult(authNodeID, body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/command-status":
		qid := r.URL.Query().Get("node_id")
		if qid != "" && qid != authNodeID {
			return store.Err(403, "FORBIDDEN", "节点身份不匹配")
		}
		resp, err := s.store.CommandStatus(r.URL.Query().Get("command_id"), authNodeID)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/service-state":
		resp, err := s.store.ServiceState(body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/task-result":
		resp, err := s.store.TaskResult(authNodeID, body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case "/api/v1/agent/config-report":
		resp, err := s.store.ConfigReport(body)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	default:
		return store.Err(404, "NOT_FOUND", "未知 Agent 接口")
	}
}

func (s *Server) routeManagement(w http.ResponseWriter, r *http.Request, path string, parts []string, user map[string]any, isAdmin, canWrite bool, reqID string) error {
	method := r.Method
	if method == http.MethodPost || method == http.MethodPut || method == http.MethodDelete {
		adminOnly := strings.HasPrefix(path, "/api/v1/users") ||
			strings.HasPrefix(path, "/api/v1/enrollment-tokens") ||
			(len(parts) == 5 && len(parts) >= 3 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "nodes" &&
				(parts[4] == "approve" || parts[4] == "reject" || parts[4] == "disable" || parts[4] == "enable")) ||
			(len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "nodes" && (method == "PUT" || method == "DELETE")) ||
			(len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "policies" && (method == "PUT" || method == "DELETE")) ||
			(len(parts) == 6 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "policies" && parts[5] == "rollback")
		if adminOnly && !isAdmin {
			return store.Err(403, "FORBIDDEN", "需要管理员权限")
		}
		if !canWrite && !isAdmin && !strings.HasPrefix(path, "/api/v1/auth/") {
			return store.Err(403, "FORBIDDEN", "只读角色禁止写操作")
		}
	}
	username := fmt.Sprint(user["username"])
	userID := user["id"]

	switch {
	case path == "/api/v1/auth/logout" && method == "POST":
		if err := s.store.Logout(bearerToken(r), username); err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"ok": true})
		return nil
	case path == "/api/v1/auth/me" && method == "GET":
		writeJSON(w, 200, map[string]any{"user": user})
		return nil
	case path == "/api/v1/auth/change-password" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		if err := s.store.ChangePassword(userID, username, fmt.Sprint(body["old_password"]), fmt.Sprint(body["new_password"])); err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"ok": true, "message": "口令已修改，请重新登录"})
		return nil
	case path == "/api/v1/system/version" && method == "GET":
		writeJSON(w, 200, map[string]any{"server_version": Version, "protocol_version": 1,
			"policy_schema_version": store.PolicySchemaVersion, "console_latest": Version})
		return nil
	case path == "/api/v1/overview" && method == "GET":
		resp, err := s.store.Overview()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/nodes" && method == "GET":
		resp, err := s.store.NodesList()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) >= 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "nodes":
		nodeID, _ := urlPathUnescape(parts[3])
		switch {
		case len(parts) == 4 && method == "GET":
			resp, err := s.store.NodeDetail(nodeID)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 5 && parts[4] == "policy" && method == "GET":
			resp, err := s.store.NodeEffectivePolicy(nodeID)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 5 && parts[4] == "managed-services" && method == "PUT":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			resp, err := s.store.ManagedServicesPut(nodeID, body, username)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 4 && method == "PUT":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			if err := s.store.NodeUpdate(nodeID, strVal(body["name"]), strVal(body["group"]), strVal(body["labels"]), username); err != nil {
				return err
			}
			writeJSON(w, 200, map[string]any{"ok": true})
			return nil
		case len(parts) == 4 && method == "DELETE":
			resp, err := s.store.NodeAction(nodeID, "delete", username)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 5 && method == "POST" && (parts[4] == "approve" || parts[4] == "reject" || parts[4] == "disable" || parts[4] == "enable"):
			resp, err := s.store.NodeAction(nodeID, parts[4], username)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 6 && method == "POST" && parts[4] == "services" && parts[5] == "reconcile":
			resp, err := s.store.ServiceReconcile(nodeID, username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 7 && method == "POST" && parts[4] == "services" && parts[6] == "action":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			svc, _ := urlPathUnescape(parts[5])
			resp, err := s.store.ServiceAction(nodeID, svc, strVal(body["action"]), username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 7 && method == "POST" && parts[4] == "processes" && parts[6] == "kill":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			pid, err := strconv.Atoi(parts[5])
			if err != nil {
				return store.Err(400, "BAD_PID", "pid 必须是整数")
			}
			force, _ := body["force"].(bool)
			resp, err := s.store.ProcessKill(nodeID, pid, force, username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 5 && method == "POST" && parts[4] == "configs":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			resp, err := s.store.ConfigApply(nodeID, body, username)
			if err != nil {
				return err
			}
			s.bumpMetric("configs_applied", 1)
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 6 && method == "POST" && parts[4] == "configs" && parts[5] == "read":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			resp, err := s.store.ConfigReadCreate(nodeID, body, username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		}
	case path == "/api/v1/commands" && method == "GET":
		limit, err := queryInt(r, "limit", 30)
		if err != nil {
			return err
		}
		if limit < 1 {
			limit = 1
		}
		if limit > 200 {
			limit = 200
		}
		resp, err := s.store.CommandsList(limit)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/commands" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		resp, status, err := s.store.CreateCommand(body, user, r.Header.Get("Idempotency-Key"))
		if err != nil {
			return err
		}
		s.bumpMetric("commands_created", 1)
		writeJSON(w, status, resp)
		return nil
	case len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "commands" && method == "GET":
		resp, err := s.store.CommandDetail(parts[3])
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "commands" && parts[4] == "cancel" && method == "POST":
		resp, err := s.store.CancelCommand(parts[3], username)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "tasks" && method == "GET":
		taskID, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil {
			return store.Err(400, "BAD_TASK_ID", "非法任务 ID")
		}
		resp, err := s.store.TaskGet(taskID)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/configs" && method == "GET":
		resp, err := s.store.ConfigsList(r.URL.Query().Get("node_id"))
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/configs/versions" && method == "GET":
		q := r.URL.Query()
		resp, err := s.store.ConfigVersions(q.Get("node_id"), q.Get("path"))
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/configs/rollback" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		nodeID, _ := body["node_id"].(string)
		cfgPath, _ := body["path"].(string)
		ver := intFromAny(body["version"])
		resp, err := s.store.ConfigRollback(nodeID, cfgPath, ver, username)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/service-profiles" && method == "GET":
		writeJSON(w, 200, map[string]any{"profiles": store.ServiceProfiles()})
		return nil
	case path == "/api/v1/policies" && method == "GET":
		resp, err := s.store.PoliciesGet()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "policies" && method == "PUT":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		scopeID, _ := urlPathUnescape(parts[4])
		resp, err := s.store.PolicyPut(parts[3], scopeID, body, username)
		if err != nil {
			return err
		}
		s.bumpMetric("policy_updates", 1)
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "policies" && method == "DELETE":
		scopeID, _ := urlPathUnescape(parts[4])
		resp, err := s.store.PolicyDelete(parts[3], scopeID, username)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 6 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "policies" && parts[5] == "rollback" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		ver := intFromAny(body["version"])
		if ver <= 0 {
			return store.Err(400, "BAD_REQUEST", "version 必须是整数")
		}
		scopeID, _ := urlPathUnescape(parts[4])
		resp, err := s.store.PolicyRollback(parts[3], scopeID, ver, username)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/audit-logs" && method == "GET":
		limit, err := queryInt(r, "limit", 100)
		if err != nil {
			return err
		}
		if limit < 1 {
			limit = 1
		}
		if limit > 500 {
			limit = 500
		}
		resp, err := s.store.AuditList(limit)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/audit-logs/verify" && method == "GET":
		resp, err := s.store.VerifyAudit()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/audit-logs/anchors" && method == "GET":
		resp, err := s.store.AuditAnchors(50)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/audit-logs/export" && method == "GET":
		format := r.URL.Query().Get("format")
		if format != "json" {
			format = "csv"
		}
		ctype, text, err := s.store.AuditExport(format)
		if err != nil {
			return err
		}
		w.Header().Set("Content-Type", ctype)
		w.Header().Set("Content-Disposition", `attachment; filename="hwm-audit.`+format+`"`)
		w.WriteHeader(200)
		_, _ = w.Write([]byte(text))
		return nil
	case path == "/api/v1/alerts" && method == "GET":
		resp, err := s.store.AlertsList()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "alerts" && parts[4] == "ack" && method == "POST":
		resp, err := s.store.AlertAck(parts[3], username)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/enrollment-tokens" && method == "GET":
		resp, err := s.store.TokenList()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/enrollment-tokens" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		auto, _ := body["auto_approve"].(bool)
		resp, err := s.store.TokenCreate(strVal(body["group"]), strVal(body["node_type"]), strVal(body["note"]),
			intFromAny(body["ttl_minutes"]), auto, username)
		if err != nil {
			return err
		}
		writeJSON(w, 201, resp)
		return nil
	case len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "enrollment-tokens" && method == "DELETE":
		if err := s.store.TokenRevoke(parts[3], username); err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"ok": true})
		return nil
	case path == "/api/v1/users" && method == "GET":
		resp, err := s.store.UsersList()
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/users" && method == "POST":
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		resp, err := s.store.UserCreate(strVal(body["username"]), strVal(body["password"]), strVal(body["role"]), username)
		if err != nil {
			return err
		}
		writeJSON(w, 201, resp)
		return nil
	case len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "users" && method == "PUT":
		uid, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil {
			return store.Err(400, "BAD_ID", "用户 id 必须是整数")
		}
		body, err := s.decodeBody(r)
		if err != nil {
			return err
		}
		if err := s.store.UserUpdate(uid, strVal(body["role"]), strVal(body["status"]), strVal(body["password"]), username); err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"ok": true})
		return nil
	case len(parts) == 4 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "users" && method == "DELETE":
		uid, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil {
			return store.Err(400, "BAD_ID", "用户 id 必须是整数")
		}
		if err := s.store.UserDelete(uid, userID, username); err != nil {
			return err
		}
		writeJSON(w, 200, map[string]any{"ok": true})
		return nil
	}
	return store.Err(404, "NOT_FOUND", "接口不存在")
}

func queryInt(r *http.Request, key string, def int) (int, error) {
	raw := r.URL.Query().Get(key)
	if raw == "" {
		return def, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil {
		return 0, store.Err(400, "BAD_REQUEST", key+" 必须是整数")
	}
	return n, nil
}

func intFromAny(v any) int {
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	case int64:
		return int(n)
	case string:
		i, _ := strconv.Atoi(n)
		return i
	default:
		return 0
	}
}

func strVal(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

func urlPathUnescape(s string) (string, error) {
	if !strings.Contains(s, "%") {
		return s, nil
	}
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] == '%' && i+2 < len(s) {
			if v, err := strconv.ParseUint(s[i+1:i+3], 16, 8); err == nil {
				b.WriteByte(byte(v))
				i += 2
				continue
			}
		}
		b.WriteByte(s[i])
	}
	return b.String(), nil
}

func RunBackground(ctx context.Context, s *Server) {
	go func() {
		ticker := time.NewTicker(1500 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				s.store.OfflineWatchdog()
			}
		}
	}()
	go func() {
		ticker := time.NewTicker(time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if err := s.store.WriteAnchor(); err != nil {
					s.logger.Error("audit anchor failed", "err", err)
				}
			}
		}
	}()
}

func LoggerFromEnv() *slog.Logger {
	level := slog.LevelInfo
	if strings.EqualFold(os.Getenv("HWM_LOG_LEVEL"), "DEBUG") {
		level = slog.LevelDebug
	}
	return slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
}
