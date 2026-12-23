package server

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"hwm/internal/store"
)

// TestMain 显式设定测试用初始口令：生产版未设置 HWM_*_PASSWORD 时会随机生成。
func TestMain(m *testing.M) {
	_ = os.Setenv("HWM_ADMIN_PASSWORD", "admin123")
	_ = os.Setenv("HWM_OPERATOR_PASSWORD", "operator123")
	_ = os.Setenv("HWM_VIEWER_PASSWORD", "viewer123")
	os.Exit(m.Run())
}

func testDSN() string {
	dsn := os.Getenv("HWM_TEST_DSN")
	if dsn == "" {
		dsn = "host=127.0.0.1 port=55432 user=postgres dbname=hwm_test sslmode=disable"
	}
	// 安全护栏：测试会执行 DROP SCHEMA public CASCADE，必须指向本机专用测试库。
	dbname, host := "", ""
	for _, f := range strings.Fields(dsn) {
		kv := strings.SplitN(f, "=", 2)
		if len(kv) != 2 {
			continue
		}
		switch kv[0] {
		case "dbname":
			dbname = kv[1]
		case "host":
			host = kv[1]
		}
	}
	if !strings.HasSuffix(dbname, "_test") {
		panic("HWM_TEST_DSN 的 dbname 必须以 _test 结尾（测试会清空 schema）: " + dsn)
	}
	if host != "" && host != "127.0.0.1" && host != "localhost" {
		panic("HWM_TEST_DSN 必须指向本机回环地址（测试会清空 schema）: " + dsn)
	}
	return dsn
}

type testEnv struct {
	ts          *httptest.Server
	store       *store.Store
	client      *http.Client
	agentTokens map[string]string
}

func newTestEnv(t *testing.T, mutate func(*Config)) *testEnv {
	t.Helper()
	dsn := testDSN()
	raw, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatalf("open raw db: %v", err)
	}
	if _, err := raw.Exec(`DROP SCHEMA public CASCADE; CREATE SCHEMA public;`); err != nil {
		t.Fatalf("reset schema: %v", err)
	}
	_ = raw.Close()
	st, err := store.Open(dsn)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	cfg := Config{
		Host: "127.0.0.1", Port: 0, DSN: dsn,
		MaxBodyBytes: 2 * 1024 * 1024, RateLimit: 1200,
		LoginMaxFail: 10, LoginLockSec: 300, SessionTTL: 12 * time.Hour,
	}
	if mutate != nil {
		mutate(&cfg)
	}
	srv := New(cfg, st, nil)
	ts := httptest.NewServer(srv)
	env := &testEnv{ts: ts, store: st, client: ts.Client(), agentTokens: map[string]string{}}
	t.Cleanup(func() {
		ts.Close()
		_ = st.Close()
	})
	return env
}

func (e *testEnv) req(t *testing.T, method, path string, body any, token string, headers map[string]string) (int, map[string]any, http.Header) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		reader = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, e.ts.URL+path, reader)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	} else if token == "" {
		nid := ""
		if m, ok := body.(map[string]any); ok {
			if v, ok := m["node_id"]; ok {
				nid = fmt.Sprint(v)
			}
		}
		if nid == "" {
			nid = req.URL.Query().Get("node_id")
		}
		if tok := e.agentTokens[nid]; tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatalf("do request: %v", err)
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	out := map[string]any{}
	if len(data) > 0 && strings.HasPrefix(resp.Header.Get("Content-Type"), "application/json") {
		_ = json.Unmarshal(data, &out)
	}
	return resp.StatusCode, out, resp.Header
}

func login(t *testing.T, e *testEnv, username, password string) string {
	t.Helper()
	code, data, _ := e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": username, "password": password}, "", nil)
	if code != 200 {
		t.Fatalf("login failed: %d %v", code, data)
	}
	return data["token"].(string)
}

