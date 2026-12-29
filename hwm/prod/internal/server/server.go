package server

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/shirou/gopsutil/v4/disk"

	"hwm/console-web"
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
	CORSOrigin     string
	TrustedProxies []string
	// MgmtToken 非空时管理口要求 Bearer 令牌；留空则仅限本机回环免登录使用。
	MgmtToken string
	// AuthMode: "optional"（默认，兼容本机免登录）或 "required"（强制用户会话与权限点校验）。
	AuthMode string
	// ArtifactDir 是管理端上传制品（挂载程序 exe）的本地存储目录；为空时取数据库同级的 artifacts 目录。
	ArtifactDir string
}

type Server struct {
	cfg     Config
	store   *store.Store
	logger  *slog.Logger
	started time.Time

	mu           sync.Mutex
	rateBuckets  map[string][]time.Time
	metrics      map[string]float64
	metricsMutex sync.Mutex
	tlsEnabled   bool
	trustedIPs   map[string]bool
	trustedNets  []*net.IPNet
}

func New(cfg Config, st *store.Store, logger *slog.Logger) *Server {
	if logger == nil {
		logger = slog.Default()
	}
	if strings.TrimSpace(cfg.ArtifactDir) == "" {
		dir := "."
		if cfg.DSN != "" {
			if d := filepath.Dir(cfg.DSN); d != "" {
				dir = d
			}
		}
		cfg.ArtifactDir = filepath.Join(dir, "artifacts")
	}
	_ = os.MkdirAll(cfg.ArtifactDir, 0o750)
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
		rateBuckets: map[string][]time.Time{},
		metrics:     map[string]float64{},
		trustedIPs:  trustedIPs,
		trustedNets: trustedNets,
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
	slog.Error("request failed", "request_id", reqID, "err", err)
	writeJSON(w, 500, map[string]any{"code": "INTERNAL", "message": "服务内部错误", "error": err.Error(), "request_id": reqID})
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

// 监听模式：ServeHTTP 按路径分发（兼容单端口测试），ManagementHandler / AgentHandler 用于双端口监听。
type serveMode int

const (
	modeAuto serveMode = iota
	modeManagement
	modeAgent
)

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.serve(w, r, modeAuto)
}

func (s *Server) ManagementHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { s.serve(w, r, modeManagement) })
}

func (s *Server) AgentHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { s.serve(w, r, modeAgent) })
}

