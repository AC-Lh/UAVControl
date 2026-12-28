package server

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func rawRequest(t *testing.T, client *http.Client, base, method, path, token string, body any) (int, map[string]any) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		reader = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, base+path, reader)
	if err != nil {
		t.Fatalf("new request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("do request: %v", err)
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	out := map[string]any{}
	_ = json.Unmarshal(data, &out)
	return resp.StatusCode, out
}

func TestSplitListenersIsolation(t *testing.T) {
	e := newTestEnv(t, nil)
	nodeID := createNode(t, e, "", "pi-split-01", true)
	agentToken := e.agentTokens[nodeID]

	srv := New(Config{MaxBodyBytes: 2 * 1024 * 1024, RateLimit: 1200}, e.store, nil)
	agentTS := httptest.NewServer(srv.AgentHandler())
	mgmtTS := httptest.NewServer(srv.ManagementHandler())
	defer agentTS.Close()
	defer mgmtTS.Close()
	client := agentTS.Client()

	// Agent 口：管理接口一律 404（即使带有效 Agent 令牌也访问不到）
	if code, _ := rawRequest(t, client, agentTS.URL, "GET", "/api/v1/overview", agentToken, nil); code != 404 {
		t.Fatalf("agent port /overview should be 404, got %d", code)
	}
	if code, _ := rawRequest(t, client, agentTS.URL, "GET", "/api/v1/nodes", agentToken, nil); code != 404 {
		t.Fatalf("agent port /nodes should be 404, got %d", code)
	}
	if code, _ := rawRequest(t, client, agentTS.URL, "GET", "/metrics", agentToken, nil); code != 404 {
		t.Fatalf("agent port /metrics should be 404, got %d", code)
	}

	// Agent 口：Agent 接口仍需令牌
	hbBody := map[string]any{"node_id": nodeID, "agent_version": "0.3.0", "metrics": map[string]any{"cpu_pct": 12}}
	if code, _ := rawRequest(t, client, agentTS.URL, "POST", "/api/v1/agent/heartbeat", "", hbBody); code != 401 {
		t.Fatalf("agent heartbeat without token should be 401, got %d", code)
	}
	if code, _ := rawRequest(t, client, agentTS.URL, "POST", "/api/v1/agent/heartbeat", agentToken, hbBody); code != 200 {
		t.Fatalf("agent heartbeat with token should be 200, got %d", code)
	}
	if code, _ := rawRequest(t, client, agentTS.URL, "GET", "/healthz", "", nil); code != 200 {
		t.Fatalf("agent port healthz should be 200, got %d", code)
	}

	// 管理口：本机免登录访问管理接口；不提供任何 Agent 接口（包括注册）
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/api/v1/overview", "", nil); code != 200 {
		t.Fatalf("mgmt port /overview without token should be 200, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/api/v1/agent/tasks?node_id="+nodeID, agentToken, nil); code != 404 {
		t.Fatalf("mgmt port agent tasks should be 404, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "POST", "/api/v1/agent/enroll", "", map[string]any{"token": "x"}); code != 404 {
		t.Fatalf("mgmt port enroll should be 404, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "POST", "/api/v1/agent/heartbeat", agentToken, hbBody); code != 404 {
		t.Fatalf("mgmt port heartbeat should be 404, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/healthz", "", nil); code != 200 {
		t.Fatalf("mgmt port healthz should be 200, got %d", code)
	}
}

func TestManagementSharedToken(t *testing.T) {
	e := newTestEnv(t, nil)
	nodeID := createNode(t, e, "", "pi-token-01", true)
	agentToken := e.agentTokens[nodeID]

	srv := New(Config{MaxBodyBytes: 2 * 1024 * 1024, RateLimit: 1200, MgmtToken: "mgmt-secret"}, e.store, nil)
	mgmtTS := httptest.NewServer(srv.ManagementHandler())
	agentTS := httptest.NewServer(srv.AgentHandler())
	defer mgmtTS.Close()
	defer agentTS.Close()
	client := mgmtTS.Client()

	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/api/v1/overview", "", nil); code != 401 {
		t.Fatalf("missing mgmt token should be 401, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/api/v1/overview", "wrong-token", nil); code != 401 {
		t.Fatalf("wrong mgmt token should be 401, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/api/v1/overview", "mgmt-secret", nil); code != 200 {
		t.Fatalf("correct mgmt token should be 200, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/metrics", "", nil); code != 401 {
		t.Fatalf("metrics without mgmt token should be 401, got %d", code)
	}
	if code, _ := rawRequest(t, client, mgmtTS.URL, "GET", "/metrics", "mgmt-secret", nil); code != 200 {
		t.Fatalf("metrics with mgmt token should be 200, got %d", code)
	}
	// 管理令牌不影响 Agent 口的设备令牌认证
	hbBody := map[string]any{"node_id": nodeID, "metrics": map[string]any{"cpu_pct": 12}}
	if code, _ := rawRequest(t, client, agentTS.URL, "POST", "/api/v1/agent/heartbeat", agentToken, hbBody); code != 200 {
		t.Fatalf("agent heartbeat should be unaffected by mgmt token, got %d", code)
	}
}