func createNode(t *testing.T, e *testEnv, token, name string, auto bool) string {
	t.Helper()
	code, tok, _ := e.req(t, "POST", "/api/v1/enrollment-tokens", map[string]any{
		"group": "测试组", "node_type": "host", "ttl_minutes": 10, "auto_approve": auto,
	}, token, nil)
	if code != 201 {
		t.Fatalf("create token: %d %v", code, tok)
	}
	code, data, _ := e.req(t, "POST", "/api/v1/agent/enroll", map[string]any{
		"token": tok["token"], "name": name, "type": "host", "group": "测试组",
		"labels": "board=rpi4", "version": "0.3.0",
	}, "", nil)
	if code != 200 {
		t.Fatalf("enroll: %d %v", code, data)
	}
	nodeID := data["node_id"].(string)
	tokStr, _ := data["agent_token"].(string)
	if tokStr == "" {
		t.Fatalf("enroll response missing agent_token: %v", data)
	}
	e.agentTokens[nodeID] = tokStr
	return nodeID
}

func heartbeat(t *testing.T, e *testEnv, nodeID string, cpu float64, pv int, ph string) (int, map[string]any) {
	t.Helper()
	code, data, _ := e.req(t, "POST", "/api/v1/agent/heartbeat", map[string]any{
		"node_id": nodeID, "agent_version": "0.3.0",
		"metrics": map[string]any{"cpu_pct": cpu, "mem_pct": 40.0, "disk_pct": 50.0,
			"net_rx_bps": 1000.0, "net_tx_bps": 500.0, "load1": 0.3},
		"processes": []any{map[string]any{"pid": 100, "name": "demo-proc", "exe": "/bin/demo",
			"cmdline": "demo --serve", "cpu_pct": 5.0, "mem_mb": 32.0, "user": "hwm-runner"}},
		"services":       []any{map[string]any{"name": "vision_service", "status": "running"}},
		"policy_version": pv, "policy_hash": ph,
	}, "", nil)
	return code, data
}