func (s *Server) serve(w http.ResponseWriter, r *http.Request, mode serveMode) {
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
				writeJSON(sw, 500, map[string]any{"code": "INTERNAL", "message": "服务内部错误", "error": fmt.Sprint(rec), "request_id": reqID})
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
	if path == "/api/v1/agent/enroll" {
		if !s.allowKey("enroll|"+ip, 30) {
			s.bumpMetric("rate_limited", 1)
			writeJSON(sw, 429, map[string]any{"code": "RATE_LIMITED", "message": "注册请求过于频繁，请稍后重试", "request_id": reqID})
			return
		}
	}
	if path != "/healthz" && path != "/readyz" && path != "/metrics" &&
		path != "/api/v1/agent/enroll" &&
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
	// 端口隔离：Agent 口只提供 /api/v1/agent/* 与健康检查；管理口不提供 /api/v1/agent/*。
	if mode == modeAgent {
		if !isAgentPath {
			writeJSON(sw, 404, map[string]any{"code": "NOT_FOUND", "message": "该端口不提供此接口", "request_id": reqID})
			return
		}
		if err := s.handleAgent(sw, r, path); err != nil {
			writeErr(sw, err, reqID)
		}
		return
	}
	if isAgentPath {
		if mode == modeManagement {
			writeJSON(sw, 404, map[string]any{"code": "NOT_FOUND", "message": "该端口不提供 Agent 接口", "request_id": reqID})
			return
		}
		if err := s.handleAgent(sw, r, path); err != nil {
			writeErr(sw, err, reqID)
		}
		return
	}
	// 管理口内嵌 Web 管理端（console-web）：静态页面免令牌直接提供，页面内的 /api/v1 调用仍按原有鉴权与权限点校验。
	if mode != modeAgent && !strings.HasPrefix(path, "/api/") && path != "/metrics" &&
		(r.Method == http.MethodGet || r.Method == http.MethodHead) {
		consoleweb.Handler().ServeHTTP(sw, r)
		return
	}
	if s.cfg.MgmtToken != "" && path != "/api/v1/auth/login" {
		got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if got == r.Header.Get("Authorization") || subtle.ConstantTimeCompare([]byte(got), []byte(s.cfg.MgmtToken)) != 1 {
			// required 模式下，有效的用户会话令牌可替代共享管理令牌
			sessionOK := false
			if s.cfg.AuthMode == "required" {
				if u, err := s.store.ValidateSession(got); err == nil && u != nil {
					sessionOK = true
				}
			}
			if !sessionOK {
				writeJSON(sw, 401, map[string]any{"code": "MGMT_UNAUTHORIZED", "message": "管理接口令牌无效", "request_id": reqID})
				return
			}
		}
	}
	// /metrics 含节点/请求/审计计数，与管理口共享令牌保护；管理口仅绑回环时仍免登录。
	if path == "/metrics" && r.Method == http.MethodGet {
		s.handleMetrics(sw)
		return
	}
	if !s.authenticateManagement(sw, r, path) {
		return
	}
	userName = principalFromContext(r.Context()).Username

	parts := strings.Split(strings.Trim(path, "/"), "/")

	if err := s.routeManagement(sw, r, path, parts, reqID); err != nil {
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
		fmt.Sprintf("hwm_rate_limited_total %.0f", counters["rate_limited"]),
		fmt.Sprintf("hwm_commands_created_total %.0f", counters["commands_created"]),
		fmt.Sprintf("hwm_configs_applied_total %.0f", counters["configs_applied"]),
		fmt.Sprintf("hwm_policy_updates_total %.0f", counters["policy_updates"]),
		fmt.Sprintf("hwm_nodes_online %.0f", summary["nodes_online"]),
		fmt.Sprintf("hwm_nodes_total %.0f", summary["nodes_total"]),
		fmt.Sprintf("hwm_alerts_firing %.0f", summary["alerts_firing"]),
		fmt.Sprintf("hwm_audit_records %.0f", summary["audit_records"]),
		fmt.Sprintf("hwm_uptime_seconds %.1f", time.Since(s.started).Seconds()),
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	w.WriteHeader(200)
	_, _ = w.Write([]byte(strings.Join(lines, "\n") + "\n"))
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
		if strings.HasPrefix(path, "/api/v1/agent/artifacts/") && r.Method == http.MethodGet {
			sha := strings.TrimPrefix(path, "/api/v1/agent/artifacts/")
			if !isHexSHA256(sha) {
				return store.Err(400, "BAD_ARTIFACT", "非法制品摘要")
			}
			f, err := os.Open(filepath.Join(s.cfg.ArtifactDir, sha+".exe"))
			if err != nil {
				if os.IsNotExist(err) {
					return store.Err(404, "ARTIFACT_NOT_FOUND", "制品不存在")
				}
				return err
			}
			defer f.Close()
			if st, err := f.Stat(); err == nil {
				w.Header().Set("Content-Length", strconv.FormatInt(st.Size(), 10))
			}
			w.Header().Set("Content-Type", "application/octet-stream")
			w.WriteHeader(200)
			_, err = io.Copy(w, f)
			return err
		}
		return store.Err(404, "NOT_FOUND", "未知 Agent 接口")
	}
}

