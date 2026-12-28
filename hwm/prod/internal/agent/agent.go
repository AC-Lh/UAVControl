package agent

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"math/rand"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/shirou/gopsutil/v4/cpu"
	"github.com/shirou/gopsutil/v4/disk"
	"github.com/shirou/gopsutil/v4/load"
	"github.com/shirou/gopsutil/v4/mem"
	gnet "github.com/shirou/gopsutil/v4/net"
	"github.com/shirou/gopsutil/v4/process"

	"hwm/internal/danger"
)

type Config struct {
	Server       string
	Token        string
	Name         string
	Type         string
	Group        string
	Labels       string
	Version      string
	DataDir      string
	AllowedRoots []string
	CACert       string
	Interval     time.Duration
	LogFile      string
	LogLevel     string
}

type Agent struct {
	cfg     Config
	logger  *slog.Logger
	client  *http.Client
	baseURL string

	mu             sync.RWMutex
	nodeID         string
	agentToken     string
	policyVersion  int
	policyHash     string
	online         bool
	pending        bool
	lastStatus     string
	heartbeatEvery time.Duration
	servicesCache  []map[string]any
	processesCache []map[string]any
	configs        map[string]string
	managed        []managedService
	managedAuto    bool
	managedEvery   time.Duration
	reconcileMu    sync.Mutex

	statePath string
	// forbidden 是配置下发/读取明确禁止触碰的 Agent 自身文件与目录
	//（凭据、状态、CA、安装目录），防止 operator 通过配置下发劫持 Agent。
	forbidden []string
	seqMu     sync.Mutex
	seq       int64
	cmdSem    chan struct{}
	lastNet   []gnet.IOCountersStat
	lastNetAt time.Time
}

var (
	protectedServices = map[string]bool{"hwm-agent": true, "HWM Agent": true, "hwm-agent.exe": true}
	protectedProcs    = map[string]bool{
		"system": true, "idle": true, "registry": true, "memory compression": true,
		"csrss.exe": true, "wininit.exe": true, "lsass.exe": true, "smss.exe": true,
		"services.exe": true, "winlogon.exe": true, "hwm-agent": true, "hwm-agent.exe": true,
	}
	serviceNameRe = regexp.MustCompile(`^[A-Za-z0-9_.@-]{1,128}$`)
)

// managedService 是策略下发的一条规定：期望状态 + 重启策略 + 最近一次纠正结果。
type managedService struct {
	Name         string `json:"name"`
	Label        string `json:"label"`
	Desired      string `json:"desired"`
	RestartMode  string `json:"restart_policy"`
	Status       string `json:"status"`
	LastAction   string `json:"last_action"`
	LastActionAt int64  `json:"last_action_at"`
	LastResult   string `json:"last_result"`
}

type stateFile struct {
	NodeID     string            `json:"node_id"`
	AgentToken string            `json:"agent_token"`
	Server     string            `json:"server"`
	Configs    map[string]string `json:"configs"`
}

func New(cfg Config, logger *slog.Logger) (*Agent, error) {
	if logger == nil {
		logger = slog.Default()
	}
	if cfg.Interval <= 0 {
		cfg.Interval = 2 * time.Second
	}
	if cfg.Version == "" {
		cfg.Version = "0.3.0"
	}
	absData, err := filepath.Abs(cfg.DataDir)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(absData, 0o700); err != nil {
		return nil, err
	}
	roots := make([]string, 0, len(cfg.AllowedRoots))
	for _, r := range cfg.AllowedRoots {
		abs, err := filepath.Abs(r)
		if err != nil {
			continue
		}
		real, err := filepath.EvalSymlinks(abs)
		if err == nil {
			abs = real
		}
		_ = os.MkdirAll(abs, 0o755)
		roots = append(roots, abs)
	}
	if len(roots) == 0 {
		def := filepath.Join(absData, "files")
		_ = os.MkdirAll(def, 0o755)
		roots = append(roots, def)
	}
	cfg.AllowedRoots = roots
	cfg.DataDir = absData

	// 2026-12-23 审查：默认只允许 https，非 https 必须显式降级且仅限回环/内网调试
	u, err := url.Parse(cfg.Server)
	if err != nil || u.Host == "" {
		return nil, fmt.Errorf("invalid server url: %q", cfg.Server)
	}
	if u.Scheme != "https" {
		loopback := u.Hostname() == "127.0.0.1" || u.Hostname() == "localhost" || u.Hostname() == "::1"
		if !loopback && os.Getenv("HWM_AGENT_ALLOW_INSECURE_HTTP") != "1" {
			return nil, fmt.Errorf("拒绝以明文 HTTP 连接 %s：请使用 https，或仅在本机回环调试时显式设置 HWM_AGENT_ALLOW_INSECURE_HTTP=1", cfg.Server)
		}
		if !loopback {
			logger.Warn("agent using plaintext HTTP (insecure)", "server", cfg.Server)
		}
	}

	transport := &http.Transport{Proxy: http.ProxyFromEnvironment, MaxIdleConns: 10, IdleConnTimeout: 90 * time.Second}
	if cfg.CACert != "" {
		pem, err := os.ReadFile(cfg.CACert)
		if err != nil {
			return nil, fmt.Errorf("read ca cert: %w", err)
		}
		pool := x509.NewCertPool()
		if !pool.AppendCertsFromPEM(pem) {
			return nil, errors.New("invalid CA certificate")
		}
		transport.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	}
	a := &Agent{
		cfg: cfg, logger: logger,
		client:         &http.Client{Transport: transport, Timeout: 15 * time.Second},
		baseURL:        strings.TrimRight(cfg.Server, "/"),
		heartbeatEvery: cfg.Interval,
		configs:        map[string]string{},
		statePath:      filepath.Join(absData, "agent.json"),
		cmdSem:         make(chan struct{}, 4),
	}
	// 自身凭据/状态/CA/安装目录加入禁止列表（2026-12-23 审查）
	deny := []string{absData}
	if cfg.CACert != "" {
		deny = append(deny, cfg.CACert)
	}
	if ef := os.Getenv("HWM_ENV_FILE"); ef != "" {
		deny = append(deny, ef)
	}
	deny = append(deny,
		filepath.Join("/etc/hwm", "hwm-agent.env"),
		filepath.Join("/etc/hwm", "ca.crt"),
		"/opt/hwm",
	)
	for _, d := range deny {
		abs, err := filepath.Abs(d)
		if err != nil {
			continue
		}
		if real, err := filepath.EvalSymlinks(abs); err == nil {
			abs = real
		}
		a.forbidden = append(a.forbidden, abs)
	}
	a.loadState()
	return a, nil
}

// Status 是 Agent 运行状态快照，供托盘与诊断使用。
type Status struct {
	NodeID        string
	Online        bool
	Pending       bool
	PolicyVersion int
	PolicyHash    string
	LastError     string
}