func TestAuthRBACAndUsers(t *testing.T) {
	e := newTestEnv(t, nil)
	code, _, hdr := e.req(t, "GET", "/healthz", nil, "", nil)
	if code != 200 || hdr.Get("X-Content-Type-Options") != "nosniff" || hdr.Get("X-Request-Id") == "" {
		t.Fatalf("health/headers failed: %d %v", code, hdr)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": "admin", "password": "bad"}, "", nil)
	if code != 401 {
		t.Fatalf("expected 401, got %d", code)
	}
	admin := login(t, e, "admin", "admin123")
	viewer := login(t, e, "viewer", "viewer123")
	code, data, _ := e.req(t, "GET", "/api/v1/auth/me", nil, admin, nil)
	if code != 200 || data["user"].(map[string]any)["role"] != "admin" {
		t.Fatalf("me: %d %v", code, data)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/users", map[string]any{"username": "u1", "password": "pass1234", "role": "operator"}, viewer, nil)
	if code != 403 {
		t.Fatalf("viewer should be forbidden: %d", code)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/users", map[string]any{"username": "alice", "password": "alice123", "role": "operator"}, admin, nil)
	if code != 201 {
		t.Fatalf("create user: %d %v", code, data)
	}
	uid := int(data["id"].(float64))
	code, _, _ = e.req(t, "PUT", "/api/v1/users/"+itoa(uid), map[string]any{"role": "viewer", "status": "disabled"}, admin, nil)
	if code != 200 {
		t.Fatalf("update user: %d", code)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": "alice", "password": "alice123"}, "", nil)
	if code != 401 {
		t.Fatalf("disabled user should not login: %d", code)
	}
	code, _, _ = e.req(t, "DELETE", "/api/v1/users/"+itoa(uid), nil, admin, nil)
	if code != 200 {
		t.Fatalf("delete user: %d", code)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/users", map[string]any{"username": "x", "password": "pass1234", "role": "viewer"}, admin, nil)
	if code != 400 {
		t.Fatalf("bad username should be 400: %d %v", code, data)
	}
}

func TestEnrollApproveHeartbeat(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeID := createNode(t, e, admin, "pi-pending-01", false)
	code, data := heartbeat(t, e, nodeID, 20, 0, "")
	if code != 403 || data["code"] != "NODE_PENDING" {
		t.Fatalf("expected pending 403: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/approve", map[string]any{}, admin, nil)
	if code != 200 {
		t.Fatalf("approve: %d %v", code, data)
	}
	code, data = heartbeat(t, e, nodeID, 20, 0, "")
	if code != 200 {
		t.Fatalf("heartbeat: %d %v", code, data)
	}
	code, detail, _ := e.req(t, "GET", "/api/v1/nodes/"+nodeID, nil, admin, nil)
	node := detail["node"].(map[string]any)
	if code != 200 || node["status"] != "online" || len(node["processes"].([]any)) != 1 {
		t.Fatalf("detail: %d %v", code, detail)
	}
	if _, leaked := node["agent_token_hash"]; leaked {
		t.Fatal("node detail should not expose agent_token_hash")
	}
	code, nodesResp, _ := e.req(t, "GET", "/api/v1/nodes", nil, admin, nil)
	if code != 200 {
		t.Fatalf("nodes list: %d", code)
	}
	for _, raw := range nodesResp["nodes"].([]any) {
		if _, leaked := raw.(map[string]any)["agent_token_hash"]; leaked {
			t.Fatal("node list should not expose agent_token_hash")
		}
	}
	code, _, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/disable", map[string]any{}, admin, nil)
	if code != 200 {
		t.Fatalf("disable: %d", code)
	}
	code, data = heartbeat(t, e, nodeID, 20, 0, "")
	if code != 403 || data["code"] != "NODE_DISABLED" {
		t.Fatalf("expected disabled: %d %v", code, data)
	}
}

func TestCommandIdempotencyAndCancel(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeID := createNode(t, e, admin, "pi-cmd-01", true)
	if code, data := heartbeat(t, e, nodeID, 20, 0, ""); code != 200 {
		t.Fatalf("heartbeat: %d %v", code, data)
	}
	headers := map[string]string{"Idempotency-Key": "idem-test-1"}
	body := map[string]any{"node_ids": []any{nodeID}, "shell": "bash", "content": "uname -a", "timeout_sec": 30}
	code, first, _ := e.req(t, "POST", "/api/v1/commands", body, admin, headers)
	if code != 201 {
		t.Fatalf("create command: %d %v", code, first)
	}
	cmdID := first["commands"].([]any)[0].(map[string]any)["command_id"].(string)
	code, second, _ := e.req(t, "POST", "/api/v1/commands", body, admin, headers)
	if code != 200 || second["commands"].([]any)[0].(map[string]any)["command_id"].(string) != cmdID {
		t.Fatalf("idempotency failed: %d %v", code, second)
	}
	code, tasks, _ := e.req(t, "GET", "/api/v1/agent/tasks?node_id="+nodeID, nil, "", nil)
	if code != 200 || len(tasks["tasks"].([]any)) != 1 {
		t.Fatalf("tasks: %d %v", code, tasks)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/agent/command-output", map[string]any{
		"command_id": cmdID, "node_id": nodeID, "seq": 0, "chunk": "Linux test\n",
	}, "", nil)
	if code != 200 {
		t.Fatalf("output: %d", code)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/agent/command-result", map[string]any{
		"command_id": cmdID, "node_id": nodeID, "exit_code": 0,
	}, "", nil)
	if code != 200 {
		t.Fatalf("result: %d", code)
	}
	code, data, _ := e.req(t, "GET", "/api/v1/commands/"+cmdID, nil, admin, nil)
	cmd := data["command"].(map[string]any)
	if code != 200 || cmd["status"] != "succeeded" || !strings.Contains(cmd["output"].(string), "Linux test") {
		t.Fatalf("command detail: %d %v", code, data)
	}
	code, res, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []any{nodeID}, "shell": "bash", "content": "sleep 10", "timeout_sec": 30,
	}, admin, nil)
	cmd2 := res["commands"].([]any)[0].(map[string]any)["command_id"].(string)
	code, _, _ = e.req(t, "POST", "/api/v1/commands/"+cmd2+"/cancel", map[string]any{}, admin, nil)
	if code != 200 {
		t.Fatalf("cancel: %d", code)
	}
	code, st, _ := e.req(t, "GET", "/api/v1/agent/command-status?command_id="+cmd2+"&node_id="+nodeID, nil, "", nil)
	if code != 200 || st["cancel_requested"] != true {
		t.Fatalf("status: %d %v", code, st)
	}
	code, verify, _ := e.req(t, "GET", "/api/v1/audit-logs/verify", nil, admin, nil)
	if code != 200 || verify["ok"] != true {
		t.Fatalf("audit verify: %d %v", code, verify)
	}
}

func TestServiceProtectionProcessKillConfig(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeID := createNode(t, e, admin, "pi-ops-01", true)
	heartbeat(t, e, nodeID, 20, 0, "")
	code, _, _ := e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/services/hwm-agent/action", map[string]any{"action": "restart"}, admin, nil)
	if code != 403 {
		t.Fatalf("protected service should be 403: %d", code)
	}
	code, data, _ := e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/services/vision_service/action", map[string]any{"action": "restart"}, admin, nil)
	if code != 202 {
		t.Fatalf("service action: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/processes/100/kill", map[string]any{"force": false}, admin, nil)
	if code != 202 {
		t.Fatalf("process kill: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/configs", map[string]any{
		"path": "/etc/hwm/app.conf", "content": "mode=prod\n",
	}, admin, nil)
	if code != 202 || int(data["version"].(float64)) != 1 {
		t.Fatalf("config apply: %d %v", code, data)
	}
	code, _, _ = e.req(t, "POST", "/api/v1/agent/config-report", map[string]any{
		"node_id": nodeID, "path": "/etc/hwm/app.conf", "status": "applied",
	}, "", nil)
	if code != 200 {
		t.Fatalf("config report: %d", code)
	}
	code, detail, _ := e.req(t, "GET", "/api/v1/nodes/"+nodeID, nil, admin, nil)
	cfgs := detail["node"].(map[string]any)["configs"].([]any)
	if len(cfgs) != 1 || cfgs[0].(map[string]any)["status"] != "applied" {
		t.Fatalf("config status: %v", cfgs)
	}
}

func TestPolicyLockAlertsAndDownlink(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeID := createNode(t, e, admin, "pi-policy-01", true)
	heartbeat(t, e, nodeID, 20, 0, "")
	code, pol, _ := e.req(t, "GET", "/api/v1/policies", nil, admin, nil)
	if code != 200 {
		t.Fatalf("get policies: %d", code)
	}
	global := pol["global"].(map[string]any)
	version := int(global["version"].(float64))
	cfg := global["config"].(map[string]any)
	code, _, _ = e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{"base_version": version - 1, "config": cfg}, admin, nil)
	if code != 409 {
		t.Fatalf("expected version conflict: %d", code)
	}
	bad := deepCopyMap(cfg)
	bad["upgrade"].(map[string]any)["signature_required"] = false
	code, _, _ = e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{"base_version": version, "config": bad}, admin, nil)
	if code != 400 {
		t.Fatalf("expected hard constraint 400: %d", code)
	}
	newCfg := deepCopyMap(cfg)
	newCfg["alert"].(map[string]any)["cpu_pct"] = 70
	code, updated, _ := e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{"base_version": version, "config": newCfg}, admin, nil)
	if code != 200 {
		t.Fatalf("policy update: %d %v", code, updated)
	}
	newVersion := int(updated["version"].(float64))
	code, hb := heartbeat(t, e, nodeID, 95, version, "old")
	if code != 200 || int(hb["policy_version"].(float64)) != newVersion {
		t.Fatalf("heartbeat policy: %d %v", code, hb)
	}
	code, alerts, _ := e.req(t, "GET", "/api/v1/alerts", nil, admin, nil)
	found := false
	for _, raw := range alerts["alerts"].([]any) {
		a := raw.(map[string]any)
		if a["node_id"] == nodeID && a["kind"] == "cpu_high" && a["status"] == "firing" {
			found = true
			code, _, _ = e.req(t, "POST", "/api/v1/alerts/"+a["id"].(string)+"/ack", map[string]any{}, admin, nil)
			if code != 200 {
				t.Fatalf("ack: %d", code)
			}
		}
	}
	if !found {
		t.Fatalf("cpu alert not found: %v", alerts)
	}
	// downlink disabled
	code, pol, _ = e.req(t, "GET", "/api/v1/policies", nil, admin, nil)
	version = int(pol["global"].(map[string]any)["version"].(float64))
	cfg = pol["global"].(map[string]any)["config"].(map[string]any)
	cfg["downlink"].(map[string]any)["enabled"] = false
	code, _, _ = e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{"base_version": version, "config": cfg}, admin, nil)
	if code != 200 {
		t.Fatalf("disable downlink: %d", code)
	}
	code, data, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []any{nodeID}, "shell": "bash", "content": "hostname", "timeout_sec": 10,
	}, admin, nil)
	if code != 409 || data["code"] != "DOWNLINK_DISABLED" {
		t.Fatalf("expected downlink disabled: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/services/vision_service/action", map[string]any{"action": "restart"}, admin, nil)
	if code != 409 || data["code"] != "DOWNLINK_DISABLED" {
		t.Fatalf("expected service downlink disabled: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/processes/100/kill", map[string]any{"force": false}, admin, nil)
	if code != 409 || data["code"] != "DOWNLINK_DISABLED" {
		t.Fatalf("expected process kill downlink disabled: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/configs", map[string]any{"path": "/etc/hwm/x.conf", "content": "x"}, admin, nil)
	if code != 409 || data["code"] != "DOWNLINK_DISABLED" {
		t.Fatalf("expected config apply downlink disabled: %d %v", code, data)
	}
}

func TestAgentCannotModifyOtherNodeCommand(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeA := createNode(t, e, admin, "pi-a-01", true)
	nodeB := createNode(t, e, admin, "pi-b-01", true)
	if code, data := heartbeat(t, e, nodeA, 10, 0, ""); code != 200 {
		t.Fatalf("hb a: %d %v", code, data)
	}
	if code, data := heartbeat(t, e, nodeB, 10, 0, ""); code != 200 {
		t.Fatalf("hb b: %d %v", code, data)
	}
	code, resp, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []any{nodeB}, "shell": "bash", "content": "echo b", "timeout_sec": 10,
	}, admin, nil)
	if code != 201 {
		t.Fatalf("create cmd: %d %v", code, resp)
	}
	cmdB := resp["commands"].([]any)[0].(map[string]any)["command_id"].(string)
	code, data, _ := e.req(t, "POST", "/api/v1/agent/command-output", map[string]any{
		"node_id": nodeA, "command_id": cmdB, "seq": 0, "chunk": "hacked\n",
	}, "", nil)
	if code != 404 {
		t.Fatalf("expected 404 for cross-node output, got %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/agent/command-result", map[string]any{
		"node_id": nodeA, "command_id": cmdB, "exit_code": 0,
	}, "", nil)
	if code != 404 {
		t.Fatalf("expected 404 for cross-node result, got %d %v", code, data)
	}
	code, detail, _ := e.req(t, "GET", "/api/v1/commands/"+cmdB, nil, admin, nil)
	if code != 200 || detail["command"].(map[string]any)["status"] != "pending" {
		t.Fatalf("command B should stay pending: %d %v", code, detail)
	}
	var taskB int64
	if err := e.store.DB.QueryRow(`SELECT id FROM tasks WHERE node_id=$1 ORDER BY id DESC LIMIT 1`, nodeB).Scan(&taskB); err != nil {
		t.Fatalf("find task: %v", err)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/agent/task-result", map[string]any{
		"node_id": nodeA, "task_id": taskB, "status": "failed", "detail": "hacked",
	}, "", nil)
	if code != 404 {
		t.Fatalf("expected 404 for cross-node task result, got %d %v", code, data)
	}
	var taskStatus string
	if err := e.store.DB.QueryRow(`SELECT status FROM tasks WHERE id=$1`, taskB).Scan(&taskStatus); err != nil || taskStatus != "pending" {
		t.Fatalf("task B should stay pending: %v %q", err, taskStatus)
	}
}