func (s *Server) routeManagement(w http.ResponseWriter, r *http.Request, path string, parts []string, reqID string) error {
	method := r.Method
	p := principalFromContext(r.Context())
	username := p.Username
	if handled, err := s.handleAuthAPI(w, r, path, p); handled {
		return err
	}
	if perm := requiredPermission(method, path); perm != "" && !p.Can(perm) {
		s.store.AuditBestEffort(username, "auth.denied", path, "denied", "need="+perm)
		return store.Err(403, "PERMISSION_DENIED", "权限不足: "+perm)
	}

	switch {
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
		case len(parts) == 6 && parts[4] == "programs" && parts[5] == "upload" && method == "POST":
			resp, err := s.handleProgramUpload(w, r, nodeID, username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 5 && parts[4] == "programs" && method == "GET":
			resp, err := s.store.NodeProgramsConfig(nodeID)
			if err != nil {
				return err
			}
			writeJSON(w, 200, map[string]any{
				"node_id": nodeID, "auto_reconcile": resp.AutoReconcile,
				"interval_sec": resp.IntervalSec, "manage": resp.Manage,
			})
			return nil
		case len(parts) == 5 && parts[4] == "programs" && method == "PUT":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			resp, err := s.store.ProgramsPut(nodeID, body, username)
			if err != nil {
				return err
			}
			writeJSON(w, 200, resp)
			return nil
		case len(parts) == 6 && parts[4] == "programs" && parts[5] == "reconcile" && method == "POST":
			resp, err := s.store.ProgramReconcile(nodeID, username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 7 && parts[4] == "programs" && parts[6] == "action" && method == "POST":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			progName, _ := urlPathUnescape(parts[5])
			resp, err := s.store.ProgramAction(nodeID, progName, strVal(body["action"]), username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
			return nil
		case len(parts) == 5 && parts[4] == "power-config" && method == "PUT":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			wolEnabled, _ := body["wol_enabled"].(bool)
			if err := s.store.NodePowerConfig(nodeID, strVal(body["mac"]), wolEnabled, username); err != nil {
				return err
			}
			writeJSON(w, 200, map[string]any{"ok": true})
			return nil
		case len(parts) == 5 && parts[4] == "power" && method == "POST":
			body, err := s.decodeBody(r)
			if err != nil {
				return err
			}
			resp, err := s.store.PowerAction(nodeID, strVal(body["action"]), username)
			if err != nil {
				return err
			}
			writeJSON(w, 202, resp)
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
			resp, err := s.store.ConfigApply(nodeID, body, username, p.Role == "admin")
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
		confirmDanger, _ := body["confirm_danger"].(bool)
		dangerConfirmed := p.Can("cmd.exec_danger") && confirmDanger
		resp, status, err := s.store.CreateCommandWithPolicy(body, map[string]any{"username": username}, r.Header.Get("Idempotency-Key"), dangerConfirmed)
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
	case path == "/api/v1/configs/versions/content" && method == "GET":
		q := r.URL.Query()
		ver, err := strconv.Atoi(q.Get("version"))
		if err != nil || ver < 1 {
			return store.Err(400, "BAD_VERSION", "version 必须是正整数")
		}
		resp, err := s.store.ConfigVersionGet(q.Get("node_id"), q.Get("path"), ver)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
		return nil
	case path == "/api/v1/configs/observed" && method == "GET":
		q := r.URL.Query()
		resp, err := s.store.ConfigObservedGet(q.Get("node_id"), q.Get("path"))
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
		restartSvc, _ := body["restart_service"].(string)
		resp, err := s.store.ConfigRollback(nodeID, cfgPath, ver, restartSvc, username, p.Role == "admin")
		if err != nil {
			return err
		}
		s.bumpMetric("configs_applied", 1)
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
	case path == "/api/v1/power-events" && method == "GET":
		limit, err := queryInt(r, "limit", 50)
		if err != nil {
			return err
		}
		resp, err := s.store.PowerEvents(limit)
		if err != nil {
			return err
		}
		writeJSON(w, 200, resp)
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

// isConfigReadRequest 判断是否为「读取节点配置」请求：语义为只读，允许 viewer 调用。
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
	// 每小时清理一次过期任务记录，防止 tasks 表无限增长 (INT-06)
	go func() {
		ticker := time.NewTicker(time.Hour)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				n, err := s.store.PruneTasks(7 * 24 * time.Hour)
				if err != nil {
					s.logger.Warn("prune tasks failed", "err", err)
				} else if n > 0 {
					s.logger.Info("pruned old tasks", "count", n)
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