// Status 返回当前 Agent 状态快照。
func (a *Agent) Status() Status {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return Status{
		NodeID:        a.nodeID,
		Online:        a.online,
		Pending:       a.pending,
		PolicyVersion: a.policyVersion,
		PolicyHash:    a.policyHash,
		LastError:     a.lastStatus,
	}
}

func (a *Agent) loadState() {
	data, err := os.ReadFile(a.statePath)
	if err != nil {
		return
	}
	var st stateFile
	if json.Unmarshal(data, &st) == nil {
		a.nodeID = st.NodeID
		a.agentToken = st.AgentToken
		if st.Configs != nil {
			a.configs = st.Configs
		}
	}
}

// saveStateLocked 调用方必须持有 a.mu 写锁。
func (a *Agent) saveStateLocked() {
	st := stateFile{NodeID: a.nodeID, AgentToken: a.agentToken, Server: a.baseURL, Configs: a.configs}
	data, _ := json.MarshalIndent(st, "", "  ")
	tmp := a.statePath + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err == nil {
		_ = os.Rename(tmp, a.statePath)
	}
}

func (a *Agent) saveState() {
	a.mu.RLock()
	defer a.mu.RUnlock()
	a.saveStateLocked()
}

func (a *Agent) doJSON(ctx context.Context, method, path string, body any, out any) (int, error) {
	var reader io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return 0, err
		}
		reader = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, a.baseURL+path, reader)
	if err != nil {
		return 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	a.mu.RLock()
	token := a.agentToken
	a.mu.RUnlock()
	if token != "" && path != "/api/v1/agent/enroll" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := a.client.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
	if out != nil && len(data) > 0 {
		_ = json.Unmarshal(data, out)
	}
	return resp.StatusCode, nil
}

func (a *Agent) Run(ctx context.Context) error {
	a.logger.Info("agent started", "node_id", a.nodeID, "allowed_roots", a.cfg.AllowedRoots)
	var wg sync.WaitGroup
	wg.Add(5)
	go func() { defer wg.Done(); a.servicesLoop(ctx) }()
	go func() { defer wg.Done(); a.reconcileLoop(ctx) }()
	go func() { defer wg.Done(); a.processesLoop(ctx) }()
	go func() { defer wg.Done(); a.heartbeatLoop(ctx) }()
	go func() { defer wg.Done(); a.taskLoop(ctx) }()
	wg.Wait()
	return nil
}

func (a *Agent) enroll(ctx context.Context) error {
	if a.cfg.Token == "" {
		return errors.New("未提供注册令牌且本地无 node_id")
	}
	var resp map[string]any
	code, err := a.doJSON(ctx, http.MethodPost, "/api/v1/agent/enroll", map[string]any{
		"token": a.cfg.Token, "name": a.cfg.Name, "type": a.cfg.Type,
		"group": a.cfg.Group, "labels": a.cfg.Labels, "version": a.cfg.Version, "os": runtime.GOOS + "/" + runtime.GOARCH,
	}, &resp)
	if err != nil {
		return err
	}
	if code != 200 {
		return fmt.Errorf("enroll failed: status=%d resp=%v", code, resp)
	}
	nodeID := fmt.Sprint(resp["node_id"])
	agentToken := fmt.Sprint(resp["agent_token"])
	if agentToken == "" || agentToken == "<nil>" {
		return errors.New("enroll response missing agent_token")
	}
	a.mu.Lock()
	a.nodeID = nodeID
	a.agentToken = agentToken
	a.online = false
	a.pending = false
	a.lastStatus = ""
	a.saveStateLocked()
	a.mu.Unlock()
	a.logger.Info("enrolled", "node_id", nodeID, "status", resp["status"])
	return nil
}

func (a *Agent) heartbeatLoop(ctx context.Context) {
	backoff := time.Second
	pendingLogged := false
	for {
		select {
		case <-ctx.Done():
			return
		default:
		}
		if a.nodeID == "" {
			if err := a.enroll(ctx); err != nil {
				a.logger.Warn("enroll retry", "err", err)
				sleepCtx(ctx, minDuration(30*time.Second, backoff)+time.Duration(rand.Intn(400))*time.Millisecond)
				backoff = minDuration(30*time.Second, backoff*2)
				continue
			}
			backoff = time.Second
		}
		a.mu.RLock()
		nodeID := a.nodeID
		pv, ph := a.policyVersion, a.policyHash
		services := append([]map[string]any(nil), a.servicesCache...)
		processes := append([]map[string]any(nil), a.processesCache...)
		a.mu.RUnlock()
		payload := map[string]any{
			"node_id": nodeID, "agent_version": a.cfg.Version, "os": runtime.GOOS + "/" + runtime.GOARCH,
			"metrics": a.collectMetrics(), "processes": processes, "services": services,
			"service_targets": a.managedSnapshot(), "allowed_roots": a.cfg.AllowedRoots,
			"config_hashes": a.configHashes(), "policy_version": pv, "policy_hash": ph,
		}
		var resp map[string]any
		code, err := a.doJSON(ctx, http.MethodPost, "/api/v1/agent/heartbeat", payload, &resp)
		if err != nil {
			a.logger.Warn("heartbeat error", "err", err)
			a.mu.Lock()
			a.online = false
			a.lastStatus = err.Error()
			a.mu.Unlock()
			sleepCtx(ctx, minDuration(30*time.Second, backoff))
			backoff = minDuration(30*time.Second, backoff*2)
			continue
		}
		switch code {
		case 200:
			pendingLogged = false
			backoff = time.Second
			newVer := intFromAny(resp["policy_version"])
			newHash := fmt.Sprint(resp["policy_hash"])
			a.mu.Lock()
			a.online = true
			a.pending = false
			a.lastStatus = ""
			changed := newHash != "" && newHash != a.policyHash
			if changed {
				a.policyVersion = newVer
				a.policyHash = newHash
				if hb := intFromAny(resp["heartbeat_interval_sec"]); hb > 0 {
					a.heartbeatEvery = time.Duration(hb) * time.Second
				}
			}
			a.mu.Unlock()
			a.applyManagedServices(resp["managed_services"])
			if changed {
				a.logger.Info("policy synced", "version", newVer, "hash", newHash)
			}
		case 403:
			if fmt.Sprint(resp["code"]) == "NODE_PENDING" {
				a.mu.Lock()
				a.online = false
				a.pending = true
				a.lastStatus = "等待管理员批准"
				a.mu.Unlock()
				if !pendingLogged {
					a.logger.Info("等待管理员批准节点")
					pendingLogged = true
				}
				a.heartbeatEvery = 3 * time.Second
			} else {
				a.mu.Lock()
				a.online = false
				a.pending = false
				a.lastStatus = fmt.Sprint(resp["message"])
				a.mu.Unlock()
				a.logger.Warn("heartbeat forbidden", "resp", resp)
				a.heartbeatEvery = 5 * time.Second
			}
		case 401, 404:
			a.mu.Lock()
			a.online = false
			a.pending = false
			a.lastStatus = "令牌失效或节点不存在，重新注册"
			if a.cfg.Token != "" {
				a.logger.Info("节点令牌失效或节点不存在，重新注册", "status", code)
				a.nodeID = ""
				a.agentToken = ""
				a.saveStateLocked()
			}
			a.mu.Unlock()
		default:
			a.mu.Lock()
			a.online = false
			a.pending = false
			a.lastStatus = fmt.Sprintf("心跳失败: HTTP %d", code)
			a.mu.Unlock()
			a.logger.Warn("heartbeat failed", "status", code, "resp", resp)
			a.heartbeatEvery = minDuration(30*time.Second, backoff)
			backoff = minDuration(30*time.Second, backoff*2)
		}
		sleepCtx(ctx, a.heartbeatEvery+time.Duration(rand.Intn(300))*time.Millisecond)
	}
}