func TestEnrollTokenSingleUseConcurrent(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	code, tok, _ := e.req(t, "POST", "/api/v1/enrollment-tokens", map[string]any{
		"group": "并发", "node_type": "host", "ttl_minutes": 10, "auto_approve": true,
	}, admin, nil)
	if code != 201 {
		t.Fatalf("create token: %d %v", code, tok)
	}
	token := tok["token"].(string)
	results := make(chan int, 2)
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			body, _ := json.Marshal(map[string]any{
				"token": token, "name": fmt.Sprintf("race-node-%d", i), "type": "host",
				"group": "并发", "labels": "", "version": "0.3.0",
			})
			resp, err := e.client.Post(e.ts.URL+"/api/v1/agent/enroll", "application/json", bytes.NewReader(body))
			if err != nil {
				results <- 0
				return
			}
			resp.Body.Close()
			results <- resp.StatusCode
		}(i)
	}
	wg.Wait()
	close(results)
	ok, denied := 0, 0
	for status := range results {
		switch status {
		case 200:
			ok++
		case 403:
			denied++
		default:
			t.Fatalf("unexpected status: %d", status)
		}
	}
	if ok != 1 || denied != 1 {
		t.Fatalf("expected one success and one denied, got ok=%d denied=%d", ok, denied)
	}
}

func TestTrustedProxyAndAgentRateLimit(t *testing.T) {
	e := newTestEnv(t, func(c *Config) {
		c.RateLimit = 100
		c.TrustedProxies = []string{"127.0.0.1"}
	})
	xffA := map[string]string{"X-Forwarded-For": "203.0.113.10"}
	for i := 0; i < 100; i++ {
		code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, "invalid-token", xffA)
		if code != 401 {
			t.Fatalf("expected 401 at %d, got %d", i, code)
		}
	}
	code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, "invalid-token", xffA)
	if code != 429 {
		t.Fatalf("expected 429 for client A after limit, got %d", code)
	}
	code, _, _ = e.req(t, "GET", "/api/v1/overview", nil, "invalid-token", map[string]string{"X-Forwarded-For": "203.0.113.20"})
	if code != 401 {
		t.Fatalf("client B should have a separate rate bucket, got %d", code)
	}

	adminHeaders := map[string]string{"X-Forwarded-For": "203.0.113.30"}
	code, loginResp, _ := e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": "admin", "password": "admin123"}, "", adminHeaders)
	if code != 200 {
		t.Fatalf("admin login via proxy header: %d %v", code, loginResp)
	}
	admin := loginResp["token"].(string)
	code, tok, _ := e.req(t, "POST", "/api/v1/enrollment-tokens", map[string]any{
		"group": "测试组", "node_type": "host", "ttl_minutes": 10, "auto_approve": true,
	}, admin, adminHeaders)
	if code != 201 {
		t.Fatalf("create token: %d %v", code, tok)
	}
	code, enr, _ := e.req(t, "POST", "/api/v1/agent/enroll", map[string]any{
		"token": tok["token"], "name": "pi-rate-01", "type": "host", "group": "测试组", "labels": "", "version": "0.3.0",
	}, "", map[string]string{"X-Forwarded-For": "203.0.113.31"})
	if code != 200 {
		t.Fatalf("enroll: %d %v", code, enr)
	}
	nodeID := enr["node_id"].(string)
	e.agentTokens[nodeID] = enr["agent_token"].(string)
	for i := 0; i < 80; i++ {
		code, data, _ := e.req(t, "GET", "/api/v1/agent/tasks?node_id="+nodeID, nil, "", nil)
		if code != 200 {
			t.Fatalf("agent request %d should not be IP rate limited, got %d %v", i, code, data)
		}
	}
}