func (a *Agent) collectMetrics() map[string]any {
	cpuPct := 0.0
	if vals, err := cpu.Percent(0, false); err == nil && len(vals) > 0 {
		cpuPct = vals[0]
	}
	memPct := 0.0
	if vm, err := mem.VirtualMemory(); err == nil {
		memPct = vm.UsedPercent
	}
	diskPct := 0.0
	root := "/"
	if runtime.GOOS == "windows" {
		root = os.Getenv("SystemDrive") + `\`
		if root == `\` {
			root = `C:\`
		}
	}
	if du, err := disk.Usage(root); err == nil {
		diskPct = du.UsedPercent
	}
	rx, tx := 0.0, 0.0
	if counters, err := gnet.IOCounters(false); err == nil && len(counters) > 0 {
		now := time.Now()
		if len(a.lastNet) > 0 && now.After(a.lastNetAt) {
			dt := now.Sub(a.lastNetAt).Seconds()
			if dt > 0 {
				rx = math.Max(0, float64(counters[0].BytesRecv-a.lastNet[0].BytesRecv)/dt)
				tx = math.Max(0, float64(counters[0].BytesSent-a.lastNet[0].BytesSent)/dt)
			}
		}
		a.lastNet = counters
		a.lastNetAt = now
	}
	load1 := 0.0
	if avg, err := load.Avg(); err == nil {
		load1 = avg.Load1
	}
	round := func(v float64) float64 { return math.Round(v*10) / 10 }
	return map[string]any{"cpu_pct": round(cpuPct), "mem_pct": round(memPct), "disk_pct": round(diskPct),
		"net_rx_bps": round(rx), "net_tx_bps": round(tx), "load1": math.Round(load1*100) / 100}
}

func (a *Agent) processesLoop(ctx context.Context) {
	for {
		a.mu.Lock()
		a.processesCache = a.collectProcesses()
		a.mu.Unlock()
		sleepCtx(ctx, 5*time.Second)
		if ctx.Err() != nil {
			return
		}
	}
}

func (a *Agent) collectProcesses() []map[string]any {
	procs, err := process.ProcessesWithContext(context.Background())
	if err != nil {
		return nil
	}
	out := make([]map[string]any, 0, 64)
	for _, p := range procs {
		name, _ := p.Name()
		memInfo, _ := p.MemoryInfo()
		cpuPct, _ := p.CPUPercent()
		exe, _ := p.Exe()
		cmdline, _ := p.Cmdline()
		user, _ := p.Username()
		memMB := 0.0
		if memInfo != nil {
			memMB = float64(memInfo.RSS) / (1024 * 1024)
		}
		out = append(out, map[string]any{
			"pid": p.Pid, "name": name, "exe": exe, "cmdline": cmdline,
			"cpu_pct": math.Round(cpuPct*10) / 10, "mem_mb": math.Round(memMB*10) / 10, "user": user,
		})
	}
	sortProcs(out)
	if len(out) > 60 {
		out = out[:60]
	}
	return out
}

func sortProcs(list []map[string]any) {
	// 按内存/CPU 粗略排序（插入排序足够，列表规模 <= 数百）
	for i := 1; i < len(list); i++ {
		for j := i; j > 0; j-- {
			a, b := list[j-1], list[j]
			af, bf := a["cpu_pct"].(float64), b["cpu_pct"].(float64)
			if af < bf || (af == bf && a["mem_mb"].(float64) < b["mem_mb"].(float64)) {
				list[j-1], list[j] = b, a
			} else {
				break
			}
		}
	}
}

func (a *Agent) servicesLoop(ctx context.Context) {
	for {
		svcs := a.collectServices()
		if len(svcs) > 0 {
			a.mu.Lock()
			a.servicesCache = svcs
			a.mu.Unlock()
		}
		sleepCtx(ctx, 20*time.Second)
		if ctx.Err() != nil {
			return
		}
	}
}

func (a *Agent) collectServices() []map[string]any {
	out := []map[string]any{}
	if runtime.GOOS == "windows" {
		ps := `Get-Service | Select-Object -First 120 Name,Status | ConvertTo-Json -Compress`
		cctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		cmd := exec.CommandContext(cctx, "powershell", "-NoProfile", "-Command", ps)
		raw, err := cmd.Output()
		if err != nil || len(bytes.TrimSpace(raw)) == 0 {
			return out
		}
		var data any
		if json.Unmarshal(raw, &data) != nil {
			return out
		}
		items, _ := data.([]any)
		if m, ok := data.(map[string]any); ok {
			items = []any{m}
		}
		for _, it := range items {
			m, _ := it.(map[string]any)
			name := fmt.Sprint(m["Name"])
			status := "unknown"
			switch v := m["Status"].(type) {
			case float64:
				if int(v) == 4 {
					status = "running"
				} else if int(v) == 1 {
					status = "stopped"
				}
			default:
				s := strings.ToLower(fmt.Sprint(v))
				if strings.HasPrefix(s, "run") {
					status = "running"
				} else if strings.HasPrefix(s, "stop") {
					status = "stopped"
				}
			}
			if name != "" {
				out = append(out, map[string]any{"name": name, "status": status})
			}
		}
		return out
	}
	cctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	cmd := exec.CommandContext(cctx, "systemctl", "list-units", "--type=service", "--all", "--no-pager", "--plain", "--no-legend")
	raw, err := cmd.Output()
	if err != nil {
		return out
	}
	for _, line := range strings.Split(string(raw), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 4 {
			continue
		}
		unit := strings.TrimSuffix(fields[0], ".service")
		active, sub := fields[2], fields[3]
		status := "stopped"
		if sub == "running" || active == "active" {
			status = "running"
		} else if active == "failed" || sub == "failed" {
			status = "failed"
		}
		out = append(out, map[string]any{"name": unit, "status": status})
	}
	return out
}

func (a *Agent) configHashes() map[string]string {
	out := map[string]string{}
	a.mu.RLock()
	defer a.mu.RUnlock()
	for path := range a.configs {
		data, err := os.ReadFile(path)
		if err != nil {
			out[path] = "missing"
			continue
		}
		sum := sha256.Sum256(data)
		out[path] = hex.EncodeToString(sum[:])
	}
	return out
}

func (a *Agent) taskLoop(ctx context.Context) {
	backoff := 400 * time.Millisecond
	for {
		if ctx.Err() != nil {
			return
		}
		a.mu.RLock()
		nodeID := a.nodeID
		a.mu.RUnlock()
		if nodeID == "" {
			sleepCtx(ctx, 500*time.Millisecond)
			continue
		}
		var resp struct {
			Tasks []struct {
				TaskID  int64          `json:"task_id"`
				Kind    string         `json:"kind"`
				Payload map[string]any `json:"payload"`
			} `json:"tasks"`
		}
		code, err := a.doJSON(ctx, http.MethodGet, "/api/v1/agent/tasks?node_id="+url.QueryEscape(nodeID), nil, &resp)
		if err != nil || code != 200 {
			sleepCtx(ctx, minDuration(5*time.Second, backoff))
			backoff = minDuration(5*time.Second, backoff*2)
			continue
		}
		backoff = 400 * time.Millisecond
		for _, task := range resp.Tasks {
			t := task
			switch t.Kind {
			case "command":
				go a.handleCommand(ctx, t.TaskID, t.Payload)
			case "service_action":
				go a.handleService(ctx, t.TaskID, t.Payload)
			case "process_kill":
				go a.handleKill(ctx, t.TaskID, t.Payload)
			case "config_apply":
				go a.handleConfig(ctx, t.TaskID, t.Payload)
			case "config_read":
				go a.handleConfigRead(ctx, t.TaskID, t.Payload)
			case "service_reconcile":
				go a.handleReconcile(ctx, t.TaskID)
			default:
				a.logger.Warn("unknown task kind", "kind", t.Kind)
			}
		}
		sleepCtx(ctx, 400*time.Millisecond)
	}
}

func (a *Agent) postOutput(ctx context.Context, cmdID string, seq int64, chunk string) {
	a.mu.RLock()
	nodeID := a.nodeID
	a.mu.RUnlock()
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/command-output", map[string]any{
		"command_id": cmdID, "node_id": nodeID, "seq": seq, "chunk": chunk,
	}, nil)
}

func (a *Agent) postResult(ctx context.Context, cmdID string, exitCode int) {
	a.mu.RLock()
	nodeID := a.nodeID
	a.mu.RUnlock()
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/command-result", map[string]any{
		"command_id": cmdID, "node_id": nodeID, "exit_code": exitCode,
	}, nil)
}

func (a *Agent) handleCommand(ctx context.Context, taskID int64, payload map[string]any) {
	select {
	case a.cmdSem <- struct{}{}:
		defer func() { <-a.cmdSem }()
	case <-ctx.Done():
		return
	}
	cmdID := fmt.Sprint(payload["command_id"])
	shell := fmt.Sprint(payload["shell"])
	content := fmt.Sprint(payload["content"])
	timeoutSec := intFromAny(payload["timeout_sec"])
	if timeoutSec <= 0 {
		timeoutSec = 60
	}
	// Agent 侧兜底：即便任务被绕过服务端直接投递，未获确认的高危命令也绝不执行。
	if matched, _ := danger.Match(content, nil); matched {
		approved, _ := payload["danger_confirmed"].(bool)
		if !approved {
			a.postOutput(ctx, cmdID, 0, "拒绝执行：命中高危命令黑名单且未获服务端二次确认\n")
			a.postResult(ctx, cmdID, 126)
			return
		}
	}
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		switch shell {
		case "powershell":
			cmd = exec.Command("powershell", "-NoProfile", "-Command", content)
		case "bash":
			cmd = exec.Command("bash", "-lc", content)
		default:
			cmd = exec.Command("cmd", "/c", content)
		}
	} else {
		if shell == "bash" {
			cmd = exec.Command("/bin/bash", "-lc", content)
		} else {
			cmd = exec.Command("/bin/sh", "-c", content)
		}
	}
	configureProc(cmd)
	writer := &cmdOutputWriter{agent: a, ctx: ctx, cmdID: cmdID}
	cmd.Stdout = writer
	cmd.Stderr = writer
	if err := cmd.Start(); err != nil {
		a.postOutput(ctx, cmdID, 0, "启动失败: "+err.Error()+"\n")
		a.postResult(ctx, cmdID, 1)
		return
	}
	waitDone := make(chan error, 1)
	go func() { waitDone <- cmd.Wait() }()
	ticker := time.NewTicker(200 * time.Millisecond)
	defer ticker.Stop()
	deadline := time.NewTimer(time.Duration(timeoutSec) * time.Second)
	defer deadline.Stop()
	waitAfterKill := func() error {
		select {
		case err := <-waitDone:
			return err
		case <-time.After(5 * time.Second):
			_ = cmd.Process.Kill()
			select {
			case err := <-waitDone:
				return err
			case <-time.After(2 * time.Second):
				return fmt.Errorf("等待进程退出超时")
			}
		}
	}
	canceled, timedOut := false, false
	var waitErr error
loop:
	for {
		select {
		case waitErr = <-waitDone:
			break loop
		case <-deadline.C:
			timedOut = true
			killProcessTree(cmd.Process.Pid)
			waitErr = waitAfterKill()
			break loop
		case <-ctx.Done():
			killProcessTree(cmd.Process.Pid)
			waitErr = waitAfterKill()
			break loop
		case <-ticker.C:
			var st struct {
				CancelRequested bool `json:"cancel_requested"`
			}
			a.mu.RLock()
			nodeID := a.nodeID
			a.mu.RUnlock()
			code, _ := a.doJSON(ctx, http.MethodGet,
				"/api/v1/agent/command-status?command_id="+url.QueryEscape(cmdID)+"&node_id="+url.QueryEscape(nodeID), nil, &st)
			if code == 200 && st.CancelRequested {
				canceled = true
				killProcessTree(cmd.Process.Pid)
				waitErr = waitAfterKill()
				break loop
			}
		}
	}
	writer.Flush()
	_ = waitErr
	exitCode := 0
	if cmd.ProcessState != nil {
		exitCode = cmd.ProcessState.ExitCode()
	}
	if canceled {
		exitCode = 130
	} else if timedOut {
		a.postOutput(ctx, cmdID, 9999, fmt.Sprintf("\n[timeout] 超过 %ds，已终止进程树\n", timeoutSec))
		exitCode = 124
	}
	a.postResult(ctx, cmdID, exitCode)
}

type cmdOutputWriter struct {
	agent *Agent
	ctx   context.Context
	cmdID string
	mu    sync.Mutex
	buf   []byte
}

func (w *cmdOutputWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.buf = append(w.buf, p...)
	for {
		idx := bytes.IndexByte(w.buf, '\n')
		if idx < 0 {
			if len(w.buf) >= 4096 {
				w.emitLocked(string(w.buf))
				w.buf = w.buf[:0]
			}
			break
		}
		line := string(w.buf[:idx+1])
		w.buf = w.buf[idx+1:]
		w.emitLocked(line)
	}
	return len(p), nil
}

func (w *cmdOutputWriter) Flush() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if len(w.buf) > 0 {
		w.emitLocked(string(w.buf))
		w.buf = w.buf[:0]
	}
}

func (w *cmdOutputWriter) emitLocked(chunk string) {
	w.agent.seqMu.Lock()
	w.agent.seq++
	seq := w.agent.seq
	w.agent.seqMu.Unlock()
	w.agent.postOutput(w.ctx, w.cmdID, seq, chunk)
}

func (a *Agent) runServiceAction(ctx context.Context, svc, action string) (bool, string) {
	if protectedServices[svc] || !serviceNameRe.MatchString(svc) {
		return false, "保护名单或非法服务名"
	}
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		verb := map[string]string{"start": "Start-Service", "stop": "Stop-Service", "restart": "Restart-Service"}[action]
		if verb == "" {
			return false, "非法动作"
		}
		ps := fmt.Sprintf("%s -Name '%s' -ErrorAction Stop", verb, strings.ReplaceAll(svc, "'", "''"))
		if action == "stop" || action == "restart" {
			ps += " -Force"
		}
		// 统一控制台输出为 UTF-8，避免中文错误信息出现乱码
		ps = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; " + ps
		cmd = exec.CommandContext(ctx, "powershell", "-NoProfile", "-Command", ps)
	} else {
		if action != "start" && action != "stop" && action != "restart" {
			return false, "非法动作"
		}
		cmd = exec.CommandContext(ctx, "systemctl", action, svc)
	}
	cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	cmd = exec.CommandContext(cctx, cmd.Args[0], cmd.Args[1:]...)
	raw, err := cmd.CombinedOutput()
	ok := err == nil
	detail := strings.TrimSpace(string(raw))
	if detail == "" && ok {
		detail = "ok"
	}
	if len(detail) > 200 {
		detail = detail[:200]
	}
	newStatus := "running"
	if action == "stop" {
		newStatus = "stopped"
	}
	if !ok {
		newStatus = "failed"
	}
	a.mu.RLock()
	nodeID := a.nodeID
	a.mu.RUnlock()
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/service-state", map[string]any{
		"node_id": nodeID, "name": svc, "status": newStatus,
	}, nil)
	return ok, detail
}

func (a *Agent) handleService(ctx context.Context, taskID int64, payload map[string]any) {
	svc := fmt.Sprint(payload["service"])
	action := fmt.Sprint(payload["action"])
	fail := func(msg string) {
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
			"task_id": taskID, "status": "failed", "detail": msg,
		}, nil)
	}
	if protectedServices[svc] || !serviceNameRe.MatchString(svc) {
		fail("保护名单或非法服务名")
		return
	}
	if action != "start" && action != "stop" && action != "restart" {
		fail("非法动作")
		return
	}
	ok, detail := a.runServiceAction(ctx, svc, action)
	status := "succeeded"
	if !ok {
		status = "failed"
	}
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": status, "detail": detail,
	}, nil)
}

// applyManagedServices 把心跳响应中的节点级受管服务配置解析为本地清单，并保留最近一次纠正记录。
// 服务端未下发该字段时保持现有清单不变，以兼容旧版本服务端。
func (a *Agent) applyManagedServices(raw any) {
	svcCfg, ok := raw.(map[string]any)
	if !ok || svcCfg == nil {
		return
	}
	auto := true
	if v, ok := svcCfg["auto_reconcile"].(bool); ok {
		auto = v
	}
	every := intFromAny(svcCfg["interval_sec"])
	if every < 5 {
		every = 15
	}
	if every > 300 {
		every = 300
	}
	arr, _ := svcCfg["manage"].([]any)

	a.mu.Lock()
	defer a.mu.Unlock()

	prev := make(map[string]managedService, len(a.managed))
	for _, item := range a.managed {
		prev[item.Name] = item
	}
	next := make([]managedService, 0, len(arr))
	changed := len(arr) != len(a.managed) || a.managedAuto != auto || a.managedEvery != time.Duration(every)*time.Second
	for _, rawItem := range arr {
		m, _ := rawItem.(map[string]any)
		name := strings.TrimSpace(fmt.Sprint(m["name"]))
		if name == "" || !serviceNameRe.MatchString(name) || protectedServices[name] {
			continue
		}
		desired := strings.TrimSpace(fmt.Sprint(m["desired"]))
		if desired != "running" && desired != "stopped" {
			desired = "running"
		}
		mode := strings.TrimSpace(fmt.Sprint(m["restart_policy"]))
		if mode != "always" && mode != "on-failure" && mode != "never" {
			mode = "always"
		}
		label := strings.TrimSpace(fmt.Sprint(m["label"]))
		if label == "" || label == "<nil>" {
			label = name
		}
		item := managedService{Name: name, Label: label, Desired: desired, RestartMode: mode, Status: "unknown"}
		if old, ok := prev[name]; ok {
			item.Status = old.Status
			item.LastAction = old.LastAction
			item.LastActionAt = old.LastActionAt
			item.LastResult = old.LastResult
			if old.Label != label || old.Desired != desired || old.RestartMode != mode {
				changed = true
			}
		} else {
			changed = true
		}
		next = append(next, item)
	}
	a.managed = next
	a.managedAuto = auto
	a.managedEvery = time.Duration(every) * time.Second
	if changed {
		a.logger.Info("managed services updated", "count", len(next), "auto", auto, "interval_sec", every)
	}
}

// managedSnapshot 返回受管服务快照，用于心跳上报。
func (a *Agent) managedSnapshot() []map[string]any {
	a.mu.RLock()
	defer a.mu.RUnlock()
	out := make([]map[string]any, 0, len(a.managed))
	for _, item := range a.managed {
		out = append(out, map[string]any{
			"name": item.Name, "status": item.Status,
			"last_action": item.LastAction, "last_action_at": item.LastActionAt,
			"last_result": item.LastResult,
		})
	}
	return out
}

func (a *Agent) reconcileLoop(ctx context.Context) {
	var lastDone time.Time
	for {
		sleepCtx(ctx, time.Second)
		if ctx.Err() != nil {
			return
		}
		a.mu.RLock()
		every := a.managedEvery
		hasRules := len(a.managed) > 0
		a.mu.RUnlock()
		if !hasRules {
			lastDone = time.Time{}
			continue
		}
		if every <= 0 {
			every = 15 * time.Second
		}
		// 按秒粒度判断到期，策略刚下发时可在 1 秒内完成首轮巡检
		if !lastDone.IsZero() && time.Since(lastDone) < every {
			continue
		}
		a.reconcileManaged(ctx, false)
		lastDone = time.Now()
	}
}

// reconcileManaged 比对实际状态与期望状态，必要时执行启停并返回统计。
func (a *Agent) reconcileManaged(ctx context.Context, force bool) (checked, actions, failures int, details []string) {
	a.reconcileMu.Lock()
	defer a.reconcileMu.Unlock()

	a.mu.RLock()
	rules := append([]managedService(nil), a.managed...)
	auto := a.managedAuto
	a.mu.RUnlock()
	if len(rules) == 0 {
		return 0, 0, 0, nil
	}

	names := make([]string, 0, len(rules))
	for _, r := range rules {
		names = append(names, r.Name)
	}
	states := a.queryServiceStates(ctx, names)
	now := time.Now().Unix()
	const cooldown = int64(20)

	type reconcileOutcome struct {
		status   string
		action   string
		actionAt int64
		result   string
	}
	results := make(map[string]reconcileOutcome, len(rules))
	for _, item := range rules {
		status := states[item.Name]
		if status == "" {
			status = "unknown"
		}
		checked++
		action := ""
		if auto || force {
			action = chooseServiceAction(item.Desired, status, item.RestartMode)
			// 自动巡检受冷却时间约束，人工「巡检」不受限
			if action != "" && !force && now-item.LastActionAt < cooldown {
				action = ""
			}
		}
		if action == "" {
			results[item.Name] = reconcileOutcome{status: status}
			continue
		}
		ok, msg := a.runServiceAction(ctx, item.Name, action)
		actions++
		res := reconcileOutcome{action: action, actionAt: now}
		if ok {
			if action == "stop" {
				res.status = "stopped"
			} else {
				res.status = "running"
			}
			res.result = "已" + actionSuccessLabel(action)
		} else {
			res.status = "failed"
			res.result = action + " 失败: " + msg
			failures++
		}
		results[item.Name] = res
		details = append(details, item.Name+" "+res.result)
	}

	a.mu.Lock()
	for i := range a.managed {
		res, ok := results[a.managed[i].Name]
		if !ok {
			continue
		}
		a.managed[i].Status = res.status
		if res.action != "" {
			a.managed[i].LastAction = res.action
			a.managed[i].LastActionAt = res.actionAt
			a.managed[i].LastResult = res.result
		}
	}
	a.mu.Unlock()
	return checked, actions, failures, details
}

func actionSuccessLabel(action string) string {
	switch action {
	case "start":
		return "启动"
	case "stop":
		return "停止"
	case "restart":
		return "重启"
	default:
		return action
	}
}

// chooseServiceAction 依据期望状态与重启策略决定是否需要干预。
func chooseServiceAction(desired, status, mode string) string {
	if mode == "never" {
		return ""
	}
	if desired == "running" {
		switch status {
		case "failed":
			if mode == "always" || mode == "on-failure" {
				return "start"
			}
		case "stopped":
			if mode == "always" {
				return "start"
			}
		}
		return ""
	}
	if desired == "stopped" && status == "running" && mode == "always" {
		return "stop"
	}
	return ""
}

// queryServiceStates 只查询受管服务名对应的实际状态，避免全量枚举。
func (a *Agent) queryServiceStates(ctx context.Context, names []string) map[string]string {
	out := make(map[string]string, len(names))
	if len(names) == 0 {
		return out
	}
	if runtime.GOOS == "windows" {
		quoted := make([]string, 0, len(names))
		for _, n := range names {
			quoted = append(quoted, "'"+strings.ReplaceAll(n, "'", "''")+"'")
		}
		ps := fmt.Sprintf(`Get-Service -Name %s -ErrorAction SilentlyContinue | Select-Object Name,Status | ConvertTo-Json -Compress`,
			strings.Join(quoted, ","))
		ps = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; " + ps
		cctx, cancel := context.WithTimeout(ctx, 12*time.Second)
		defer cancel()
		// 清单中存在未安装的服务时 Get-Service 会返回非零退出码，但仍有有效输出，因此忽略退出码只看输出
		raw, _ := exec.CommandContext(cctx, "powershell", "-NoProfile", "-Command", ps).Output()
		if len(bytes.TrimSpace(raw)) == 0 {
			return out
		}
		var data any
		if json.Unmarshal(raw, &data) != nil {
			return out
		}
		items, _ := data.([]any)
		if m, ok := data.(map[string]any); ok {
			items = []any{m}
		}
		for _, it := range items {
			m, _ := it.(map[string]any)
			name := fmt.Sprint(m["Name"])
			status := "unknown"
			switch v := m["Status"].(type) {
			case float64:
				if int(v) == 4 {
					status = "running"
				} else if int(v) == 1 {
					status = "stopped"
				}
			default:
				s := strings.ToLower(fmt.Sprint(v))
				if strings.HasPrefix(s, "run") {
					status = "running"
				} else if strings.HasPrefix(s, "stop") {
					status = "stopped"
				}
			}
			if name != "" {
				out[name] = status
			}
		}
		return out
	}
	for _, name := range names {
		cctx, cancel := context.WithTimeout(ctx, 6*time.Second)
		raw, _ := exec.CommandContext(cctx, "systemctl", "is-active", name).Output()
		cancel()
		switch strings.TrimSpace(string(raw)) {
		case "active", "reloading":
			out[name] = "running"
		case "failed":
			out[name] = "failed"
		case "inactive", "deactivating", "activating":
			out[name] = "stopped"
		default:
			out[name] = "unknown"
		}
	}
	return out
}

func (a *Agent) handleReconcile(ctx context.Context, taskID int64) {
	checked, actions, failures, details := a.reconcileManaged(ctx, true)
	status := "succeeded"
	if failures > 0 {
		status = "failed"
	}
	msg := fmt.Sprintf("巡检 %d 个受管服务，纠正 %d 个，失败 %d 个", checked, actions, failures)
	if len(details) > 0 {
		msg += "：" + strings.Join(details, "；")
	}
	if len(msg) > 480 {
		msg = msg[:480]
	}
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": status, "detail": msg,
	}, nil)
}

func (a *Agent) handleKill(ctx context.Context, taskID int64, payload map[string]any) {
	pid := int32(intFromAny(payload["pid"]))
	force, _ := payload["force"].(bool)
	reply := func(status, detail string) {
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
			"task_id": taskID, "status": status, "detail": detail,
		}, nil)
	}
	p, err := process.NewProcess(pid)
	if err != nil {
		reply("succeeded", "进程已不存在")
		return
	}
	name, _ := p.Name()
	if protectedProcs[strings.ToLower(name)] {
		reply("failed", "保护名单内的进程")
		return
	}
	children, _ := p.Children()
	for _, c := range children {
		_ = c.Terminate()
	}
	_ = p.Terminate()
	if force {
		time.Sleep(300 * time.Millisecond)
		_ = p.Kill()
	}
	reply("succeeded", fmt.Sprintf("已结束进程 %s(%d)", name, pid))
}

func (a *Agent) pathAllowed(path string) (string, bool) {
	abs, err := filepath.Abs(path)
	if err != nil {
		return "", false
	}
	if info, err := os.Lstat(abs); err == nil && info.Mode()&os.ModeSymlink != 0 {
		return "", false
	}
	// 解析已存在祖先的真实路径（含符号链接），不存在的尾部原样拼接
	resolved := abs
	cur := abs
	var tail []string
	for {
		real, err := filepath.EvalSymlinks(cur)
		if err == nil {
			resolved = filepath.Join(append([]string{real}, tail...)...)
			break
		}
		if !os.IsNotExist(err) {
			return "", false
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			return "", false
		}
		tail = append([]string{filepath.Base(cur)}, tail...)
		cur = parent
	}
	// 先排除 Agent 自身凭据/状态/CA/安装目录（2026-12-23 审查）：
	// 否则 operator 可通过配置下发改写 hwm-agent.env / ca.crt 实现持久化提权。
	for _, f := range a.forbidden {
		rel, err := filepath.Rel(f, resolved)
		if err == nil && (rel == "." || (rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)))) {
			return "", false
		}
	}
	for _, root := range a.cfg.AllowedRoots {
		rel, err := filepath.Rel(root, resolved)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
			return resolved, true
		}
	}
	return "", false
}

func (a *Agent) handleConfigRead(ctx context.Context, taskID int64, payload map[string]any) {
	path := fmt.Sprint(payload["path"])
	fail := func(msg string) {
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
			"task_id": taskID, "status": "failed", "detail": msg,
		}, nil)
	}
	real, ok := a.pathAllowed(path)
	if !ok {
		fail("路径不在 allowed_file_roots 内")
		return
	}
	if info, err := os.Lstat(real); err == nil && info.Mode()&os.ModeSymlink != 0 {
		fail("拒绝读取符号链接")
		return
	}
	f, err := os.Open(real)
	if err != nil {
		if os.IsNotExist(err) {
			fail("文件不存在")
		} else {
			fail(err.Error())
		}
		return
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, 1024*1024+1))
	if err != nil {
		fail(err.Error())
		return
	}
	if len(data) > 1024*1024 {
		fail("文件超过 1 MB 上限")
		return
	}
	sum := sha256.Sum256(data)
	digest := hex.EncodeToString(sum[:])
	detail, _ := json.Marshal(map[string]any{
		"path": path, "content": string(data), "sha256": digest, "size": len(data),
	})
	_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": "succeeded", "detail": string(detail),
	}, nil)
}

func (a *Agent) handleConfig(ctx context.Context, taskID int64, payload map[string]any) {
	reqPath := fmt.Sprint(payload["path"])
	content := fmt.Sprint(payload["content"])
	digest := fmt.Sprint(payload["sha256"])
	restartService, _ := payload["restart_service"].(string)
	restartService = strings.TrimSpace(restartService)
	allowSystem, _ := payload["allow_system_files"].(bool)
	keep := intFromAny(payload["backup_keep"])
	if keep <= 0 {
		keep = 3
	}
	a.mu.RLock()
	nodeID := a.nodeID
	a.mu.RUnlock()
	reportConfig := func(status string) {
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/config-report", map[string]any{
			"node_id": nodeID, "path": reqPath, "status": status,
		}, nil)
	}
	finish := func(status, detail, report string) {
		if report != "" {
			reportConfig(report)
		}
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
			"task_id": taskID, "status": status, "detail": detail,
		}, nil)
	}
	fail := func(msg string) { finish("failed", msg, "failed") }

	real, ok := a.pathAllowed(reqPath)
	if !ok {
		fail("路径不在 allowed_file_roots 内")
		return
	}
	// 系统敏感路径（systemd 单元 / cron / sudoers 等）默认拒绝，
	// 仅当服务端以管理员身份显式授权（allow_system_files）时才允许写入。
	if isDangerousSystemPath(real) && !allowSystem {
		fail("系统敏感路径（systemd 单元/cron/sudoers 等）需要管理员授权")
		return
	}
	if info, err := os.Lstat(real); err == nil && info.Mode()&os.ModeSymlink != 0 {
		fail("拒绝写入符号链接")
		return
	}
	if err := os.MkdirAll(filepath.Dir(real), 0o755); err != nil {
		fail(err.Error())
		return
	}
	oldMode := os.FileMode(0o644)
	if info, statErr := os.Stat(real); statErr == nil {
		oldMode = info.Mode().Perm()
	}
	oldData, oldErr := os.ReadFile(real)
	existed := oldErr == nil
	if existed {
		a.rotateConfigBackup(real, oldData, oldMode, keep)
	}
	if err := writeFileAtomic(real, []byte(content), oldMode); err != nil {
		fail(err.Error())
		return
	}
	data, _ := os.ReadFile(real)
	sum := sha256.Sum256(data)
	actual := hex.EncodeToString(sum[:])
	if digest != "" && actual != digest {
		a.restoreConfigFile(real, reqPath, oldData, oldMode, existed)
		fail("写入后哈希不一致，已回滚原配置")
		return
	}
	// 落盘后先记录，后续步骤失败会回滚到旧内容与旧服务状态。
	a.mu.Lock()
	a.configs[reqPath] = actual
	a.saveStateLocked()
	a.mu.Unlock()
	rollbackAndFail := func(reason string) {
		a.restoreConfigFile(real, reqPath, oldData, oldMode, existed)
		if isSystemdUnitPath(real) {
			_, _ = a.runSystemctl(ctx, "daemon-reload")
		}
		if restartService != "" {
			// 尽量让服务恢复运行旧配置；失败也保留回滚结果
			_, _ = a.runServiceAction(ctx, restartService, "restart")
		}
		finish("failed", reason+"；已回滚原配置", "rolled_back")
	}
	if isSystemdUnitPath(real) {
		if okReload, msg := a.runSystemctl(ctx, "daemon-reload"); !okReload {
			rollbackAndFail("systemctl daemon-reload 失败: " + msg)
			return
		}
	}
	detail := "sha=" + actual[:12]
	if restartService != "" {
		okRestart, msg := a.runServiceAction(ctx, restartService, "restart")
		if !okRestart {
			rollbackAndFail("服务重启失败:" + msg)
			return
		}
		if active, state := a.waitServiceActive(ctx, restartService); !active {
			rollbackAndFail("服务重启后未处于运行状态(" + state + ")")
			return
		}
		detail += " 服务已重启:" + restartService
	}
	finish("succeeded", detail, "applied")
}

// writeFileAtomic 通过同目录临时文件 + rename 原子写入目标文件，并保留原文件权限位。
func writeFileAtomic(real string, data []byte, mode os.FileMode) error {
	if mode == 0 {
		mode = 0o644
	}
	tmp := real + ".hwm.tmp"
	_ = os.Remove(tmp)
	f, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	if err := f.Chmod(mode); err != nil {
		f.Close()
		_ = os.Remove(tmp)
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		_ = os.Remove(tmp)
		return err
	}
	_ = f.Sync()
	if err := f.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, real); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// backupBase 返回目标文件在 Agent 专用备份目录中的备份前缀（避免备份文件散落在目标目录）。
func (a *Agent) backupBase(real string) string {
	sum := sha256.Sum256([]byte(real))
	return filepath.Join(a.cfg.DataDir, "backups",
		filepath.Base(real)+"."+hex.EncodeToString(sum[:])[:12]+".bak")
}

// backupFile 返回第 n 个备份文件路径，供测试与诊断使用。
func (a *Agent) backupFile(real string, n int) string {
	if n < 1 {
		n = 1
	}
	return fmt.Sprintf("%s.%d", a.backupBase(real), n)
}

// rotateConfigBackup 在 Agent 数据目录的 backups 子目录内轮转旧配置备份，并保留原文件权限位。
func (a *Agent) rotateConfigBackup(real string, data []byte, mode os.FileMode, keep int) {
	if keep <= 0 {
		keep = 3
	}
	base := a.backupBase(real)
	if err := os.MkdirAll(filepath.Dir(base), 0o700); err != nil {
		return
	}
	for i := keep; i > 1; i-- {
		prev := fmt.Sprintf("%s.%d", base, i-1)
		if _, err := os.Stat(prev); err == nil {
			_ = os.Rename(prev, fmt.Sprintf("%s.%d", base, i))
		}
	}
	_ = writeFileAtomic(fmt.Sprintf("%s.1", base), data, mode)
}

// restoreConfigFile 把目标文件恢复为下发前的内容与权限，并同步内存中的哈希记录。
func (a *Agent) restoreConfigFile(real, reqPath string, oldData []byte, oldMode os.FileMode, existed bool) {
	if existed {
		_ = writeFileAtomic(real, oldData, oldMode)
		sum := sha256.Sum256(oldData)
		oldSha := hex.EncodeToString(sum[:])
		a.mu.Lock()
		a.configs[reqPath] = oldSha
		a.saveStateLocked()
		a.mu.Unlock()
		return
	}
	_ = os.Remove(real)
	a.mu.Lock()
	delete(a.configs, reqPath)
	a.saveStateLocked()
	a.mu.Unlock()
}

// runSystemctl 执行 systemctl 命令（Windows 跳过）。
func (a *Agent) runSystemctl(ctx context.Context, args ...string) (bool, string) {
	if runtime.GOOS == "windows" {
		return true, "skip"
	}
	cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(cctx, "systemctl", args...)
	out, err := cmd.CombinedOutput()
	msg := strings.TrimSpace(string(out))
	if len(msg) > 200 {
		msg = msg[:200]
	}
	if err == nil {
		return true, msg
	}
	if msg == "" {
		msg = err.Error()
	}
	return false, msg
}

// waitServiceActive 在重启后确认服务处于 active/running，失败自动重试少量次数。
func (a *Agent) waitServiceActive(ctx context.Context, svc string) (bool, string) {
	state := "unknown"
	for attempt := 0; attempt < 3; attempt++ {
		if attempt > 0 {
			sleepCtx(ctx, 500*time.Millisecond)
		}
		if runtime.GOOS == "windows" {
			cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			ps := fmt.Sprintf("(Get-Service -Name '%s' -ErrorAction Stop).Status", strings.ReplaceAll(svc, "'", "''"))
			cmd := exec.CommandContext(cctx, "powershell", "-NoProfile", "-Command", ps)
			out, err := cmd.Output()
			cancel()
			state = strings.TrimSpace(string(out))
			if err == nil && strings.EqualFold(state, "Running") {
				return true, state
			}
			continue
		}
		cctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		cmd := exec.CommandContext(cctx, "systemctl", "is-active", svc)
		out, err := cmd.CombinedOutput()
		cancel()
		state = strings.TrimSpace(string(out))
		if err == nil && state == "active" {
			return true, state
		}
	}
	if state == "" {
		state = "inactive"
	}
	return false, state
}

// isDangerousSystemPath 判断路径是否属于系统敏感目录（与 store.IsDangerousConfigPath 保持一致）。
func isDangerousSystemPath(p string) bool {
	cleaned := cleanSlashPath(p)
	for _, prefix := range agentDangerousSystemPaths {
		if cleaned == prefix || strings.HasPrefix(cleaned, prefix+"/") {
			return true
		}
	}
	return false
}

func isSystemdUnitPath(p string) bool {
	cleaned := cleanSlashPath(p)
	for _, prefix := range agentSystemdUnitPaths {
		if cleaned == prefix || strings.HasPrefix(cleaned, prefix+"/") {
			return true
		}
	}
	return false
}

func cleanSlashPath(p string) string {
	p = strings.ReplaceAll(strings.TrimSpace(p), "\\", "/")
	if p == "" {
		return ""
	}
	return path.Clean(p)
}

var agentDangerousSystemPaths = []string{
	"/etc/systemd/system",
	"/lib/systemd/system",
	"/usr/lib/systemd/system",
	"/run/systemd/system",
	"/etc/sudoers",
	"/etc/sudoers.d",
	"/etc/cron.d",
	"/etc/cron.daily",
	"/etc/cron.hourly",
	"/etc/cron.weekly",
	"/etc/cron.monthly",
	"/etc/crontab",
	"/var/spool/cron",
	"/etc/ssh",
	"/root/.ssh",
	"/etc/ld.so.preload",
	"/etc/profile.d",
	"/etc/bash.bashrc",
	"/etc/rc.local",
	"/etc/pam.d",
	"/etc/security",
}

var agentSystemdUnitPaths = []string{
	"/etc/systemd/system",
	"/lib/systemd/system",
	"/usr/lib/systemd/system",
	"/run/systemd/system",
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

func sleepCtx(ctx context.Context, d time.Duration) {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
	case <-t.C:
	}
}

func minDuration(a, b time.Duration) time.Duration {
	if a < b {
		return a
	}
	return b
}