func TestNodePolicyDownlinkConfig(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	nodeID := createNode(t, e, admin, "ws-downlink-01", true)
	code, pol, _ := e.req(t, "GET", "/api/v1/policies", nil, admin, nil)
	if code != 200 {
		t.Fatalf("get policies: %d", code)
	}
	global := pol["global"].(map[string]any)
	version := int(global["version"].(float64))
	cfg := deepCopyMap(global["config"].(map[string]any))
	dl := cfg["downlink"].(map[string]any)
	video := dl["video"].(map[string]any)
	video["port"] = 5601
	video["bitrate_kbps"] = 6000
	video["start_command"] = "/opt/uav/start_video.sh"
	data := dl["data"].(map[string]any)
	data["protocol"] = "ws"
	data["port"] = 5701
	code, updated, _ := e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{"base_version": version, "config": cfg}, admin, nil)
	if code != 200 {
		t.Fatalf("policy update: %d %v", code, updated)
	}
	code, np, _ := e.req(t, "GET", "/api/v1/nodes/"+nodeID+"/policy", nil, admin, nil)
	if code != 200 {
		t.Fatalf("node policy: %d %v", code, np)
	}
	cmds := np["commands"].(map[string]any)
	v := cmds["video"].(map[string]any)
	if v["start"] != "/opt/uav/start_video.sh" {
		t.Fatalf("custom video start not applied: %v", v)
	}
	d := cmds["data"].(map[string]any)
	start := d["start"].(string)
	if !strings.Contains(start, "--protocol ws") || !strings.Contains(start, "--port 5701") {
		t.Fatalf("data command not generated from policy: %v", d)
	}
	if int(d["config"].(map[string]any)["port"].(float64)) != 5701 {
		t.Fatalf("effective data config mismatch: %v", d["config"])
	}
	bad := deepCopyMap(cfg)
	bad["downlink"].(map[string]any)["video"].(map[string]any)["protocol"] = "srt"
	code, _, _ = e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{
		"base_version": int(updated["version"].(float64)), "config": bad,
	}, admin, nil)
	if code != 400 {
		t.Fatalf("expected invalid video protocol 400, got %d", code)
	}
}

func TestHardeningErrorsAndRateLimit(t *testing.T) {
	e := newTestEnv(t, func(c *Config) {
		c.LoginMaxFail = 3
		c.RateLimit = 100
	})
	// invalid JSON
	req, _ := http.NewRequest("POST", e.ts.URL+"/api/v1/auth/login", strings.NewReader("{bad"))
	req.Header.Set("Content-Type", "application/json")
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatalf("bad json request: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != 400 {
		t.Fatalf("expected 400 for bad json, got %d", resp.StatusCode)
	}
	// unknown route
	admin := login(t, e, "admin", "admin123")
	code, data, _ := e.req(t, "GET", "/api/v1/does-not-exist", nil, admin, nil)
	if code != 404 || data["code"] != "NOT_FOUND" {
		t.Fatalf("404: %d %v", code, data)
	}
	// login lockout
	for i := 0; i < 3; i++ {
		code, _, _ = e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": "operator", "password": "wrong"}, "", nil)
		if code != 401 {
			t.Fatalf("expected 401, got %d", code)
		}
	}
	code, data, _ = e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": "operator", "password": "operator123"}, "", nil)
	if code != 429 {
		t.Fatalf("expected 429 lockout, got %d %v", code, data)
	}
	// metrics
	req, _ = http.NewRequest("GET", e.ts.URL+"/metrics", nil)
	resp, err = e.client.Do(req)
	if err != nil {
		t.Fatalf("metrics: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(body), "hwm_requests_total") {
		t.Fatalf("metrics response: %d %s", resp.StatusCode, string(body))
	}
}

func TestAuditTamperAndExport(t *testing.T) {
	e := newTestEnv(t, nil)
	admin := login(t, e, "admin", "admin123")
	code, verify, _ := e.req(t, "GET", "/api/v1/audit-logs/verify", nil, admin, nil)
	if code != 200 || verify["ok"] != true {
		t.Fatalf("verify: %d %v", code, verify)
	}
	code, data, _ := e.req(t, "GET", "/api/v1/audit-logs/export?format=csv", nil, admin, nil)
	if code != 200 {
		t.Fatalf("export status: %d", code)
	}
	_ = data
	if _, err := e.store.DB.Exec(`UPDATE audit_logs SET detail='tampered' WHERE id=1`); err != nil {
		t.Fatalf("tamper: %v", err)
	}
	code, verify, _ = e.req(t, "GET", "/api/v1/audit-logs/verify", nil, admin, nil)
	if code != 200 || verify["ok"] != false {
		t.Fatalf("tampered verify should fail: %d %v", code, verify)
	}
}

func deepCopyMap(in map[string]any) map[string]any {
	b, _ := json.Marshal(in)
	var out map[string]any
	_ = json.Unmarshal(b, &out)
	return out
}

func itoa(n int) string {
	return strconvItoa(n)
}

func strconvItoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	buf := [20]byte{}
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
